import hashlib
import hmac
import io
import random
import secrets
from datetime import timedelta
from argon2 import PasswordHasher
from argon2.exceptions import VerificationError
from fastapi import Depends, HTTPException, Request
from PIL import Image, ImageDraw
from sqlalchemy import delete
from .config import settings
from .db import get_db, now
from .models import User, UserSession, Captcha

passwords = PasswordHasher(time_cost=3, memory_cost=32768, parallelism=2)
DUMMY_HASH = passwords.hash("unused-timing-equalizer")
CAPTCHA_WIDTH = 320
CAPTCHA_HEIGHT = 80
CAPTCHA_PIECE_SIZE = 52
CAPTCHA_TRAVEL = CAPTCHA_WIDTH - CAPTCHA_PIECE_SIZE
CAPTCHA_TOLERANCE = 5


def digest(value: str):
    return hmac.new(
        settings().session_secret.encode(), value.encode(), hashlib.sha256
    ).hexdigest()


def current_user(request: Request, db=Depends(get_db)):
    token = request.cookies.get("yearly_session", "")
    session = db.get(UserSession, digest(token)) if token else None
    if not session or session.expires_at <= now():
        raise HTTPException(401, "请先登录")
    user = db.get(User, session.user_id)
    if not user or not user.active:
        raise HTTPException(401, "账户已停用")
    if request.method not in ("GET", "HEAD", "OPTIONS"):
        if request.headers.get("origin") != settings().allowed_origin:
            raise HTTPException(403, "请求来源校验失败")
        if not secrets.compare_digest(
            request.headers.get("x-csrf-token", ""), session.csrf_token
        ):
            raise HTTPException(403, "CSRF 校验失败")
    db.info["actor"] = user
    request.state.session = session
    return user


def editor(user=Depends(current_user)):
    if user.role not in ("admin", "member"):
        raise HTTPException(403, "需要家庭编辑权限")
    return user


def admin(user=Depends(current_user)):
    if user.role != "admin":
        raise HTTPException(403, "需要管理员权限")
    return user


def captcha_answer_hash(key: str, left: int):
    return digest(f"slider:{key}:{left}")


def make_captcha(db):
    key = secrets.token_urlsafe(24)
    left = 80 + secrets.randbelow(CAPTCHA_TRAVEL - 96)
    top = (CAPTCHA_HEIGHT - CAPTCHA_PIECE_SIZE) // 2
    image = Image.new("RGB", (CAPTCHA_WIDTH, CAPTCHA_HEIGHT), "#314e45")
    draw = ImageDraw.Draw(image)
    rng = random.Random(secrets.randbits(64))
    colors = ("#58786c", "#789383", "#a88e68", "#b6765a", "#dae1bc", "#223d37")
    for x in range(-30, CAPTCHA_WIDTH, 36):
        draw.polygon(
            [(x, 0), (x + 47, 0), (x + 85, CAPTCHA_HEIGHT), (x + 26, CAPTCHA_HEIGHT)],
            fill=rng.choice(colors),
        )
    for _ in range(32):
        x, y = rng.randrange(CAPTCHA_WIDTH), rng.randrange(CAPTCHA_HEIGHT)
        size = rng.randint(4, 24)
        draw.ellipse((x, y, x + size, y + size), outline=rng.choice(colors), width=2)

    piece = image.crop((left, top, left + CAPTCHA_PIECE_SIZE, top + CAPTCHA_PIECE_SIZE))
    mask = Image.new("L", piece.size)
    bounds = (0, 0, CAPTCHA_PIECE_SIZE - 1, CAPTCHA_PIECE_SIZE - 1)
    ImageDraw.Draw(mask).rounded_rectangle(bounds, radius=10, fill=255)
    inset = Image.blend(piece, Image.new("RGB", piece.size, "#152a23"), 0.75)
    image.paste(inset, (left, top), mask)
    draw.rounded_rectangle(
        (left, top, left + CAPTCHA_PIECE_SIZE - 1, top + CAPTCHA_PIECE_SIZE - 1),
        radius=10, outline="#e3e9da", width=2,
    )
    piece.putalpha(mask)
    ImageDraw.Draw(piece).rounded_rectangle(bounds, radius=10, outline="#f9f7ed", width=2)
    db.add(
        Captcha(
            id=key, answer_hash=captcha_answer_hash(key, left), expires_at=now() + timedelta(minutes=5)
        )
    )
    db.commit()
    return key, png(image), png(piece)


def png(image: Image.Image):
    with io.BytesIO() as output:
        image.save(output, "PNG")
        return output.getvalue()


def consume_captcha(db, key: str, position: int) -> bool:
    challenge = db.get(Captcha, key)
    if not challenge:
        return False
    left = round(position * CAPTCHA_TRAVEL / 1000)
    valid = challenge.expires_at > now() and any(
        secrets.compare_digest(challenge.answer_hash, captcha_answer_hash(key, candidate))
        for candidate in range(left - CAPTCHA_TOLERANCE, left + CAPTCHA_TOLERANCE + 1)
    )
    consumed = db.execute(delete(Captcha).where(Captcha.id == key)).rowcount == 1
    db.commit()
    return consumed and valid
