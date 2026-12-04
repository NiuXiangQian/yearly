"""Exercise fingerprinting and the admin review with synthetic media."""
import io
import subprocess
from pathlib import Path

import imageio_ffmpeg
from PIL import Image, ImageDraw
from sqlalchemy import select

from app.db import now
from app.duplicates import detect_batch, relation, video_fingerprint, visual_fingerprint
from app.models import Media, MediaDuplicateIndex, MediaDuplicatePair
from app.previews import generate_display_one
from conftest import add_display_preview, file_payload, upload


def jpeg(image, quality, caption=""):
    out = io.BytesIO()
    image.save(out, "JPEG", quality=quality, comment=caption.encode())
    return out.getvalue()


def run_detection(context):
    with context.db() as db:
        while generate_display_one(db, context.storage):
            pass
        while detect_batch(db, context.storage):
            pass


def test_historical_and_new_copies_can_be_reviewed_ignored_or_kept(context):
    image_path = Path(__file__).parents[1] / "app" / "captcha_art" / "forest-bridge.jpg"
    image = Image.open(image_path).convert("RGB")
    buffer = io.BytesIO()
    image.save(buffer, "PNG")
    original = buffer.getvalue()
    old = upload(context, content=original, files=[dict(file_payload(original, "camera.png"), mime_type="image/png")],
                 width=image.width, height=image.height)["media_id"]
    client = context.client
    route = "/api/curation/duplicates"
    assert client.get(route).json()["scanned"] == 0
    run_detection(context)
    assert client.get(route).json() == dict(items=[], next_cursor=None, scanned=1, total=1, failed=0)

    small = image.resize((image.width // 2, image.height // 2))
    export = jpeg(small, 38)
    new = upload(context, content=export, files=[file_payload(export, "chat-export.jpg")], taken="2025-12-05T08:45:00",
                 width=small.width, height=small.height)["media_id"]
    assert client.post("/api/shares", json={"media_ids": [new], "hours": 1}).status_code == 200
    assert client.post("/api/shares", json={"start_date": "2025-12-05", "end_date": "2025-12-05"}).status_code == 200
    run_detection(context)

    result = client.get(route).json()
    assert result["scanned"] == result["total"] == 2
    pair, = result["items"]
    assert pair["kind"] == "photo"
    assert pair["status"] == "pending"
    assert pair["recommended_id"] == old
    assert [copy["media"]["id"] for copy in pair["copies"]] == [old, new]
    assert [copy["active_share_count"] for copy in pair["copies"]] == [0, 2]
    assert pair["copies"][0]["media"]["files"][0]["sha256"] != pair["copies"][1]["media"]["files"][0]["sha256"]
    assert "oss_object_key" not in str(result)

    pair_path = f"{route}/{pair['id']}"
    client.cookies.set("yearly_session", "member")
    client.headers["X-CSRF-Token"] = "csrf-member"
    assert client.get(route).status_code == 403
    assert client.post(pair_path, json={"status": "duplicate"}).status_code == 403
    keep_path = f"{pair_path}/keep"
    assert client.post(keep_path, json={"media_id": new}).status_code == 403
    client.cookies.set("yearly_session", "admin")
    client.headers["X-CSRF-Token"] = "csrf-admin"
    assert client.post(pair_path, json={"status": "trash"}).status_code == 422
    assert client.post(pair_path, json={"status": "duplicate"}).status_code == 200
    with context.db() as db:
        assert all(db.get(Media, mid).status == "active" for mid in (old, new))
    assert client.get(route).json()["items"] == []
    assert client.get(route + "?scope=reviewed").json()["items"][0]["status"] == "duplicate"

    assert client.post(pair_path, json={"status": "different"}).status_code == 200
    assert client.get(route + "?scope=reviewed").json()["items"][0]["status"] == "different"
    assert client.post(pair_path, json={"status": "ignored"}).status_code == 200
    with context.db() as db:
        db.delete(db.get(MediaDuplicateIndex, new))
        db.commit()
    run_detection(context)
    assert client.get(route).json()["items"] == []
    assert client.get(route + "?scope=reviewed").json()["items"][0]["status"] == "ignored"
    assert client.post(keep_path, json={"media_id": max(old, new) + 1}).status_code == 422
    assert client.get("/api/media?status=deleted").json()["items"] == []

    # Keeping the smaller version is allowed even when the original was recommended.
    response = client.post(keep_path, json={"media_id": new})
    assert response.status_code == 200
    assert response.json() == {"trashed_id": old}
    assert client.get(f"/api/media/{new}").status_code == 200
    assert [item["id"] for item in client.get("/api/media?status=deleted").json()["items"]] == [old]
    assert client.get(route + "?scope=reviewed").json()["items"] == []
    assert client.post(keep_path, json={"media_id": old}).status_code == 404
    assert client.get(f"/api/media/{new}").status_code == 200
    assert client.post(f"/api/media/{old}/restore").status_code == 200
    assert client.get(route + "?scope=reviewed").json()["items"][0]["status"] == "duplicate"


def test_distinct_nearby_capture_times_exclude_burst_frames_from_review(context):
    image_path = Path(__file__).parents[1] / "app" / "captcha_art" / "forest-bridge.jpg"
    with Image.open(image_path) as image:
        first = upload(context, content=jpeg(image, 92, "frame 1"), taken="2025-12-05T08:45:00.100",
                       original_offset_minutes=480)["media_id"]
        second = upload(context, content=jpeg(image, 92, "frame 2"), taken="2025-12-05T08:45:00.125",
                        original_offset_minutes=480)["media_id"]
    run_detection(context)

    client = context.client
    route = "/api/curation/duplicates"
    assert client.get(route).json() == dict(items=[], next_cursor=None, scanned=2, total=2, failed=0)
    with context.db() as db:
        pair_id = db.scalars(select(MediaDuplicatePair.id)).one()
    assert client.post(f"{route}/{pair_id}", json={"status": "duplicate"}).status_code == 404
    assert client.post(f"{route}/{pair_id}/keep", json={"media_id": first}).status_code == 404
    assert client.get("/api/media?status=deleted").json()["items"] == []

    # A saved candidate is re-evaluated against corrected times without rescanning previews.
    for taken, offset, visible in (
        ("2025-12-05T09:45:00.100", 540, True),
        ("2025-12-05T09:45:02.100", 540, False),
        ("2025-12-05T09:45:02.101", 540, True),
        ("2025-12-05T08:44:59.099", None, False),
    ):
        assert client.put(f"/api/media/{second}", json={
            "corrected_taken_at_local": taken, "corrected_offset_minutes": offset,
        }).status_code == 200
        assert [item["id"] for item in client.get(route).json()["items"]] == ([pair_id] if visible else [])

    assert client.put(f"/api/media/{second}", json={"time_unknown": True}).status_code == 200
    assert client.get(route).json()["items"][0]["id"] == pair_id
    with context.db() as db:
        media = db.get(Media, second)
        media.original_time_source = "file_modified"
        media.time_confidence = "low"
        db.commit()
    assert client.put(f"/api/media/{second}", json={}).status_code == 200
    assert client.get(route).json()["items"][0]["id"] == pair_id
    assert client.put(f"/api/media/{second}", json={
        "corrected_taken_at_local": "2025-12-05T08:45:00.125",
    }).status_code == 200
    assert client.get(route).json()["items"] == []


def test_corrupt_preview_retries_and_local_changes_are_not_reported(context):
    route = "/api/curation/duplicates"
    image = Image.new("RGB", (320, 220), "white")
    draw = ImageDraw.Draw(image)
    draw.ellipse((65, 25, 255, 210), fill="silver", outline="black", width=7)
    draw.rectangle((135, 126, 185, 167), fill="black")
    file = upload(context, content=jpeg(image, 95))
    preview = add_display_preview(context, file, b"bad image preview")
    with context.db() as db:
        assert detect_batch(db, context.storage)
        failed = db.get(MediaDuplicateIndex, file["media_id"])
        assert failed.retry_at > now() and failed.fingerprint is None
        assert not detect_batch(db, context.storage)
        failed.retry_at = now()
        db.commit()
    assert context.client.get(route).json()["failed"] == 1
    context.storage.objects[preview.thumbnail_key] = jpeg(image, 75)
    with context.db() as db:
        assert detect_batch(db, context.storage)
    draw.rectangle((145, 130, 176, 154), fill="silver")
    upload(context, content=jpeg(image, 60))
    run_detection(context)
    assert context.client.get(route).json() == dict(items=[], next_cursor=None, scanned=2, total=2, failed=0)


def test_reencoded_video_matches_but_replaced_audio_and_live_motion_are_checked(tmp_path):
    ffmpeg = [imageio_ffmpeg.get_ffmpeg_exe(), "-loglevel", "error", "-y"]
    original, reencoded, changed_audio = (tmp_path / f"{name}.mp4" for name in ("original", "export", "different"))
    subprocess.run(
        [*ffmpeg, "-f", "lavfi", "-i", "testsrc2=size=240x160:rate=30:duration=2.5",
         "-f", "lavfi", "-i", "sine=frequency=440:duration=2.5", "-c:v", "libx264", "-c:a", "aac", str(original)],
        check=True,
    )
    subprocess.run(
        [*ffmpeg, "-i", str(original), "-vf", "scale=180:120,fps=24", "-c:v", "libx264", "-crf", "28",
         "-c:a", "aac", "-b:a", "48k", str(reencoded)], check=True,
    )
    subprocess.run(
        [*ffmpeg, "-i", str(original), "-f", "lavfi", "-i", "sine=frequency=880:duration=2.5",
         "-map", "0:v", "-map", "1:a", "-c:v", "copy", "-c:a", "aac", str(changed_audio)], check=True,
    )

    def fingerprint(path):
        frames, duration, audio = video_fingerprint(path)
        return dict(still=None, frames=frames, duration=duration, audio=audio)

    first, export, dubbed = map(fingerprint, (original, reencoded, changed_audio))
    assert relation(first, export) == "video"
    assert relation(first, dubbed) is None
    still = visual_fingerprint(Image.new("RGB", (300, 200), "salmon"))
    assert relation(dict(first, still=still), dict(export, still=still)) == "live_photo"
    assert relation(dict(first, still=still), dict(dubbed, still=still)) == "still"
    assert relation(dict(first, still=still), dict(still=still, frames=[], duration=0, audio=None)) == "still"
