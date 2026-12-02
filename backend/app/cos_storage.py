from contextlib import closing
from dataclasses import dataclass
from urllib.parse import quote, urlsplit

from fastapi import HTTPException
from qcloud_cos import CosConfig, CosS3Client
from qcloud_cos.cos_exception import CosServiceError

from .config import settings


COS_PREFIX = "cos/"
COS_MIN_PART_SIZE = 1024 * 1024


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
        options = dict(
            Region=cfg.cos_region, SecretId=cfg.cos_secret_id, SecretKey=cfg.cos_secret_key,
            Scheme="https", Timeout=30, SignHost=True,
        )
        self.client = CosS3Client(CosConfig(
            EnableOldDomain=not cfg.cos_use_internal_endpoint,
            EnableInternalDomain=cfg.cos_use_internal_endpoint,
            **options,
        ))
        signing_domain = urlsplit(cfg.cos_custom_domain).netloc or None
        self.signer = (
            CosS3Client(CosConfig(Domain=signing_domain, **options))
            if signing_domain or cfg.cos_use_internal_endpoint else self.client
        )

    @staticmethod
    def original_headers(file):
        return {
            "ContentType": file.mime_type,
            "StorageClass": "STANDARD",
            "x-cos-meta-sha256": file.sha256,
            "x-cos-meta-client-crc64": file.crc64,
            "ForbidOverwrite": "true",
        }

    def initiate(self, file):
        return self.client.create_multipart_upload(
            Bucket=self.bucket_name, Key=file.oss_object_key, **self.original_headers(file),
        )["UploadId"]

    def parts(self, file, upload_id):
        parts = []
        marker = 0
        while True:
            page = self.client.list_parts(
                Bucket=self.bucket_name, Key=file.oss_object_key, UploadId=upload_id,
                PartNumberMarker=marker,
            )
            parts.extend(
                UploadedPart(int(part["PartNumber"]), int(part["Size"]), part["ETag"])
                for part in page.get("Part", [])
            )
            if page["IsTruncated"] != "true":
                return parts
            marker = int(page["NextPartNumberMarker"])

    def sign_part(self, file, upload_id, number):
        return self.signer.get_presigned_url(
            Bucket=self.bucket_name, Key=file.oss_object_key, Method="PUT", Expired=900,
            Params={"uploadId": upload_id, "partNumber": str(number)},
        )

    def upload_part(self, file, upload_id, number, source):
        self.client.upload_part(
            Bucket=self.bucket_name, Key=file.oss_object_key, UploadId=upload_id,
            PartNumber=number, Body=source, EnableMD5=True,
        )

    def complete(self, file, upload_id, parts):
        self.client.complete_multipart_upload(
            Bucket=self.bucket_name, Key=file.oss_object_key, UploadId=upload_id,
            MultipartUpload={"Part": [{"PartNumber": p.part_number, "ETag": p.etag} for p in parts]},
            ForbidOverwrite="true",
        )

    def head(self, file):
        try:
            headers = self.client.head_object(Bucket=self.bucket_name, Key=file.oss_object_key)
        except CosServiceError as error:
            if error.get_status_code() == 404:
                return None
            raise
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

    def sign_get(self, key, expires, *, params=None):
        return self.signer.get_presigned_download_url(
            Bucket=self.bucket_name, Key=key, Expired=expires, Params=params or {},
        )

    def download_url(self, file, attachment=False):
        params = {}
        if attachment:
            params["response-content-disposition"] = (
                "attachment; filename*=UTF-8''" + quote(file.original_filename)
            )
        return self.sign_get(file.oss_object_key, 300, params=params)

    def open_object(self, key, process=""):
        result = self.client.get_object(Bucket=self.bucket_name, Key=key)
        length = int(result["Content-Length"]) if "Content-Length" in result else None
        return length, result["Body"].get_raw_stream()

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
        return int(self.client.head_object(Bucket=self.bucket_name, Key=key)["Content-Length"])

    def restore_file(self, file, source):
        self.client.upload_file(
            Bucket=self.bucket_name, Key=file.oss_object_key, LocalFilePath=str(source),
            PartSize=16, MAXThread=1, EnableMD5=True, **self.original_headers(file),
        )

    def original_status(self, file):
        headers = self.client.head_object(Bucket=self.bucket_name, Key=file.oss_object_key)
        if headers.get("x-cos-storage-class") not in {"ARCHIVE", "MAZ_ARCHIVE", "DEEP_ARCHIVE"}:
            return "ready"
        restore = headers.get("x-cos-restore", "")
        if 'ongoing-request="false"' in restore:
            return "ready"
        return "restoring" if 'ongoing-request="true"' in restore else "archived"

    def restore_original(self, file):
        status = self.original_status(file)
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
