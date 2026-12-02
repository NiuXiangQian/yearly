from functools import lru_cache

from fastapi import HTTPException
from qcloud_cos.cos_exception import CosException
from sqlalchemy import select

from .cos_storage import COSStorage
from .media_transfer import cached_preview_url
from .models import DisplayPreview, MediaFile, VideoPreview


STORAGE_ERRORS = (CosException,)


@lru_cache
def get_storage():
    return COSStorage()


def preview_resource(db, file, purpose, *, expires=300):
    if purpose == "preview" and file.mime_type.startswith("video/"):
        preview = db.get(VideoPreview, file.sha256)
        if not preview or preview.status != "ready":
            return {"url": None, "status": preview.status if preview else "pending"}
        return {
            "url": cached_preview_url(preview.object_key, "video/mp4", expires),
            "status": "ready",
            "mime_type": "video/mp4",
            "file_size": preview.file_size,
        }
    sha256 = file.sha256
    if file.file_role == "preview":
        sha256 = (
            db.scalar(
                select(MediaFile.sha256)
                .where(
                    MediaFile.media_id == file.media_id,
                    MediaFile.file_role == "original",
                )
                .order_by(MediaFile.id)
                .limit(1)
            )
            or sha256
        )
    preview = db.get(DisplayPreview, sha256)
    if preview and preview.status == "ready":
        key = preview.thumbnail_key if purpose == "thumbnail" else preview.image_key
        return {
            "url": cached_preview_url(key, "image/webp", expires),
            "status": "ready",
            "mime_type": "image/webp",
            "file_size": preview.thumbnail_size if purpose == "thumbnail" else preview.image_size,
        }
    if not file.mime_type.startswith(("image/", "video/")):
        raise HTTPException(422, "此格式暂无压缩预览，请主动查看或下载原文件")
    return {"url": None, "status": preview.status if preview else "pending"}


def verify_object(file, info):
    if info is None:
        raise HTTPException(404, "对象存储中找不到原件")
    if (
        info["size"] != file.file_size
        or info["crc64"] != file.crc64
        or info["sha256"] != file.sha256
    ):
        raise HTTPException(409, "对象大小或完整性校验失败，请重新选择原文件核对")
