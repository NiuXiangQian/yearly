from contextlib import nullcontext
from datetime import timedelta
from threading import Event
from types import SimpleNamespace
from urllib.parse import urlsplit
from unittest.mock import Mock
import subprocess
import imageio_ffmpeg
from sqlalchemy import select

from app.db import now
from app.models import Media, MediaFile, VideoPreview
from app.previews import (
    generate_display_one,
    generate_one,
    generate_previews,
    transcode,
)
from app.video_decoding import normalize_quicktime
from conftest import add_display_preview, upload, file_payload


def test_original_can_be_unavailable_while_photo_previews_remain_available(context, monkeypatch):
    result = upload(context, files=[file_payload(name="photo.heic")])
    fid = result["tasks"][0]["file_id"]
    url = f"/api/media/{result['media_id']}/files/{fid}/url"
    assert context.client.get(url).json() == {"url": None, "status": "pending"}
    add_display_preview(context, result)
    for purpose in ("thumbnail", "preview"):
        data = context.client.get(url, params={"purpose": purpose}).json()
        assert data["status"] == "ready" and data["mime_type"] == "image/webp"
        assert urlsplit(data["url"]).path == "/api/cached-preview"
    monkeypatch.setattr(context.storage, "original_status", lambda file: "unavailable")
    download = context.client.get(url + "?download=true").json()
    assert download["status"] == "unavailable" and download["url"] is None
    assert context.client.get(url + "?purpose=anything").status_code == 422
    context.client.cookies.clear()
    assert context.client.get(url).status_code == 401


def test_pending_video_never_falls_back_to_original(context):
    result = upload(context, files=[file_payload(name="clip.mov")], media_type="video")
    url = f"/api/media/{result['media_id']}/files/{result['tasks'][0]['file_id']}/url"
    assert context.client.get(url).json() == {"url": None, "status": "pending"}
    assert context.client.get(url + "?purpose=thumbnail").json() == {"url": None, "status": "pending"}
    with context.db() as db:
        file = db.get(MediaFile, result["tasks"][0]["file_id"])
        row = VideoPreview(sha256=file.sha256, status="failed")
        db.add(row)
        db.commit()
        assert context.client.get(url).json() == {"url": None, "status": "failed"}
        row.status, row.object_key, row.file_size = "ready", "previews/test.mp4", 100
        db.commit()
    data = context.client.get(url).json()
    assert urlsplit(data["url"]).path == "/api/cached-preview" and data["file_size"] == 100


def test_worker_deduplicates_and_preserves_originals(context, monkeypatch):
    content = b"video-original"
    result = upload(
        context,
        content=content,
        files=[file_payload(content, "clip.mov")],
        media_type="video",
    )
    add_display_preview(context, result)
    # Historical duplicate rows can predate upload deduplication.
    with context.db() as db:
        file = db.get(MediaFile, result["tasks"][0]["file_id"])
        duplicate = Media(owner_id=1, media_type="video", status="active")
        db.add(duplicate)
        db.flush()
        values = {
            c.name: getattr(file, c.name)
            for c in MediaFile.__table__.columns
            if c.name != "id"
        }
        values.update(
            media_id=duplicate.id, oss_object_key=file.oss_object_key + "-legacy"
        )
        db.add(MediaFile(**values))
        db.commit()
        context.storage.objects[values["oss_object_key"]] = content
    originals = dict(context.storage.objects)
    download = Mock(wraps=context.storage.download_object)
    monkeypatch.setattr(context.storage, "download_object", download)
    monkeypatch.setattr(
        "app.previews.transcode", lambda source, target: target.write_bytes(b"mp4")
    )
    with context.db() as db:
        assert generate_one(db, context.storage)
        assert not generate_one(db, context.storage)
        preview = db.scalar(select(VideoPreview))
        assert preview.status == "ready" and preview.file_size == 3
        assert preview.object_key.startswith("previews/video-v1/")
    download.assert_called_once()
    assert context.storage.objects.pop(preview.object_key) == b"mp4"
    assert context.storage.objects == originals


def test_failed_transcode_keeps_original_and_marks_failure(context, monkeypatch):
    content = b"video-original"
    upload(
        context,
        content=content,
        files=[file_payload(content, "clip.mov")],
        media_type="video",
    )
    original_key = next(iter(context.storage.objects))
    context.storage.objects[original_key] = b"corrupted"
    encoder = Mock()
    monkeypatch.setattr("app.previews.transcode", encoder)
    with context.db() as db:
        assert generate_display_one(db, context.storage)
        assert generate_one(db, context.storage)
        assert db.scalar(select(VideoPreview)).status == "failed"
        assert not generate_one(db, context.storage)
    encoder.assert_not_called()
    assert context.storage.objects == {original_key: b"corrupted"}


def test_video_worker_retries_every_hour_until_success(context, monkeypatch):
    content = b"video-original"
    result = upload(
        context, content=content, files=[file_payload(content, "clip.mov")], media_type="video",
    )
    add_display_preview(context, result)
    transcodes = Mock(side_effect=subprocess.CalledProcessError(-9, ["ffmpeg"]))
    monkeypatch.setattr("app.previews.transcode", transcodes)
    clock = now().replace(microsecond=0)
    monkeypatch.setattr("app.previews.now", lambda: clock)
    url = f"/api/media/{result['media_id']}/files/{result['tasks'][0]['file_id']}/url"
    with context.db() as db:
        assert generate_one(db, context.storage)
        preview = db.scalar(select(VideoPreview))
        assert preview.retry_count == 0 and preview.error == "CalledProcessError"
        assert context.client.get(url).json() == {"url": None, "status": "failed"}
    for attempt in range(1, 4):
        clock += timedelta(minutes=59, seconds=59)
        with context.db() as db:
            assert not generate_one(db, context.storage)
        clock += timedelta(seconds=1)
        with context.db() as db:
            assert generate_one(db, context.storage)
            preview = db.scalar(select(VideoPreview))
            assert preview.status == "failed" and preview.retry_count == attempt
            assert not generate_one(db, context.storage)
    transcodes.side_effect = lambda source, target: target.write_bytes(b"mp4")
    clock += timedelta(hours=1)
    with context.db() as db:
        assert generate_one(db, context.storage)
        preview = db.scalar(select(VideoPreview))
        assert preview.status == "ready" and preview.error == ""
        assert preview.retry_count == 4 and transcodes.call_count == 5
        assert context.storage.objects[preview.object_key] == b"mp4"
    clock += timedelta(hours=1)
    with context.db() as db:
        assert not generate_one(db, context.storage)


def test_cover_worker_can_progress_while_transcoding(monkeypatch):
    started = Event()
    covered = Event()
    cover_clients = set()
    video_clients = set()

    def cover(db, storage):
        cover_clients.add(storage)
        assert started.wait(5)
        covered.set()
        return False

    def video(db, storage):
        video_clients.add(storage)
        started.set()
        assert covered.wait(5)
        return False

    lock = Mock()
    lock.scalar.return_value = 1
    db = Mock()
    db.scalar.return_value = None
    monkeypatch.setattr("app.previews.engine", SimpleNamespace(connect=lambda: nullcontext(lock)))
    monkeypatch.setattr("app.previews.SessionLocal", lambda: nullcontext(db))
    monkeypatch.setattr("app.previews.generate_display_one", cover)
    monkeypatch.setattr("app.previews.generate_one", video)
    monkeypatch.setattr("app.previews.detect_batch", lambda db, storage: False)
    generate_previews(object)
    assert len(cover_clients) == len(video_clients) == 1
    assert cover_clients.isdisjoint(video_clients)


def test_quicktime_hides_the_placeholder_only_when_a_final_movie_index_exists(tmp_path):
    source = tmp_path / "live.mov"
    partial = b"\0\0\0\x0cftypqt  \0\0\0\x0choovhead\0\0\0\x0cmdatdata"
    final_index = b"\0\0\0\x0cmoovtail"
    source.write_bytes(partial)
    normalize_quicktime(source)
    assert source.read_bytes() == partial
    source.write_bytes(partial + final_index)
    normalize_quicktime(source)
    assert source.read_bytes() == partial.replace(b"hoov", b"free") + final_index


def test_real_ffmpeg_outputs_small_portrait_h264_and_faststart(tmp_path):
    source, target = tmp_path / "source.mp4", tmp_path / "preview.mp4"
    exe = imageio_ffmpeg.get_ffmpeg_exe()
    subprocess.run(
        [
            exe,
            "-loglevel",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=1080x1920:rate=30",
            "-t",
            "1",
            "-c:v",
            "libx264",
            "-threads",
            "2",
            "-crf",
            "10",
            str(source),
        ],
        check=True,
    )
    transcode(source, target)
    info = subprocess.run(
        [exe, "-hide_banner", "-i", str(target)], capture_output=True, text=True
    ).stderr
    assert "720x1280" in info and "h264" in info and "yuv420p" in info
    assert target.stat().st_size < source.stat().st_size
    data = target.read_bytes()
    assert data.index(b"moov") < data.index(b"mdat")


def test_real_ffmpeg_converts_4k_hevc_hlg_to_sdr(tmp_path):
    source, target = tmp_path / "hdr.mp4", tmp_path / "preview.mp4"
    exe = imageio_ffmpeg.get_ffmpeg_exe()
    subprocess.run(
        [
            exe,
            "-loglevel", "error",
            "-filter_threads", "1",
            "-f", "lavfi",
            "-i", "testsrc2=size=3840x2160:rate=30",
            "-t", "0.4",
            "-pix_fmt", "yuv420p10le",
            "-c:v", "libx265",
            "-preset", "ultrafast",
            "-x265-params",
            "pools=1:frame-threads=1:log-level=error:"
            "colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc",
            "-color_primaries", "bt2020",
            "-color_trc", "arib-std-b67",
            "-colorspace", "bt2020nc",
            str(source),
        ],
        check=True,
    )
    source_info = subprocess.run(
        [exe, "-hide_banner", "-i", str(source)], capture_output=True, text=True
    ).stderr
    assert "arib-std-b67" in source_info and "yuv420p10le" in source_info
    transcode(source, target)
    info = subprocess.run(
        [exe, "-hide_banner", "-i", str(target)], capture_output=True, text=True
    ).stderr
    assert "1280x720" in info and "h264" in info and "yuv420p" in info
    assert "bt709" in info and "arib-std-b67" not in info
    data = target.read_bytes()
    assert data.index(b"moov") < data.index(b"mdat")
