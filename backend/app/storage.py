from contextlib import closing
from functools import cached_property, lru_cache
from urllib.parse import quote

import oss2
from fastapi import HTTPException
from qcloud_cos.cos_exception import CosException

from .config import settings
from .cos_storage import COS_PREFIX, COSStorage
from .media_transfer import cached_preview_url

STORAGE_ERRORS = (oss2.exceptions.OssError, CosException)


class OSSStorage:
    def __init__(self, internal=False):
        cfg = settings()
        if not all([cfg.oss_bucket, cfg.oss_access_key_id, cfg.oss_access_key_secret]):
            raise HTTPException(503, "尚未配置私有 OSS，请管理员完成配置")
        auth = oss2.AuthV4(cfg.oss_access_key_id, cfg.oss_access_key_secret)
        self.bucket = oss2.Bucket(
            auth,
            (
                cfg.oss_internal_endpoint
                if internal and cfg.oss_internal_endpoint
                else cfg.oss_custom_domain or cfg.oss_endpoint
            ),
            cfg.oss_bucket,
            is_cname=bool(cfg.oss_custom_domain)
            and not (internal and cfg.oss_internal_endpoint),
            region=cfg.oss_region,
            connect_timeout=30,
            enable_crc=True,
        )

    @property
    def bucket_name(self):
        return self.bucket.bucket_name

    def initiate(self, file):
        return self.bucket.init_multipart_upload(
            file.oss_object_key,
            headers={
                "Content-Type": file.mime_type,
                "x-oss-storage-class": "Standard",
                "x-oss-meta-sha256": file.sha256,
                "x-oss-meta-client-crc64": file.crc64,
            },
        ).upload_id

    def parts(self, file, upload_id):
        parts = []
        marker = ""
        while True:
            result = self.bucket.list_parts(
                file.oss_object_key, upload_id, marker=marker
            )
            parts.extend(result.parts)
            if not result.is_truncated:
                return parts
            marker = result.next_marker

    def sign_part(self, file, upload_id, number):
        return self.bucket.sign_url(
            "PUT",
            file.oss_object_key,
            900,
            params={"uploadId": upload_id, "partNumber": str(number)},
        )

    def upload_part(self, file, upload_id, number, source):
        self.bucket.upload_part(file.oss_object_key, upload_id, number, source)

    def complete(self, file, upload_id, parts):
        self.bucket.complete_multipart_upload(
            file.oss_object_key,
            upload_id,
            [oss2.models.PartInfo(p.part_number, p.etag) for p in parts],
            headers={"x-oss-forbid-overwrite": "true"},
        )

    def head(self, file):
        try:
            result = self.bucket.head_object(file.oss_object_key)
        except oss2.exceptions.NoSuchKey:
            return None
        return {
            "size": result.content_length,
            "crc64": str(result.headers.get("x-oss-hash-crc64ecma", "")),
            "sha256": result.headers.get("x-oss-meta-sha256"),
        }

    def abort(self, file, upload_id):
        try:
            self.bucket.abort_multipart_upload(file.oss_object_key, upload_id)
        except oss2.exceptions.NoSuchUpload:
            pass

    def sign_get(self, key, expires, *, params=None):
        return self.bucket.sign_url("GET", key, expires, params=params or {})

    def download_url(self, file, attachment=False):
        params = {}
        if attachment:
            params["response-content-disposition"] = (
                "attachment; filename*=UTF-8''" + quote(file.original_filename)
            )
        return self.sign_get(file.oss_object_key, 300, params=params)

    @staticmethod
    def image_process(file, purpose):
        if file.mime_type.startswith("video/"):
            return "video/snapshot,t_0,f_jpg,w_480,h_0,m_fast"
        if file.mime_type.startswith("image/"):
            size, quality = (480, 70) if purpose == "thumbnail" else (1600, 80)
            return f"image/resize,m_lfit,w_{size},h_{size},limit_1/format,webp/quality,q_{quality}"
        raise HTTPException(422, "此格式暂无压缩预览，请主动查看或下载原文件")

    def image_url(self, file, purpose, expires=300):
        return self.sign_get(
            file.oss_object_key, expires, params={"x-oss-process": self.image_process(file, purpose)}
        )

    def open_object(self, key, process=""):
        result = self.bucket.get_object(key, params={"x-oss-process": process} if process else None)
        return result.content_length, result

    def download_object(self, key, destination, *, process=""):
        options = {"process": process} if process else {}
        self.bucket.get_object_to_file(key, str(destination), **options)

    def write_preview(self, key, source, mime_type):
        self.bucket.put_object_from_file(
            key, str(source),
            headers={
                "Content-Type": mime_type,
                "Cache-Control": "private, max-age=300",
                "x-oss-storage-class": "Standard",
            },
        )

    def object_size(self, key):
        return self.bucket.head_object(key).content_length

    def restore_file(self, file, source):
        oss2.resumable_upload(
            self.bucket, file.oss_object_key, str(source),
            headers={
                "x-oss-forbid-overwrite": "true",
                "Content-Type": file.mime_type,
                "x-oss-meta-sha256": file.sha256,
                "x-oss-meta-client-crc64": file.crc64,
            },
            multipart_threshold=16 * 1024**2,
            part_size=16 * 1024**2,
            num_threads=1,
        )

    def original_status(self, file, headers=None):
        if headers is None:
            headers = self.bucket.head_object(file.oss_object_key).headers
        storage_class = headers.get("x-oss-storage-class", "Standard")
        if storage_class not in {"Archive", "ColdArchive", "DeepColdArchive"}:
            return "ready"
        restore = headers.get("x-oss-restore", "")
        if 'ongoing-request="false"' in restore:
            return "ready"
        return "restoring" if 'ongoing-request="true"' in restore else "archived"

    def restore_original(self, file):
        headers = self.bucket.head_object(file.oss_object_key).headers
        status = self.original_status(file, headers)
        if status != "archived":
            return status
        try:
            self.bucket.restore_object(
                file.oss_object_key,
                input=oss2.models.RestoreConfiguration(
                    days=1,
                    job_parameters=(
                        oss2.models.RestoreJobParameters("Bulk")
                        if headers.get("x-oss-storage-class")
                        in {"ColdArchive", "DeepColdArchive"}
                        else None
                    ),
                ),
            )
        except oss2.exceptions.RestoreAlreadyInProgress:
            pass
        return "restoring"

    def configure_archive(self):
        try:
            rules = self.bucket.get_bucket_lifecycle().rules
        except oss2.exceptions.NoSuchLifecycle:
            rules = []
        tags = oss2.models.TaggingRule()
        tags.add("yearly-preview", "ready-v1")
        rule = oss2.models.LifecycleRule(
            "yearly-originals-deep-archive-v1",
            "originals/",
            tagging=oss2.models.Tagging(tags),
            storage_transitions=[
                oss2.models.StorageTransition(days=1, storage_class="DeepColdArchive")
            ],
        )
        rules = [r for r in rules if r.id != rule.id]
        self.bucket.put_bucket_lifecycle(oss2.models.BucketLifecycle([*rules, rule]))

    def mark_archive_ready(self, file):
        tags = self.bucket.get_object_tagging(file.oss_object_key).tag_set
        tags.add("yearly-preview", "ready-v1")
        self.bucket.put_object_tagging(file.oss_object_key, oss2.models.Tagging(tags))


class ObjectStorage:
    def __init__(self, internal=False):
        self.internal = internal

    @cached_property
    def oss(self):
        return OSSStorage(internal=self.internal)

    @cached_property
    def cos(self):
        return COSStorage()

    def for_key(self, key):
        # Originals and derivatives both retain the provider in their stored keys.
        return self.cos if key.startswith(COS_PREFIX) else self.oss

    def read_object(self, key):
        _, stream = self.for_key(key).open_object(key)
        with closing(stream):
            return stream.read()

    def download_object(self, key, destination):
        self.for_key(key).download_object(key, destination)

    def read_thumbnail(self, file, preview):
        if preview and preview.status == "ready":
            key, process = preview.thumbnail_key, ""
        elif file.oss_object_key.startswith(COS_PREFIX):
            raise HTTPException(409, "请等待影像预览生成完成")
        else:
            key, process = file.oss_object_key, OSSStorage.image_process(file, "thumbnail")
        _, stream = self.for_key(key).open_object(key, process)
        with closing(stream):
            limit = 1024 * 1024
            data = stream.read(limit + 1)
            if len(data) > limit:
                raise OSError("Thumbnail exceeds size limit")
            return data


@lru_cache
def get_storage():
    return ObjectStorage()


@lru_cache
def get_transfer_storage():
    return ObjectStorage(internal=True)


def preview_resource(db, storage, file, purpose, *, via, expires=300):
    from .models import DisplayPreview, VideoPreview, MediaFile
    from sqlalchemy import select

    if purpose == "preview" and file.mime_type.startswith("video/"):
        preview = db.get(VideoPreview, file.sha256)
        if not preview or preview.status != "ready":
            return {"url": None, "status": preview.status if preview else "pending"}
        key = preview.object_key
        mime = "video/mp4"
        return {
            "url": cached_preview_url(key, "", mime, expires) if via == "server" else storage.for_key(key).sign_get(key, expires),
            "status": "ready",
            "mime_type": mime,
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
        mime = "image/webp"
        return {
            "url": cached_preview_url(key, "", mime, expires) if via == "server" else storage.for_key(key).sign_get(key, expires),
            "status": "ready",
            "mime_type": mime,
            "file_size": (
                preview.thumbnail_size if purpose == "thumbnail" else preview.image_size
            ),
        }
    if file.oss_object_key.startswith(COS_PREFIX):
        if not file.mime_type.startswith(("image/", "video/")):
            raise HTTPException(422, "此格式暂无压缩预览，请主动查看或下载原文件")
        return {"url": None, "status": preview.status if preview else "pending"}
    # OSS image processing remains available while the worker builds persistent previews.
    mime = "image/jpeg" if file.mime_type.startswith("video/") else "image/webp"
    return {
        "url": (
            cached_preview_url(file.oss_object_key, OSSStorage.image_process(file, purpose), mime, expires)
            if via == "server" else storage.oss.image_url(file, purpose, expires=expires)
        ),
        "status": "ready",
        "mime_type": mime,
    }


def verify_object(file, info):
    if info is None:
        raise HTTPException(404, "对象存储中找不到原件")
    if (
        info["size"] != file.file_size
        or info["crc64"] != file.crc64
        or info["sha256"] != file.sha256
    ):
        raise HTTPException(409, "对象大小或完整性校验失败，请重新选择原文件核对")
