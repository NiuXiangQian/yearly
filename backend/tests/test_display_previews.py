from datetime import timedelta
from io import BytesIO
from pathlib import Path
import subprocess
from types import SimpleNamespace
from unittest.mock import Mock

import imageio_ffmpeg
import pytest
from PIL import Image
from qcloud_cos.cos_exception import CosServiceError
from sqlalchemy import select

from app.cos_storage import COSStorage
from app.db import now
from app.models import MediaFile, DisplayPreview, VideoPreview
from app.previews import (
    DISPLAY_PREVIEW_RETRY_DELAY,
    MAX_DISPLAY_PREVIEW_RETRIES,
    generate_display_one,
    generate_one,
)
from conftest import upload, file_payload


def image_bytes(format="JPEG"):
    stream = BytesIO()
    Image.new("RGB", (40, 60), "red").save(stream, format)
    return stream.getvalue()


@pytest.mark.parametrize("deleted", [False, True])
def test_display_images_are_generated_from_verified_cos_original(context, deleted):
    content = image_bytes()
    result = upload(context, content=content, files=[file_payload(content)])
    mid, fid = result["media_id"], result["tasks"][0]["file_id"]
    if deleted:
        assert context.client.delete(f"/api/media/{mid}").status_code == 200
    with context.db() as db:
        assert generate_display_one(db, context.storage)
        assert not generate_display_one(db, context.storage)
        preview = db.scalar(select(DisplayPreview))
        assert preview.status == "ready"
        for key in (preview.thumbnail_key, preview.image_key):
            with Image.open(BytesIO(context.storage.objects[key])) as image:
                assert image.format == "WEBP"
        assert context.storage.objects[db.get(MediaFile, fid).oss_object_key] == content
    route = f"/api/media/{mid}/files/{fid}/url"
    response = context.client.get(route, params={"status": "deleted" if deleted else "active"})
    assert response.status_code == 200
    assert "/api/cached-preview?" in response.json()["url"]
    assert response.json()["mime_type"] == "image/webp"


def test_failed_display_upload_does_not_publish_partial_preview(context, monkeypatch):
    content = image_bytes()
    upload(context, content=content, files=[file_payload(content)])
    monkeypatch.setattr(context.storage, "write_preview", Mock(side_effect=OSError("interrupted")))
    with context.db() as db:
        assert generate_display_one(db, context.storage)
        preview = db.scalar(select(DisplayPreview))
        for attempt in range(1, MAX_DISPLAY_PREVIEW_RETRIES + 1):
            assert preview.status == "processing" and preview.retry_count == attempt
            assert not generate_display_one(db, context.storage)
            preview.updated_at = now() - DISPLAY_PREVIEW_RETRY_DELAY - timedelta(seconds=1)
            db.commit()
            assert generate_display_one(db, context.storage)
        assert preview.status == "failed" and preview.thumbnail_key == "" and preview.image_key == ""
        assert not generate_display_one(db, context.storage)


def test_video_poster_reuses_compressed_video(context, monkeypatch):
    content = b"original"
    result = upload(context, content=content, files=[file_payload(content, "clip.mov")], media_type="video")
    compressed_key = "previews/existing.mp4"
    context.storage.objects[compressed_key] = b"compressed"
    download = Mock(wraps=context.storage.download_object)
    monkeypatch.setattr(context.storage, "download_object", download)
    monkeypatch.setattr(
        "app.previews.subprocess.run", lambda args, **kw: Path(args[-1]).write_bytes(image_bytes("WEBP")),
    )
    with context.db() as db:
        file = db.get(MediaFile, result["tasks"][0]["file_id"])
        db.add(VideoPreview(sha256=file.sha256, status="ready", object_key=compressed_key, file_size=10))
        db.commit()
        assert generate_display_one(db, context.storage)
        assert db.scalar(select(DisplayPreview)).status == "ready"
    assert download.call_args.args[0] == compressed_key


def test_video_cover_is_published_before_transcoding(context, tmp_path):
    source = tmp_path / "original.mp4"
    subprocess.run(
        [
            imageio_ffmpeg.get_ffmpeg_exe(), "-loglevel", "error", "-f", "lavfi",
            "-i", "testsrc2=size=640x360:rate=10", "-t", "0.5", "-c:v", "libx264",
            str(source),
        ],
        check=True,
    )
    data = source.read_bytes()
    result = upload(
        context, content=data, files=[file_payload(data, "clip.mp4")], media_type="video",
    )
    fid = result["tasks"][0]["file_id"]
    route = f"/api/media/{result['media_id']}/files/{fid}/url"
    with context.db() as db:
        assert not generate_one(db, context.storage)
        assert generate_display_one(db, context.storage)
        file = db.get(MediaFile, fid)
        display = db.get(DisplayPreview, file.sha256)
        with Image.open(BytesIO(context.storage.objects[display.thumbnail_key])) as cover:
            assert cover.format == "WEBP"
            assert max(cover.size) == 480
        assert db.get(VideoPreview, file.sha256) is None
        assert context.client.get(route + "?purpose=thumbnail").json()["status"] == "ready"
        assert context.client.get(route).json() == {"status": "pending", "url": None}
        assert generate_one(db, context.storage)
        preview = db.get(VideoPreview, file.sha256)
        assert preview.status == "ready"
        assert context.client.get(route).json()["mime_type"] == "video/mp4"
        assert context.storage.objects[file.oss_object_key] == data


def test_archive_original_api_requires_explicit_restore_and_authenticated_access(
    context, monkeypatch
):
    result = upload(context)
    mid, fid = result["media_id"], result["tasks"][0]["file_id"]
    monkeypatch.setattr(context.storage, "original_status", lambda file: "archived")
    restore = Mock(return_value="restoring")
    monkeypatch.setattr(context.storage, "restore_original", restore)
    path = f"/api/media/{mid}/files/{fid}"
    data = context.client.get(path + "/url?purpose=original").json()
    assert data["status"] == "archived" and data["url"] is None
    restore.assert_not_called()
    assert (
        context.client.post(path + "/restore", json={}).json()["status"] == "restoring"
    )
    assert (
        context.client.post(
            f"/api/media/{mid}/files/999999/restore", json={}
        ).status_code
        == 404
    )
    context.client.cookies.clear()
    assert context.client.post(path + "/restore", json={}).status_code == 401


def test_cos_restore_status_and_bulk_request_are_idempotent():
    storage = COSStorage.__new__(COSStorage)
    storage.bucket_name = "test-cos"
    storage.client = Mock()
    file = SimpleNamespace(oss_object_key="originals/file.jpg")
    storage.client.head_object.side_effect = CosServiceError("HEAD", b"", 404)
    assert storage.original_status(file) == "unavailable"
    storage.client.head_object.side_effect = None
    headers = {"x-cos-storage-class": "DEEP_ARCHIVE"}
    storage.client.head_object.return_value = headers
    assert storage.original_status(file) == "archived"
    assert storage.restore_original(file) == "restoring"
    assert storage.client.restore_object.call_args.kwargs["RestoreRequest"] == {
        "Days": 1, "CASJobParameters": {"Tier": "Bulk"},
    }
    storage.client.restore_object.reset_mock()
    headers["x-cos-restore"] = 'ongoing-request="true"'
    assert storage.restore_original(file) == "restoring"
    storage.client.restore_object.assert_not_called()
    headers["x-cos-restore"] = 'ongoing-request="false", expiry-date="tomorrow"'
    assert storage.original_status(file) == "ready"
