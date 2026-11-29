import hashlib
import hmac
import io
import random
import secrets
from datetime import timedelta
from functools import lru_cache
from pathlib import Path
from argon2 import PasswordHasher
from argon2.exceptions import VerificationError
from fastapi import Depends, HTTPException, Request
from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageOps
from sqlalchemy import delete
from .config import settings
from .db import get_db, now
from .models import User, UserSession, Captcha

passwords = PasswordHasher(time_cost=3, memory_cost=32768, parallelism=2)
DUMMY_HASH = passwords.hash("unused-timing-equalizer")
CAPTCHA_WIDTH = 320
CAPTCHA_HEIGHT = 176
CAPTCHA_PIECE_SIZE = 52
CAPTCHA_TRAVEL = CAPTCHA_WIDTH - CAPTCHA_PIECE_SIZE
CAPTCHA_TOLERANCE = 5
CAPTCHA_SCENES = ("coastal-path.jpg", "forest-bridge.jpg", "stone-stream.jpg")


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


@lru_cache(maxsize=len(CAPTCHA_SCENES))
def _captcha_scene(name: str) -> Image.Image:
    with Image.open(Path(__file__).with_name("captcha_art") / name) as photo:
        return photo.convert("RGB")


def _captcha_background() -> Image.Image:
    rng = random.Random(secrets.randbits(64))
    photo = _captcha_scene(rng.choice(CAPTCHA_SCENES))
    if rng.randrange(2):
        photo = ImageOps.mirror(photo)
    aspect = CAPTCHA_WIDTH / CAPTCHA_HEIGHT
    crop_width = int(min(photo.width, photo.height * aspect) * rng.uniform(0.82, 0.98))
    crop_height = round(crop_width / aspect)
    x = rng.randint(0, photo.width - crop_width)
    y = rng.randint(0, photo.height - crop_height)
    return photo.resize(
        (CAPTCHA_WIDTH, CAPTCHA_HEIGHT), Image.Resampling.LANCZOS,
        box=(x, y, x + crop_width, y + crop_height),
    )


@lru_cache(maxsize=1)
def _captcha_masks() -> tuple[Image.Image, Image.Image]:
    scale = 4
    size = CAPTCHA_PIECE_SIZE
    mask = Image.new("L", (size * scale, size * scale))
    draw = ImageDraw.Draw(mask)
    draw.rounded_rectangle((4 * scale, 13 * scale, 47 * scale, 47 * scale), radius=5 * scale, fill=255)
    draw.ellipse((19 * scale, 4 * scale, 33 * scale, 19 * scale), fill=255)
    draw.ellipse((40 * scale, 23 * scale, 55 * scale, 37 * scale), fill=0)
    mask = mask.resize((size, size), Image.Resampling.LANCZOS)
    outline = ImageChops.subtract(mask, mask.filter(ImageFilter.MinFilter(5)))
    return mask, outline


def make_captcha(db):
    key = secrets.token_urlsafe(24)
    left = 80 + secrets.randbelow(CAPTCHA_TRAVEL - 96)
    top = (CAPTCHA_HEIGHT - CAPTCHA_PIECE_SIZE) // 2
    image = _captcha_background()
    source = image.crop((left, top, left + CAPTCHA_PIECE_SIZE, top + CAPTCHA_PIECE_SIZE))
    mask, outline = _captcha_masks()
    highlight = Image.new("RGB", source.size, "#f2f7fb")
    piece = Image.composite(highlight, source, outline).convert("RGBA")
    piece.putalpha(mask)
    recess = Image.blend(source, Image.new("RGB", source.size, "#182230"), 0.72)
    rim = Image.blend(source, highlight, 0.58)
    image.paste(Image.composite(rim, recess, outline), (left, top), mask)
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
