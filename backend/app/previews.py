"""Persistent browsing derivatives generated from COS originals."""

import logging
import subprocess
import tempfile
from concurrent.futures import FIRST_EXCEPTION, ThreadPoolExecutor, wait
from datetime import timedelta
from pathlib import Path
from threading import Event

import imageio_ffmpeg
from PIL import Image, ImageOps
from pillow_heif import register_heif_opener
from sqlalchemy import select, text, or_, update
from sqlalchemy.orm import aliased

from .backup import hash_file
from .config import settings
from .cos_quota import watch_standard_quota
from .db import SessionLocal, engine, now
from .duplicates import detect_batch
from .models import Media, MediaDuplicateIndex, MediaFile, VideoPreview, DisplayPreview
from .video_decoding import normalize_quicktime, video_decode_lock

log = logging.getLogger(__name__)
register_heif_opener()
MAX_DISPLAY_PREVIEW_RETRIES = 2
DISPLAY_PREVIEW_RETRY_DELAY = timedelta(seconds=30)
VIDEO_PREVIEW_RETRY_DELAY = timedelta(hours=1)


def tone_mapping_filters(ffmpeg, source):
    # iPhone HLG/PQ recordings need tone mapping for portable SDR previews.
    info = subprocess.run(
        [ffmpeg, "-hide_banner", "-threads", "1", "-i", str(source)],
        capture_output=True,
        text=True,
    ).stderr
    if "arib-std-b67" in info or "smpte2084" in info:
        return [
            "zscale=t=linear:npl=100",
            "format=gbrpf32le",
            "zscale=p=bt709",
            "tonemap=tonemap=hable:desat=0",
            "zscale=t=bt709:m=bt709:r=tv",
        ]
    return []


def transcode(source: Path, output: Path):
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    filters = [
        "scale=w='if(gte(iw,ih),min(1280,iw),min(720,iw))':"
        "h='if(gte(iw,ih),min(720,ih),min(1280,ih))':"
        "force_original_aspect_ratio=decrease:force_divisible_by=2",
    ]
    filters += tone_mapping_filters(ffmpeg, source)
    filters += ["fps=30", "format=yuv420p", "setsar=1"]
    subprocess.run(
        [
            ffmpeg,
            "-hide_banner",
            "-loglevel",
            "error",
            "-abort_on",
            "empty_output_stream",
            "-y",
            # Bound decoder and filter memory as well as encoder threads. On
            # 4K HDR clips, automatic threading exceeds the 512 MiB worker limit.
            "-threads",
            "1",
            "-filter_threads",
            "1",
            "-i",
            str(source),
            "-map",
            "0:v:0",
            "-map",
            "0:a:0?",
            "-map_metadata",
            "-1",
            "-vf",
            ",".join(filters),
            "-c:v",
            "libx264",
            "-preset",
            "fast",
            "-crf",
            "28",
            "-maxrate",
            "2200k",
            "-bufsize",
            "4400k",
            "-threads",
            "2",
            "-c:a",
            "aac",
            "-b:a",
            "96k",
            "-ac",
            "2",
            "-movflags",
            "+faststart",
            str(output),
        ],
        check=True,
        capture_output=True,
        text=True,
    )


def download_original(storage, file, source):
    storage.download_object(file.oss_object_key, source)
    if source.stat().st_size != file.file_size or hash_file(source) != file.sha256:
        raise ValueError("原件完整性校验失败")


def pending_display_preview():
    return or_(
        DisplayPreview.sha256.is_(None),
        (DisplayPreview.status == "processing") & or_(
            DisplayPreview.retry_count == 0,
            DisplayPreview.updated_at <= now() - DISPLAY_PREVIEW_RETRY_DELAY,
        ),
    )


def record_preview_failure(preview, label, file_id, exc):
    preview.error = type(exc).__name__
    exit_code = getattr(exc, "returncode", None)
    if isinstance(preview, VideoPreview):
        preview.updated_at = now()
    elif not isinstance(exc, ValueError) and preview.retry_count < MAX_DISPLAY_PREVIEW_RETRIES:
        preview.retry_count += 1
        log.warning(
            "%s preview retry scheduled: file=%s type=%s exit=%s retry=%s",
            label, file_id, preview.error, exit_code, preview.retry_count,
        )
        return
    preview.status = "failed"
    log.error("%s preview failed: file=%s type=%s exit=%s", label, file_id, preview.error, exit_code)


def generate_one(db, storage):
    file = db.scalar(
        select(MediaFile)
        .join(Media, Media.id == MediaFile.media_id)
        .join(DisplayPreview, DisplayPreview.sha256 == MediaFile.sha256)
        .outerjoin(VideoPreview, VideoPreview.sha256 == MediaFile.sha256)
        .where(
            Media.status.in_(["active", "deleted"]),
            MediaFile.upload_status == "complete",
            MediaFile.mime_type.like("video/%"),
            DisplayPreview.status.in_(["ready", "failed"]),
            or_(
                VideoPreview.sha256.is_(None),
                VideoPreview.status == "processing",
                (VideoPreview.status == "failed")
                & (VideoPreview.updated_at <= now() - VIDEO_PREVIEW_RETRY_DELAY),
            ),
        )
        .order_by(MediaFile.file_size, MediaFile.id)
        .limit(1)
    )
    if not file:
        return False
    preview = db.get(VideoPreview, file.sha256)
    if not preview:
        preview = VideoPreview(sha256=file.sha256)
        db.add(preview)
    elif preview.status == "failed":
        # Persist the attempt before transcoding so a worker restart respects its cooldown.
        preview.retry_count += 1
        preview.updated_at = now()
    db.commit()
    try:
        with tempfile.TemporaryDirectory(prefix="yearly-preview-") as directory:
            source, output = Path(directory) / "source", Path(directory) / "preview.mp4"
            download_original(storage, file, source)
            normalize_quicktime(source)
            with video_decode_lock:
                transcode(source, output)
            key = f"previews/video-v1/{file.sha256}.mp4"
            storage.write_preview(key, output, "video/mp4")
            preview.object_key = key
            preview.file_size = output.stat().st_size
            preview.status, preview.error = "ready", ""
        log.info(
            "Video preview ready: file=%s original=%s preview=%s",
            file.id,
            file.file_size,
            preview.file_size,
        )
    except Exception as exc:
        record_preview_failure(preview, "Video", file.id, exc)
    db.commit()
    return True


def render_photo_previews(storage, file, source, outputs):
    download_original(storage, file, source)
    with Image.open(source) as original:
        original.draft("RGB", (1600, 1600))
        with ImageOps.exif_transpose(original) as oriented:
            for field, target in outputs:
                size, quality = (480, 70) if field == "thumbnail" else (1600, 80)
                with oriented.copy() as resized:
                    resized.thumbnail((size, size), Image.Resampling.LANCZOS)
                    if resized.mode not in {"RGB", "RGBA"}:
                        with resized.convert("RGB") as rgb:
                            rgb.save(target, "WEBP", quality=quality, icc_profile=oriented.info.get("icc_profile", b""))
                    else:
                        resized.save(target, "WEBP", quality=quality, icc_profile=oriented.info.get("icc_profile", b""))


def generate_display_one(db, storage):
    compatible_image = aliased(MediaFile)
    file = db.scalar(
        select(MediaFile)
        .join(Media, Media.id == MediaFile.media_id)
        .outerjoin(DisplayPreview, DisplayPreview.sha256 == MediaFile.sha256)
        .where(
            Media.status.in_(["active", "deleted"]),
            MediaFile.upload_status == "complete",
            MediaFile.file_role.in_(["original", "live_video"]),
            or_(
                MediaFile.mime_type.like("image/%"),
                MediaFile.mime_type.like("video/%"),
                ~MediaFile.mime_type.like("video/%")
                & (MediaFile.file_role == "original")
                & select(compatible_image.id).where(
                    compatible_image.media_id == MediaFile.media_id,
                    compatible_image.file_role == "preview",
                    compatible_image.upload_status == "complete",
                    compatible_image.mime_type.like("image/%"),
                ).exists(),
            ),
            pending_display_preview(),
        )
        .order_by(MediaFile.file_size, MediaFile.id)
        .limit(1)
    )
    if not file:
        return False
    preview = db.get(DisplayPreview, file.sha256)
    if not preview:
        preview = DisplayPreview(sha256=file.sha256)
        db.add(preview)
    db.commit()
    image_source = file
    if file.file_role == "original" and not file.mime_type.startswith("video/"):
        image_source = (
            db.scalar(
                select(MediaFile)
                .where(
                    MediaFile.media_id == file.media_id,
                    MediaFile.file_role == "preview",
                    MediaFile.upload_status == "complete",
                    MediaFile.mime_type.like("image/%"),
                )
                .order_by(MediaFile.id)
                .limit(1)
            )
            or file
        )
    try:
        with tempfile.TemporaryDirectory(prefix="yearly-display-") as directory:
            directory = Path(directory)
            thumbnail, image = directory / "thumbnail.webp", directory / "preview.webp"
            outputs = [("thumbnail", thumbnail)]
            if file.mime_type.startswith("video/"):
                video = db.get(VideoPreview, file.sha256)
                source = directory / "video"
                ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
                filters = ["scale=480:480:force_original_aspect_ratio=decrease:force_divisible_by=2"]
                use_video_preview = video and video.status == "ready"
                if use_video_preview:
                    storage.download_object(video.object_key, source)
                else:
                    download_original(storage, file, source)
                    normalize_quicktime(source)
                with video_decode_lock:
                    if not use_video_preview:
                        filters += tone_mapping_filters(ffmpeg, source)
                    filters.append("format=yuv420p")
                    subprocess.run(
                        [
                            ffmpeg,
                            "-loglevel",
                            "error",
                            "-abort_on",
                            "empty_output",
                            "-y",
                            "-threads",
                            "1",
                            "-filter_threads",
                            "1",
                            "-i",
                            str(source),
                            "-map",
                            "0:v:0",
                            "-frames:v",
                            "1",
                            "-vf",
                            ",".join(filters),
                            "-c:v",
                            "libwebp",
                            "-quality",
                            "70",
                            "-threads",
                            "1",
                            str(thumbnail),
                        ],
                        check=True,
                        capture_output=True,
                    )
            else:
                outputs.append(("image", image))
                render_photo_previews(storage, image_source, directory / "original", outputs)
            for field, target in outputs:
                with Image.open(target) as result:
                    if result.format != "WEBP":
                        raise ValueError("预览输出格式错误")
                    result.verify()
                key = f"previews/display-v1/{file.sha256}/{target.name}"
                storage.write_preview(key, target, "image/webp")
                size = target.stat().st_size
                if storage.object_size(key) != size:
                    raise ValueError("预览上传大小校验失败")
                setattr(preview, field + "_key", key)
                setattr(preview, field + "_size", size)
            preview.status, preview.error = "ready", ""
        log.info("Display preview ready: file=%s", file.id)
    except Exception as exc:
        record_preview_failure(preview, "Display", file.id, exc)
    db.commit()
    return True


def generate_previews(storage_factory, watch=False, retry_failed=False):
    stopping = Event()
    quota_until = settings().cos_standard_quota_until if watch else None

    def run(work, preceding=None):
        storage = storage_factory()
        with SessionLocal() as db:
            while not stopping.is_set():
                # A one-shot run drains each queue after its inputs stop arriving.
                drain_until_empty = not watch and (preceding is None or preceding.done())
                if work(db, storage):
                    continue
                waiting_to_retry = (
                    drain_until_empty
                    and work is generate_display_one
                    and db.scalar(
                        select(DisplayPreview.sha256).where(
                            DisplayPreview.status == "processing",
                            DisplayPreview.retry_count > 0,
                            DisplayPreview.updated_at > now() - DISPLAY_PREVIEW_RETRY_DELAY,
                        ).limit(1)
                    ) is not None
                )
                db.rollback()
                if drain_until_empty and not waiting_to_retry:
                    return
                stopping.wait(2)

    # One service per database. Each thread owns its SQL session and COS client.
    with engine.connect() as lock:
        if not lock.scalar(
            text("SELECT GET_LOCK(CONCAT(DATABASE(), '-video-preview'), 0)")
        ):
            raise RuntimeError("此数据库已有视频预览任务正在运行")
        try:
            if retry_failed:
                with SessionLocal() as db:
                    for model in (VideoPreview, DisplayPreview):
                        db.execute(
                            update(model).where(model.status == "failed").values(
                                status="processing", retry_count=0,
                            )
                        )
                    db.execute(update(MediaDuplicateIndex).where(
                        MediaDuplicateIndex.retry_at.is_not(None),
                    ).values(retry_at=now()))
                    db.commit()
            with ThreadPoolExecutor(max_workers=4 if quota_until else 3, thread_name_prefix="preview") as pool:
                covers = pool.submit(run, generate_display_one)
                video = pool.submit(run, generate_one, covers)
                duplicates = pool.submit(run, detect_batch, video)
                try:
                    remaining = {covers, video, duplicates}
                    if quota_until:
                        checkpoint = settings().media_transfer_directory / "cos-standard-quota.last-upload"
                        remaining.add(pool.submit(
                            watch_standard_quota, storage_factory, stopping, quota_until, checkpoint,
                        ))
                    while remaining:
                        completed, remaining = wait(
                            remaining, timeout=15, return_when=FIRST_EXCEPTION
                        )
                        for job in completed:
                            job.result()
                        lock.execute(text("SELECT 1"))
                finally:
                    stopping.set()
        finally:
            lock.execute(
                text("SELECT RELEASE_LOCK(CONCAT(DATABASE(), '-video-preview'))")
            )
