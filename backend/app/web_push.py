"""Opt-in Web Push. Keep provider requests out of upload transactions."""
import asyncio
import base64
import json
import logging
import re
from contextlib import asynccontextmanager, suppress
from datetime import timedelta
from functools import lru_cache
from pathlib import Path

from fastapi import APIRouter, Depends, HTTPException, Request
from sqlalchemy import delete, func, select, update
from sqlalchemy.exc import IntegrityError

from .config import settings
from .db import SessionLocal, get_db, now
from .family_updates import batch_summaries, private_response
from .models import User, UserSession, WebPushTarget
from .security import current_user, digest

router = APIRouter(prefix="/api/family/push", tags=["family"], dependencies=[Depends(private_response)])
# Untrusted subscriptions must never make the server contact arbitrary hosts.
PROVIDER = re.compile(
    r"https://(?:web\.push\.apple\.com/|fcm\.googleapis\.com/fcm/send/|"
    r"updates\.push\.services\.mozilla\.com/wpush/v[12]/)[A-Za-z0-9_:=-]{8,2048}"
)


@lru_cache(maxsize=1)
def public_key(path):
    from cryptography.hazmat.primitives import serialization as s
    from cryptography.hazmat.primitives.asymmetric import ec

    key = s.load_pem_private_key(Path(path).read_bytes(), password=None)
    if not isinstance(key, ec.EllipticCurvePrivateKey) or not isinstance(key.curve, ec.SECP256R1):
        raise RuntimeError("Web Push 需要 P-256 密钥")
    raw = key.public_key().public_bytes(s.Encoding.X962, s.PublicFormat.UncompressedPoint)
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()


def subscription_data(data):
    from cryptography.hazmat.primitives.asymmetric import ec

    try:
        endpoint = data["endpoint"]
        if not PROVIDER.fullmatch(endpoint):
            raise ValueError
        keys = {}
        for name, size in (("p256dh", 65), ("auth", 16)):
            raw = data["keys"][name]
            if not re.fullmatch(r"[A-Za-z0-9_-]{20,90}={0,2}", raw):
                raise ValueError
            decoded = base64.urlsafe_b64decode(raw + "===")
            if len(decoded) != size:
                raise ValueError
            if name == "p256dh":
                ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), decoded)
            keys[name] = raw
        return {"endpoint": endpoint, "keys": keys}
    except (KeyError, TypeError, ValueError):
        raise HTTPException(422, "浏览器推送订阅无效，请重新订阅") from None


@router.get("")
def status(request: Request, db=Depends(get_db), user=Depends(current_user)):
    path = settings().web_push_private_key_path
    enabled = db.scalar(select(WebPushTarget.id).where(WebPushTarget.session_id == request.state.session.id))
    return {"available": bool(path), "public_key": public_key(path) if path else "", "enabled": bool(path and enabled)}


@router.put("")
def subscribe(data: dict, request: Request, db=Depends(get_db), user=Depends(current_user)):
    if not settings().web_push_private_key_path:
        raise HTTPException(503, "站点未开启网页推送")
    subscription = subscription_data(data)
    key = digest(subscription["endpoint"])
    session = request.state.session.id
    existing = db.scalar(select(WebPushTarget).where(WebPushTarget.endpoint_hash == key).with_for_update())
    if existing:
        if existing.subscription != subscription:
            raise HTTPException(409, "订阅已变化，请关闭通知后重新开启")
        if existing.session_id == session:
            return {"enabled": True}
    # Re-login on the same browser replaces the old binding, never its pending work.
    db.execute(delete(WebPushTarget).where(
        (WebPushTarget.session_id == session) | (WebPushTarget.endpoint_hash == key)))
    db.add(WebPushTarget(session_id=session, endpoint_hash=key, subscription=subscription))
    try:
        db.commit()
    except IntegrityError:
        raise HTTPException(409, "订阅已变化，请刷新后重试") from None
    return {"enabled": True}


@router.delete("")
def unsubscribe(request: Request, db=Depends(get_db), user=Depends(current_user)):
    db.execute(delete(WebPushTarget).where(WebPushTarget.session_id == request.state.session.id))
    db.commit()
    return {"enabled": False}


def enqueue(db, notices):
    if not notices or not settings().web_push_private_key_path:
        return
    db.flush()
    due = now() + timedelta(seconds=15)
    scheduled = set()
    for notice in notices:
        if notice.user_id in scheduled:
            continue
        scheduled.add(notice.user_id)
        sessions = select(UserSession.id).where(UserSession.user_id == notice.user_id, UserSession.expires_at > now())
        db.execute(update(WebPushTarget).where(WebPushTarget.session_id.in_(sessions)).values(
            first_notice=func.least(func.coalesce(WebPushTarget.first_notice, notice.id), notice.id),
            due_at=func.least(func.coalesce(WebPushTarget.due_at, due), due),
            revision=WebPushTarget.revision + 1, attempts=0,
        ).execution_options(synchronize_session=False))


def send(subscription, batches):
    import requests
    from pywebpush import WebPushException, webpush

    class DirectSession(requests.Session):
        def post(self, url, **options):
            return super().post(url, allow_redirects=False, **options)

    cfg = settings()
    with DirectSession() as client:
        client.trust_env = False
        try:
            response = webpush(
                subscription_data(subscription),
                data=json.dumps({"kind": "family-upload", "batches": batches}, ensure_ascii=False),
                vapid_private_key=cfg.web_push_private_key_path, vapid_claims={"sub": cfg.allowed_origin},
                ttl=600, timeout=8, requests_session=client,
            )
            return response.status_code
        except WebPushException as exc:
            return exc.response.status_code if exc.response is not None else 503


def deliver_one(factory=SessionLocal):
    """Lease one target, recheck visibility, release DB resources before network I/O."""
    with factory() as db:
        target = db.scalar(select(WebPushTarget).where(WebPushTarget.due_at <= now())
                           .order_by(WebPushTarget.due_at).limit(1).with_for_update())
        if not target:
            return False
        session = db.get(UserSession, target.session_id)
        user = session and db.get(User, session.user_id)
        if not user or not user.active or session.expires_at <= now():
            db.delete(target)
            db.commit()
            return True
        # Keep the encrypted payload small even with long Unicode display names.
        pending = batch_summaries(db, user, target.first_notice - 1, limit=7)
        if not pending:
            target.first_notice = target.due_at = None
            db.commit()
            return True
        target.due_at = now() + timedelta(seconds=90)
        tid, revision, subscription, attempts = target.id, target.revision, target.subscription, target.attempts
        db.commit()
    try:
        code = send(subscription, pending[:6])
    except Exception:
        # Provider exceptions can contain subscription credentials.
        code = 503
    with factory() as db:
        same = (WebPushTarget.id == tid, WebPushTarget.revision == revision)
        if code in (404, 410):
            db.execute(delete(WebPushTarget).where(*same))
        elif (code == 429 or code >= 500) and attempts < 4:
            db.execute(update(WebPushTarget).where(*same).values(
                attempts=attempts + 1, due_at=now() + timedelta(seconds=30 * 2**attempts)))
        else:
            if not 200 <= code < 300:
                logging.warning("Family push failed (HTTP %d)", code)
            row = db.get(WebPushTarget, tid, with_for_update=True)
            if row and row.subscription == subscription:
                # A new batch can arrive while the network request is in flight.
                more = len(pending) > 6 or row.revision != revision
                row.first_notice = pending[:6][-1]["last_id"] + 1 if more else None
                # Floor to DATETIME(3) so the next poll can pick up the backlog immediately.
                ready = now()
                row.due_at = ready.replace(microsecond=ready.microsecond // 1000 * 1000) if more else None
                row.attempts = 0
        db.commit()
    return True


async def _run():
    while True:
        try:
            if await asyncio.to_thread(deliver_one):
                continue
        except Exception:
            logging.warning("Family push queue unavailable, retrying")
        await asyncio.sleep(5)


@asynccontextmanager
async def worker():
    cfg = settings()
    if not cfg.web_push_private_key_path:
        yield
        return
    public_key(cfg.web_push_private_key_path)
    task = asyncio.create_task(_run())
    try:
        yield
    finally:
        task.cancel()
        with suppress(asyncio.CancelledError):
            await task
