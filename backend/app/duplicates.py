"""Detect different encodings of the same family media from existing previews."""

import base64
import io
import json
import logging
import math
import re
import struct
import subprocess
import tempfile
import zlib
from datetime import timedelta
from pathlib import Path
from statistics import median
from typing import TypedDict

import imageio_ffmpeg
from PIL import Image, ImageOps
from sqlalchemy import and_, case, or_, select
from sqlalchemy.orm import aliased

from .db import now
from .models import DisplayPreview, Media, MediaDuplicateIndex, MediaDuplicatePair, MediaFile, VideoPreview
from .video_decoding import video_decode_lock


log = logging.getLogger(__name__)
VERSION = 1
HASH_DISTANCE = 7
SAMPLE_SIZE = 48
FRAME_POSITIONS = (0, .16, .33, .5, .66, .82, .9)
VIDEO_FRAME_SIZE = 96
COSINES = tuple(tuple(math.cos(math.pi * (i + .5) * k / 32) for i in range(32)) for k in range(8))
WINDOWS = tuple(
    tuple((y + dy) * SAMPLE_SIZE + x + dx for dy in range(8) for dx in range(8))
    for y in range(0, SAMPLE_SIZE, 8) for x in range(0, SAMPLE_SIZE, 8)
)
BANDS = (MediaDuplicateIndex.band_0, MediaDuplicateIndex.band_1,
         MediaDuplicateIndex.band_2, MediaDuplicateIndex.band_3)


class Visual(TypedDict):
    bits: int
    aspect: float
    luma: str
    color: str


class Fingerprint(TypedDict):
    still: Visual | None
    frames: list[list[Visual]]
    duration: float
    audio: list[list[float] | None] | None


def visual_fingerprint(image: Image.Image) -> Visual:
    rgb = ImageOps.exif_transpose(image).convert("RGB")
    gray = rgb.convert("L")
    pixels = gray.resize((32, 32), Image.Resampling.LANCZOS).tobytes()
    # Keep the lowest spatial frequencies, excluding overall brightness (DC).
    rows = [
        [sum(value * weight for value, weight in zip(pixels[y:y + 32], weights)) for weights in COSINES]
        for y in range(0, len(pixels), 32)
    ]
    coefficients = [
        round(sum(row[x] * weight for row, weight in zip(rows, weights)), 6)
        for y, weights in enumerate(COSINES) for x in range(8) if x or y
    ]
    threshold = median(coefficients)
    return {
        "bits": sum((value > threshold) << i for i, value in enumerate(coefficients)),
        "aspect": rgb.width / rgb.height,
        "luma": base64.b64encode(gray.resize((SAMPLE_SIZE, SAMPLE_SIZE), Image.Resampling.LANCZOS).tobytes()).decode(),
        "color": base64.b64encode(rgb.resize((8, 8), Image.Resampling.BOX).tobytes()).decode(),
    }


def matching_image(left: Visual, right: Visual) -> bool:
    if abs(math.log(left["aspect"] / right["aspect"])) > .045:
        return False
    if (left["bits"] ^ right["bits"]).bit_count() > HASH_DISTANCE:
        return False
    colors = zip(base64.b64decode(left["color"]), base64.b64decode(right["color"]))
    if sum(abs(a - b) for a, b in colors) > 14 * 8 * 8 * 3:
        return False

    pixels_left, pixels_right = base64.b64decode(left["luma"]), base64.b64decode(right["luma"])
    scores = []
    for window in WINDOWS:
        a = [pixels_left[i] for i in window]
        b = [pixels_right[i] for i in window]
        mean_a, mean_b = sum(a) / 64, sum(b) / 64
        var_a = sum(x * x for x in a) / 64 - mean_a ** 2
        var_b = sum(y * y for y in b) / 64 - mean_b ** 2
        covariance = sum(x * y for x, y in zip(a, b)) / 64 - mean_a * mean_b
        # Local SSIM helps distinguish burst photos that differ in one small area.
        score = ((2 * mean_a * mean_b + 6.5) * (2 * covariance + 58.5)
                 / ((mean_a ** 2 + mean_b ** 2 + 6.5) * (var_a + var_b + 58.5)))
        if score < .70:
            return False
        scores.append(score)
    return sum(scores) >= .94 * len(WINDOWS) and sum(score < .85 for score in scores) <= 3


def video_fingerprint(source: Path) -> tuple[list[list[Visual]], float, list[list[float] | None] | None]:
    ffmpeg = [imageio_ffmpeg.get_ffmpeg_exe(), "-hide_banner", "-nostdin", "-threads", "1", "-filter_threads", "1"]
    info = subprocess.run([*ffmpeg, "-i", str(source)], capture_output=True, text=True, timeout=20).stderr
    clock = re.search(r"Duration: (\d+):(\d+):(\d+(?:\.\d+)?)", info)
    if not clock:
        raise ValueError("视频预览缺少时长")
    hours, minutes, seconds = map(float, clock.groups())
    duration = hours * 3600 + minutes * 60 + seconds
    if duration <= 0:
        raise ValueError("视频预览时长为零")

    frames = []
    frame_size = VIDEO_FRAME_SIZE
    frame_bytes = frame_size ** 2 * 3
    filters = (f"fps=30,scale={frame_size}:{frame_size}:force_original_aspect_ratio=decrease,"
               f"pad={frame_size}:{frame_size}:(ow-iw)/2:(oh-ih)/2")
    for fraction in FRAME_POSITIONS:
        # Nearby frames absorb the small timing shifts caused by frame-rate conversion.
        position = max(0, min(duration * fraction - 1 / 30, duration - 1 / 15))
        output = subprocess.run(
            [*ffmpeg, "-loglevel", "error", "-ss", f"{position:.4f}", "-i", str(source),
             "-map", "0:v:0", "-frames:v", "3", "-vf", filters, "-pix_fmt", "rgb24",
             "-c:v", "rawvideo", "-threads", "1", "-f", "rawvideo", "pipe:1"],
            check=True, capture_output=True, timeout=20,
        ).stdout
        if not output:
            raise ValueError("视频预览缺少采样画面")
        frames.append([
            visual_fingerprint(Image.frombytes("RGB", (frame_size, frame_size), output[i:i + frame_bytes]))
            for i in range(0, len(output), frame_bytes)
        ])

    audio = None
    if re.search(r"Stream #[^\n]+: Audio:", info):
        audio = []
        window = min(.64, duration)
        for fraction in (.15, .5, .85):
            position = max(0, min(duration * fraction - window / 2, duration - window))
            pcm = subprocess.run(
                [*ffmpeg, "-loglevel", "error", "-ss", f"{position:.4f}", "-i", str(source),
                 "-map", "0:a:0", "-t", f"{window:.4f}", "-ac", "1", "-ar", "4000", "-f", "s16le", "pipe:1"],
                check=True, capture_output=True, timeout=20,
            ).stdout
            count = round(window * 4000 / 8)
            for i in range(8):
                samples = [v for (v,) in struct.iter_unpack("<h", pcm[2 * i * count:2 * (i + 1) * count])]
                energy = sum(v * v for v in samples)
                # Compare short-window tone and texture without storing playable audio.
                audio.append(None if energy <= 64 ** 2 * max(1, len(samples)) else [
                    round(sum(a * b for a, b in zip(samples, samples[lag:])) / energy, 3)
                    for lag in (1, 2, 4, 8, 16)
                ])
    return frames, duration, audio


def matching_motion(left: Fingerprint, right: Fingerprint) -> bool:
    if not left["frames"] or not right["frames"]:
        return False
    duration = max(left["duration"], right["duration"])
    if abs(left["duration"] - right["duration"]) > min(.5, max(.15, duration * .01)):
        return False
    frames_match = [
        any(matching_image(a, b) for a in left_segment for b in right_segment)
        for left_segment, right_segment in zip(left["frames"], right["frames"], strict=True)
    ]
    if not frames_match[0] or not frames_match[-1] or sum(frames_match) < len(frames_match) - 1:
        return False
    audio_left, audio_right = left["audio"], right["audio"]
    if audio_left is None or audio_right is None:
        return audio_left == audio_right
    matching_windows = [
        a == b if a is None or b is None else sum(abs(x - y) for x, y in zip(a, b, strict=True)) <= .85
        for a, b in zip(audio_left, audio_right, strict=True)
    ]
    return all(sum(matching_windows[i:i + 8]) >= 6 for i in (0, 8, 16))


def relation(left: Fingerprint, right: Fingerprint) -> str | None:
    still_left, still_right = left["still"], right["still"]
    if still_left is None or still_right is None:
        return "video" if still_left is None and still_right is None and matching_motion(left, right) else None
    if not matching_image(still_left, still_right):
        return None
    if not left["frames"] and not right["frames"]:
        return "photo"
    return "live_photo" if matching_motion(left, right) else "still"


def detect_batch(db, storage):
    original, motion = aliased(MediaFile), aliased(MediaFile)
    video = Media.media_type == "video"
    live = Media.media_type == "live_photo"
    sources = db.execute(
        select(Media.id, Media.media_type, DisplayPreview.thumbnail_key, VideoPreview.object_key)
        .join(original, and_(original.media_id == Media.id, original.file_role == "original",
                             original.upload_status == "complete"))
        .outerjoin(motion, and_(motion.media_id == Media.id, motion.file_role == "live_video",
                               motion.upload_status == "complete", live))
        .outerjoin(DisplayPreview, DisplayPreview.sha256 == original.sha256)
        .outerjoin(VideoPreview, VideoPreview.sha256 == case((video, original.sha256), else_=motion.sha256))
        .outerjoin(MediaDuplicateIndex, MediaDuplicateIndex.media_id == Media.id)
        .where(
            Media.status == "active", Media.purpose == "memory", Media.media_type.in_(("photo", "video", "live_photo")),
            or_(video, and_(DisplayPreview.status == "ready", DisplayPreview.thumbnail_key != "")),
            or_(~(video | live), and_(VideoPreview.status == "ready", VideoPreview.object_key != "")),
            or_(MediaDuplicateIndex.media_id.is_(None), MediaDuplicateIndex.version != VERSION,
                MediaDuplicateIndex.retry_at <= now()),
        )
        .order_by(Media.id)
        .limit(12)
    ).all()
    db.rollback()
    for source in sources:
        index_source(db, storage, source)
    return bool(sources)


def index_source(db, storage, source):
    mid, media_type, thumbnail_key, video_key = source
    try:
        fingerprint: Fingerprint = {"still": None, "frames": [], "duration": 0, "audio": None}
        if media_type != "video":
            with Image.open(io.BytesIO(storage.read_thumbnail(thumbnail_key))) as image:
                fingerprint["still"] = visual_fingerprint(image)
        if video_key:
            with tempfile.TemporaryDirectory(prefix="yearly-duplicate-") as directory:
                video = Path(directory) / "preview.mp4"
                storage.download_object(video_key, video)
                with video_decode_lock:
                    frames, duration, audio = video_fingerprint(video)
                fingerprint.update(frames=frames, duration=duration, audio=audio)
    except Exception as exc:
        row = db.get(MediaDuplicateIndex, mid) or MediaDuplicateIndex(media_id=mid)
        row.version, row.fingerprint, row.retry_at = VERSION, None, now() + timedelta(hours=1)
        db.add(row)
        db.commit()
        log.warning("Duplicate fingerprint failed: media=%s type=%s", mid, type(exc).__name__)
        return

    if still := fingerprint["still"]:
        bits = still["bits"]
    else:
        hashes = [segment[len(segment) // 2]["bits"] for segment in fingerprint["frames"]]
        bits = sum((sum((value >> i) & 1 for value in hashes) > len(hashes) // 2) << i for i in range(64))
    values = [(bits >> (i * 16)) & 0xffff for i in range(len(BANDS))]
    # Within seven changed bits, at least one of the four bands differs by at most one bit.
    lookups = [
        select(MediaDuplicateIndex.media_id).where(column.in_([value, *(value ^ (1 << i) for i in range(16))]))
        for column, value in zip(BANDS, values)
    ]
    candidate_ids = lookups[0].union(*lookups[1:]).subquery()
    candidates = db.execute(
        select(MediaDuplicateIndex.media_id, MediaDuplicateIndex.fingerprint)
        .join(candidate_ids, candidate_ids.c.media_id == MediaDuplicateIndex.media_id)
        .join(Media, Media.id == MediaDuplicateIndex.media_id)
        .where(
            MediaDuplicateIndex.version == VERSION, MediaDuplicateIndex.media_id != mid,
            MediaDuplicateIndex.fingerprint.is_not(None),
            (Media.media_type == "video") if media_type == "video" else (Media.media_type != "video"),
        )
    ).all()
    for other, data in candidates:
        kind = relation(fingerprint, json.loads(zlib.decompress(data)))
        if kind:
            left, right = sorted((mid, other))
            pair = db.scalar(select(MediaDuplicatePair).where(
                MediaDuplicatePair.left_media_id == left, MediaDuplicatePair.right_media_id == right,
            ))
            if pair is None:
                pair = MediaDuplicatePair(left_media_id=left, right_media_id=right)
                db.add(pair)
            pair.version, pair.kind = VERSION, kind
    row = db.get(MediaDuplicateIndex, mid) or MediaDuplicateIndex(media_id=mid)
    row.version, row.retry_at = VERSION, None
    row.band_0, row.band_1, row.band_2, row.band_3 = values
    row.fingerprint = zlib.compress(json.dumps(fingerprint, separators=(",", ":")).encode())
    db.add(row)
    db.commit()
