from contextlib import closing
from dataclasses import dataclass
from urllib.parse import urlsplit

from fastapi import HTTPException
from qcloud_cos import CosConfig, CosS3Client
from qcloud_cos.cos_exception import CosServiceError
from requests import Session
from requests.structures import CaseInsensitiveDict

from .config import settings


UPLOAD_PART_SIZE = 128 * 1024 * 1024
SIMPLE_COPY_LIMIT = 5 * 1024**3
DEEP_ARCHIVE = "DEEP_ARCHIVE"


@dataclass
class UploadedPart:
    part_number: int
    size: int
    etag: str


class COSStorage:
    def __init__(self):
        cfg = settings()
        if not all((cfg.cos_region, cfg.cos_bucket, cfg.cos_secret_id, cfg.cos_secret_key)):
            raise HTTPException(503, "尚未配置私有 COS，请管理员完成配置")
        self.bucket_name = cfg.cos_bucket
        self.region = cfg.cos_region
        options = dict(
            Region=cfg.cos_region, SecretId=cfg.cos_secret_id, SecretKey=cfg.cos_secret_key,
            Scheme="https", Timeout=30, SignHost=True,
        )
        session = Session()
        session.trust_env = False
        self.client = CosS3Client(CosConfig(
            EnableOldDomain=False,
            EnableInternalDomain=True,
            **options,
        ), session=session)
        signing_domain = urlsplit(cfg.cos_custom_domain).netloc or None
        self.signer = CosS3Client(CosConfig(Domain=signing_domain, **options))

    @staticmethod
    def original_headers(file):
        return {
            "ContentType": file.mime_type,
            "StorageClass": "STANDARD",
            "Metadata": {
                "x-cos-meta-sha256": file.sha256,
                "x-cos-meta-client-crc64": file.crc64,
            },
            "ForbidOverwrite": "true",
        }

    def initiate(self, file):
        return self.client.create_multipart_upload(
            Bucket=self.bucket_name, Key=file.oss_object_key, **self.original_headers(file),
        )["UploadId"]

    def parts(self, file, upload_id):
        return self._parts(file.oss_object_key, upload_id)

    def _parts(self, key, upload_id):
        parts = []
        marker = 0
        while True:
            page = self.client.list_parts(
                Bucket=self.bucket_name, Key=key, UploadId=upload_id,
                PartNumberMarker=marker,
            )
            parts.extend(
                UploadedPart(int(part["PartNumber"]), int(part["Size"]), part["ETag"])
                for part in page.get("Part", [])
            )
            if page["IsTruncated"] != "true":
                return parts
            marker = int(page["NextPartNumberMarker"])

    def sign_object(self, file):
        headers = {
            "Content-Type": file.mime_type,
            "x-cos-meta-sha256": file.sha256,
            "x-cos-forbid-overwrite": "true",
        }
        url = self.signer.get_presigned_url(
            Bucket=self.bucket_name, Key=file.oss_object_key, Method="PUT",
            Expired=900, Headers=headers,
        )
        return url, headers

    def sign_part(self, file, upload_id, number):
        return self.signer.get_presigned_url(
            Bucket=self.bucket_name, Key=file.oss_object_key, Method="PUT", Expired=900,
            Params={"uploadId": upload_id, "partNumber": str(number)},
        )

    def complete(self, file, upload_id, parts):
        self.client.complete_multipart_upload(
            Bucket=self.bucket_name, Key=file.oss_object_key, UploadId=upload_id,
            MultipartUpload={"Part": [{"PartNumber": p.part_number, "ETag": p.etag} for p in parts]},
            ForbidOverwrite="true",
        )

    def head(self, file):
        try:
            headers = self.object_headers(file.oss_object_key)
        except CosServiceError as error:
            if error.get_status_code() == 404:
                return None
            raise
        return self.integrity(headers)

    @staticmethod
    def integrity(headers):
        return {
            "size": int(headers["Content-Length"]),
            "crc64": str(headers.get("x-cos-hash-crc64ecma", "")),
            "sha256": headers.get("x-cos-meta-sha256"),
        }

    def abort(self, file, upload_id):
        try:
            self.client.abort_multipart_upload(
                Bucket=self.bucket_name, Key=file.oss_object_key, UploadId=upload_id,
            )
        except CosServiceError as error:
            if error.get_error_code() != "NoSuchUpload":
                raise

    def open_object(self, key, *, byte_range=None):
        options = {"Range": byte_range} if byte_range else {}
        result = CaseInsensitiveDict(
            self.client.get_object(Bucket=self.bucket_name, Key=key, **options)
        )
        length = int(result["Content-Length"]) if "Content-Length" in result else None
        return length, result["Body"].get_raw_stream()

    def read_object(self, key):
        _, stream = self.open_object(key)
        with closing(stream):
            return stream.read()

    def read_thumbnail(self, key):
        _, stream = self.open_object(key)
        with closing(stream):
            limit = 1024 * 1024
            data = stream.read(limit + 1)
            if len(data) > limit:
                raise OSError("Thumbnail exceeds size limit")
            return data

    def download_object(self, key, destination):
        result = self.client.get_object(Bucket=self.bucket_name, Key=key)
        body = result["Body"]
        with closing(body.get_raw_stream()):
            body.get_stream_to_file(str(destination), disable_tmp_file=True)

    def write_preview(self, key, source, mime_type):
        self.client.upload_file(
            Bucket=self.bucket_name, Key=key, LocalFilePath=str(source), PartSize=16,
            MAXThread=1, EnableMD5=True, ContentType=mime_type, StorageClass="STANDARD",
            CacheControl="private, max-age=300",
        )

    def object_size(self, key):
        return int(self.object_headers(key)["Content-Length"])

    def object_headers(self, key):
        return CaseInsensitiveDict(self.client.head_object(Bucket=self.bucket_name, Key=key))

    def list_objects(self):
        marker = ""
        while True:
            page = self.client.list_objects(Bucket=self.bucket_name, Marker=marker)
            yield from page.get("Contents", [])
            if page["IsTruncated"] != "true":
                return
            marker = page["NextMarker"]

    def has_version_history(self):
        return bool(self.client.get_bucket_versioning(Bucket=self.bucket_name).get("Status"))

    def standard_multipart_bytes(self):
        total = 0
        markers = {}
        while True:
            page = self.client.list_multipart_uploads(Bucket=self.bucket_name, **markers)
            for upload in page.get("Upload", []):
                if upload.get("StorageClass", "STANDARD") != "STANDARD":
                    continue
                try:
                    parts = self._parts(upload["Key"], upload["UploadId"])
                except CosServiceError as error:
                    if error.get_error_code() == "NoSuchUpload":
                        continue
                    raise
                total += sum(part.size for part in parts)
            if page["IsTruncated"] != "true":
                return total
            markers = {"KeyMarker": page["NextKeyMarker"], "UploadIdMarker": page["NextUploadIdMarker"]}

    def deep_archive(self, key, source):
        copy_source = {"Bucket": self.bucket_name, "Region": self.region, "Key": key}
        conditions = {"CopySourceIfMatch": source["ETag"]}
        headers = {
            argument: source[name]
            for argument, name in (
                ("ContentType", "Content-Type"),
                ("ContentDisposition", "Content-Disposition"),
                ("ContentEncoding", "Content-Encoding"),
                ("ContentLanguage", "Content-Language"),
                ("CacheControl", "Cache-Control"),
                ("Expires", "Expires"),
            )
            if name in source
        }
        headers["Metadata"] = {
            name: value for name, value in source.items() if name.lower().startswith("x-cos-meta-")
        }
        headers["StorageClass"] = DEEP_ARCHIVE
        size = int(source["Content-Length"])
        if size <= SIMPLE_COPY_LIMIT:
            self.client.copy_object(
                Bucket=self.bucket_name, Key=key, CopySource=copy_source,
                CopyStatus="Replaced", **conditions, **headers,
            )
        else:
            self._deep_archive_multipart(key, copy_source, size, conditions, headers)
        return self.object_headers(key)

    def _deep_archive_multipart(self, key, copy_source, size, conditions, headers):
        upload_id = self.client.create_multipart_upload(
            Bucket=self.bucket_name, Key=key, **headers,
        )["UploadId"]
        try:
            parts = []
            for number, start in enumerate(range(0, size, UPLOAD_PART_SIZE), 1):
                end = min(start + UPLOAD_PART_SIZE, size) - 1
                copied = self.client.upload_part_copy(
                    Bucket=self.bucket_name, Key=key, UploadId=upload_id, PartNumber=number,
                    CopySource=copy_source, CopySourceRange=f"bytes={start}-{end}", **conditions,
                )
                parts.append({"PartNumber": number, "ETag": copied["ETag"]})
            self.client.complete_multipart_upload(
                Bucket=self.bucket_name, Key=key, UploadId=upload_id, MultipartUpload={"Part": parts},
            )
        except Exception:
            try:
                self.client.abort_multipart_upload(Bucket=self.bucket_name, Key=key, UploadId=upload_id)
            except CosServiceError as error:
                if error.get_error_code() != "NoSuchUpload":
                    raise
            raise

    def restore_file(self, file, source):
        self.client.upload_file(
            Bucket=self.bucket_name, Key=file.oss_object_key, LocalFilePath=str(source),
            PartSize=16, MAXThread=1, EnableMD5=True, **self.original_headers(file),
        )

    def original_status(self, file):
        try:
            headers = self.object_headers(file.oss_object_key)
        except CosServiceError as error:
            if error.get_status_code() == 404:
                return "unavailable"
            raise
        if headers.get("x-cos-storage-class") not in {"ARCHIVE", "MAZ_ARCHIVE", "DEEP_ARCHIVE"}:
            return "ready"
        restore = headers.get("x-cos-restore", "")
        if 'ongoing-request="false"' in restore:
            return "ready"
        return "restoring" if 'ongoing-request="true"' in restore else "archived"

    def restore_original(self, file):
        status = self.original_status(file)
        if status == "unavailable":
            raise HTTPException(404, "原件暂未在云存储中就绪")
        if status != "archived":
            return status
        try:
            self.client.restore_object(
                Bucket=self.bucket_name, Key=file.oss_object_key,
                RestoreRequest={"Days": 1, "CASJobParameters": {"Tier": "Bulk"}},
            )
        except CosServiceError as error:
            if error.get_error_code() != "RestoreAlreadyInProgress":
                raise
        return "restoring"
