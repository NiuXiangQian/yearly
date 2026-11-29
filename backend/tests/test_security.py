import base64
import io
from datetime import timedelta
from PIL import Image
from app.config import Settings, settings
from app.models import Captcha, UserSession
from app.db import now
from app.security import CAPTCHA_TRAVEL, captcha_answer_hash, digest
from conftest import upload


def challenge(context, *, expires_in=5):
    position = 580
    with context.db() as db:
        db.add(
            Captcha(
                id="challenge",
                answer_hash=captcha_answer_hash("challenge", round(position * CAPTCHA_TRAVEL / 1000)),
                expires_at=now() + timedelta(minutes=expires_in),
            )
        )
        db.commit()
    return {
        "username": "admin",
        "password": "testing-password-123",
        "captcha_id": "challenge",
        "captcha_position": position,
    }


def test_login_session_captcha_single_use_and_logout(context):
    client = context.client
    client.cookies.clear()
    payload = challenge(context)
    result = client.post("/api/auth/login", json=payload)
    assert result.status_code == 200
    assert "HttpOnly" in result.headers["set-cookie"]
    assert "SameSite=strict" in result.headers["set-cookie"]
    assert client.post("/api/auth/login", json=payload).status_code == 400
    csrf = result.json()["csrf_token"]
    assert client.get("/api/auth/me").json()["username"] == "admin"
    client.headers["X-CSRF-Token"] = csrf
    assert client.post("/api/auth/logout", json={}).status_code == 200
    assert client.get("/api/media").status_code == 401


def test_new_login_expires_after_30_days(context, monkeypatch):
    monkeypatch.delenv("SESSION_HOURS", raising=False)
    config = settings()
    default = Settings(_env_file=None, database_url=config.database_url)
    assert default.session_hours == 720
    monkeypatch.setattr(config, "session_hours", default.session_hours)

    client = context.client
    client.cookies.clear()
    payload = challenge(context)
    login_started = now()
    response = client.post("/api/auth/login", json=payload)
    assert response.status_code == 200
    assert "Max-Age=2592000" in response.headers["set-cookie"]
    with context.db() as db:
        session = db.get(UserSession, digest(response.cookies["yearly_session"]))
        duration = timedelta(days=30)
        assert login_started + duration <= session.expires_at <= now() + duration
        session.expires_at = now() - timedelta(seconds=1)
        db.commit()
    assert client.get("/api/auth/me").status_code == 401


def test_private_routes_and_roles(context):
    result = upload(context)
    client = context.client
    client.cookies.clear()
    for path in [
        "/api/media",
        "/api/children",
        "/api/events",
        "/api/stats",
        "/api/export/manifest",
        f"/api/media/{result['media_id']}/files/{result['tasks'][0]['file_id']}/url",
    ]:
        assert client.get(path).status_code == 401
    client.cookies.set("yearly_session", "viewer")
    client.headers["X-CSRF-Token"] = "csrf-viewer"
    assert client.get("/api/media").status_code == 200
    assert (
        client.post(
            "/api/children", json={"name": "test", "birthday": "2020-01-01"}
        ).status_code
        == 403
    )
    assert client.post("/api/events", json={"title": "test"}).status_code == 403
    for path in ["/api/users", "/api/settings", "/api/export/manifest"]:
        assert client.get(path).status_code == 403
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    assert (
        client.post(
            "/api/children", json={"name": "test", "birthday": "2020-01-01"}
        ).status_code
        == 200
    )
    assert (
        client.post(
            "/api/users", json={"username": "test", "password": "a-long-password"}
        ).status_code
        == 403
    )


def test_csrf_origin_and_rate_limit(context):
    client = context.client
    data = {"name": "test", "birthday": "2020-01-01"}
    client.headers["X-CSRF-Token"] = "bad"
    assert client.post("/api/children", json=data).status_code == 403
    client.headers["X-CSRF-Token"] = "csrf-admin"
    client.headers["Origin"] = "https://evil.invalid"
    assert client.post("/api/children", json=data).status_code == 403
    client.headers["Origin"] = "http://testserver"
    for _ in range(10):
        assert (
            client.post(
                "/api/auth/login",
                json={
                    "username": "wrong",
                    "password": "wrong",
                    "captcha_id": "missing",
                    "captcha_position": 580,
                },
            ).status_code
            == 400
        )
    assert (
        client.post(
            "/api/auth/login",
            json={
                "username": "wrong",
                "password": "wrong",
                "captcha_id": "missing",
                "captcha_position": 580,
            },
        ).status_code
        == 429
    )


def test_password_change_invalidates_sessions(context):
    client = context.client
    assert (
        client.post(
            "/api/auth/password",
            json={
                "old_password": "testing-password-123",
                "new_password": "new-long-password",
            },
        ).status_code
        == 200
    )
    assert client.get("/api/auth/me").status_code == 401


def test_arbitrary_file_signing_denied(context):
    result = upload(context)
    mid = result["media_id"]
    fid = result["tasks"][0]["file_id"]
    assert (
        context.client.get(f"/api/media/{mid}/files/{fid + 100}/url").status_code == 404
    )


def test_slider_captcha_and_secure_cookie(context, monkeypatch):
    monkeypatch.setattr("app.security.secrets.randbelow", lambda _: 70)
    result = context.client.get("/api/auth/captcha")
    assert result.status_code == 200
    assert result.headers["cache-control"] == "no-store"
    data = result.json()
    assert set(data) == {"id", "image", "piece", "width", "height", "piece_size", "environment"}
    assert 1.6 < data["width"] / data["height"] < 2.0
    for key, size in (("image", (data["width"], data["height"])), ("piece", (data["piece_size"],) * 2)):
        prefix, encoded = data[key].split(",", 1)
        assert prefix == "data:image/png;base64"
        with Image.open(io.BytesIO(base64.b64decode(encoded))) as rendered:
            assert rendered.size == size
            if key == "piece":
                alpha = rendered.getchannel("A")
                assert alpha.getpixel((0, 0)) == 0
                assert alpha.getpixel((26, 8)) == 255
                assert alpha.getpixel((45, 29)) == 0
    monkeypatch.setattr(settings(), "cookie_secure", True)
    payload = {
        "username": "admin", "password": "testing-password-123", "captcha_id": data["id"],
        "captcha_position": round(150 * 1000 / CAPTCHA_TRAVEL),
    }
    response = context.client.post("/api/auth/login", json=payload)
    assert response.status_code == 200
    assert "Secure" in response.headers["set-cookie"]


def test_slider_rejects_expired_misaligned_and_malformed_submissions(context):
    client = context.client
    payload = challenge(context, expires_in=-1)
    assert client.post("/api/auth/login", json=payload).status_code == 400
    payload = challenge(context)
    rejected = client.post("/api/auth/login", json={**payload, "captcha_position": 1001})
    assert rejected.status_code == 422 and payload["password"] not in rejected.text
    assert client.post("/api/auth/login", json={**payload, "captcha_position": 10}).status_code == 400
    assert client.post("/api/auth/login", json=payload).status_code == 400


def test_prefixed_session_is_secure_and_removed_on_logout(context, monkeypatch):
    from fastapi.testclient import TestClient
    from app.main import app

    monkeypatch.setattr(settings(), "app_base_path", "/yearly")
    monkeypatch.setattr(settings(), "allowed_origin", "https://testserver")
    monkeypatch.setattr(settings(), "cookie_secure", True)
    monkeypatch.setattr(app, "root_path", "/yearly")
    client = TestClient(app, base_url="https://testserver", headers={"Origin": "https://testserver"})
    response = client.post("/yearly/api/auth/login", json=challenge(context))
    assert response.status_code == 200
    assert "Path=/yearly/" in response.headers["set-cookie"]
    assert "Secure" in response.headers["set-cookie"]
    uploads = client.get("/yearly/api/uploads")
    assert uploads.status_code == 200
    assert client.get("/api/uploads").status_code == 401
    client.headers["X-CSRF-Token"] = response.json()["csrf_token"]
    logout = client.post("/yearly/api/auth/logout", json={})
    assert logout.status_code == 200
    assert "Path=/yearly/" in logout.headers["set-cookie"]
    assert client.get("/yearly/api/uploads").status_code == 401
