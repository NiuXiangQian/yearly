import base64
from datetime import timedelta
import os

import pytest
import requests
from cryptography.hazmat.primitives import serialization as s
from cryptography.hazmat.primitives.asymmetric import ec
from sqlalchemy import select

from app import web_push
from app.config import settings
from app.db import now
from app.models import Media, UserSession, WebPushTarget
from app.security import digest
from conftest import upload


def login(context, role):
    c = context.client
    c.cookies.set("yearly_session", role)
    c.headers["X-CSRF-Token"] = "csrf-" + role
    return c


url = "/api/family/push"


@pytest.fixture
def subscribed(context, monkeypatch):
    key = ec.generate_private_key(ec.SECP256R1())
    path = context.tmp_path / "webpush.pem"
    path.write_bytes(key.private_bytes(s.Encoding.PEM, s.PrivateFormat.PKCS8, s.NoEncryption()))
    c = login(context, "viewer")
    assert not c.get(url).json()["available"]
    monkeypatch.setattr(settings(), "web_push_private_key_path", str(path))
    response = c.get(url)
    assert "no-store" in response.headers["cache-control"]
    assert len(response.json()["public_key"]) == 87
    subscription = {
        "endpoint": "https://web.push.apple.com/fictional-device",
        "keys": {"p256dh": web_push.public_key(str(path)), "auth": base64.urlsafe_b64encode(os.urandom(16)).decode()}
    }
    assert c.put(url, json=subscription).json() == {"enabled": True}
    assert c.put(url, json=subscription).json() == {"enabled": True}
    assert c.get(url).json()["enabled"]
    assert "fictional-device" not in c.get(url).text
    assert not login(context, "admin").get(url).json()["enabled"]
    return subscription


def due(context):
    with context.db() as db:
        target = db.scalars(select(WebPushTarget)).one()
        assert target.due_at is not None
        target.due_at = now() - timedelta(seconds=1)
        db.commit()


def test_encrypted_delivery_merged_and_redirects_disabled(context, subscribed, monkeypatch):
    calls = []

    def post(session, url, **kw):
        assert kw["allow_redirects"] is False and not session.trust_env
        assert url == subscribed["endpoint"]
        assert kw["timeout"] == 8 and kw["headers"]["content-encoding"] == "aes128gcm"
        assert kw["headers"]["authorization"].startswith("vapid ")
        assert b"family-upload" not in kw["data"]
        calls.append(url)
        r = requests.Response()
        r.status_code = 201
        r._content = b""
        return r

    monkeypatch.setattr(requests.Session, "post", post)
    monkeypatch.setattr(settings(), "allowed_origin", "https://family.example")
    context.client.headers["Origin"] = "https://family.example"
    upload(context)
    upload(context)
    assert not web_push.deliver_one(context.db)
    due(context)
    assert web_push.deliver_one(context.db)
    assert len(calls) == 1
    assert not web_push.deliver_one(context.db)


@pytest.mark.parametrize("action", ["read", "hidden", "expired", "logout", "disable"])
def test_cancel_pending(context, subscribed, monkeypatch, action):
    monkeypatch.setattr(web_push, "send", lambda *_: pytest.fail("must not send"))
    mid = upload(context)["media_id"]
    due(context)
    c = login(context, "viewer")
    if action == "read":
        data = c.get("/api/family/updates").json()
        assert c.post("/api/family/updates/read", json={"ids": [data["items"][0]["notice_id"]]}).is_success
    elif action == "disable":
        assert c.delete(url).is_success
    elif action == "logout":
        assert c.post("/api/auth/logout").is_success
    else:
        with context.db() as db:
            if action == "expired":
                db.get(UserSession, digest("viewer")).expires_at = now() - timedelta(days=1)
            else:
                db.get(Media, mid).share_allowed = False
            db.commit()
    web_push.deliver_one(context.db)
    with context.db() as db:
        target = db.scalar(select(WebPushTarget))
        if action in ("read", "hidden"):
            assert target.due_at is None
        else:
            assert target is None


def test_retry_and_provider_gone(context, subscribed, monkeypatch):
    upload(context)
    due(context)
    monkeypatch.setattr(web_push, "send", lambda *_: 503)
    assert web_push.deliver_one(context.db)
    assert not web_push.deliver_one(context.db)
    due(context)
    monkeypatch.setattr(web_push, "send", lambda *_: 410)
    assert web_push.deliver_one(context.db)
    assert not login(context, "viewer").get(url).json()["enabled"]


def test_invalid_subscriptions_are_not_saved(context, subscribed):
    c = login(context, "viewer")
    for host in ["https://localhost/path", "https://web.push.apple.com:443/test", "https://example.org/fcm/send/message"]:
        assert c.put(url, json={**subscribed, "endpoint": host}).status_code == 422
    assert c.put(url, json={**subscribed, "keys": {}}).status_code == 422
    assert c.get(url).json()["enabled"]
    del c.headers["X-CSRF-Token"]
    assert c.put(url, json=subscribed).status_code == 403
    assert c.delete(url).status_code == 403


def test_separate_batch_alerts_survive_backlog_and_arrival_during_send(context, subscribed, monkeypatch):
    from uuid import uuid4

    delivered = []
    groups = [str(uuid4()) for _ in range(9)]

    def send(subscription, batches):
        assert subscription == subscribed
        delivered.append(batches)
        if len(delivered) == 1:
            upload(context, upload_batch={"id": groups[-1], "size": 1})
        return 201

    monkeypatch.setattr(web_push, "send", send)
    upload(context, upload_batch={"id": groups[0], "size": 2})
    assert not web_push.deliver_one(context.db)
    upload(context, upload_batch={"id": groups[0], "size": 2})
    for key in groups[1:-1]:
        upload(context, upload_batch={"id": key, "size": 1})
    due(context)
    # DATETIME(3) rounds this up. A second page must be due in the same polling turn.
    instant = now().replace(microsecond=999900)
    monkeypatch.setattr(web_push, "now", lambda: instant)
    assert web_push.deliver_one(context.db)
    assert web_push.deliver_one(context.db)
    assert not web_push.deliver_one(context.db)
    assert [row["batch_id"] for page in delivered for row in page] == groups
    assert [row["photos"] for page in delivered for row in page] == [2] + [1] * 8
    assert all(set(row) == {"batch_id", "uploader", "photos", "videos", "last_id"}
               for page in delivered for row in page)
