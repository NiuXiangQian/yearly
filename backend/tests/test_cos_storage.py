from types import SimpleNamespace
from unittest.mock import Mock
from urllib.parse import parse_qs, urlsplit

import pytest
from fastapi import HTTPException
from qcloud_cos.cos_exception import CosServiceError

from app.config import settings
from app.cos_storage import COSStorage
from app.storage import verify_object
from conftest import file_payload


@pytest.fixture
def cos_configuration(monkeypatch):
    cfg = settings()
    monkeypatch.setattr(cfg, "cos_region", "ap-beijing")
    monkeypatch.setattr(cfg, "cos_bucket", "yearly-test-1250000000")
    monkeypatch.setattr(cfg, "cos_secret_id", "synthetic-secret-id")
    monkeypatch.setattr(cfg, "cos_secret_key", "synthetic-secret-key")
    return cfg


@pytest.mark.parametrize("custom_domain", ["", "https://cos.example.test"])
def test_cos_server_endpoint_and_public_signing(monkeypatch, cos_configuration, custom_domain):
    monkeypatch.setattr(cos_configuration, "cos_custom_domain", custom_domain)
    storage = COSStorage()
    file = SimpleNamespace(oss_object_key="originals/test.jpg")
    send = Mock(return_value=SimpleNamespace(headers={"Content-Length": "8"}))
    monkeypatch.setattr(storage.client, "send_request", send)
    assert storage.object_size(file.oss_object_key) == 8
    bucket = cos_configuration.cos_bucket
    public_host = f"{bucket}.cos.ap-beijing.myqcloud.com"
    internal_host = f"{bucket}.cos-internal.ap-beijing.tencentcos.cn"
    assert urlsplit(send.call_args.kwargs["url"]).netloc == internal_host
    signed = storage.sign_part(file, "session-1", 1)
    assert urlsplit(signed).netloc == (urlsplit(custom_domain).netloc or public_host)

def test_cos_sdk_presigns_parts_and_verifies_cloud_crc(monkeypatch, cos_configuration):
    monkeypatch.setattr(cos_configuration, "cos_custom_domain", "https://cos.example.test")
    storage = COSStorage()
    file = SimpleNamespace(oss_object_key="originals/test.jpg", **file_payload())
    signed = urlsplit(storage.sign_part(file, "session-1", 7))
    query = parse_qs(signed.query)
    assert (signed.scheme, signed.netloc, signed.path) == (
        "https", "cos.example.test", "/originals/test.jpg",
    )
    assert query["partNumber"] == ["7"] and query["uploadId"] == ["session-1"]
    assert query["q-url-param-list"] == ["partnumber;uploadid"]
    assert query["q-header-list"] == ["host"]
    assert query.get("q-signature")
    assert "synthetic-secret-key" not in signed.query

    send = Mock(return_value=SimpleNamespace(
        content=b"<InitiateMultipartUploadResult><UploadId>session-1</UploadId></InitiateMultipartUploadResult>",
    ))
    monkeypatch.setattr(storage.client, "send_request", send)
    assert storage.initiate(file) == "session-1"
    headers = send.call_args.kwargs["headers"]
    assert headers["x-cos-meta-sha256"] == file.sha256
    assert headers["x-cos-meta-client-crc64"] == file.crc64
    assert headers["x-cos-forbid-overwrite"] == "true"

    storage.client = Mock()
    storage.client.list_parts.side_effect = [
        {"Part": [{"PartNumber": "1", "Size": "20", "ETag": '"first"'}],
         "IsTruncated": "true", "NextPartNumberMarker": "1"},
        {"Part": [{"PartNumber": "2", "Size": "5", "ETag": '"last"'}], "IsTruncated": "false"},
    ]
    parts = storage.parts(file, "session-1")
    assert [(part.part_number, part.size) for part in parts] == [(1, 20), (2, 5)]
    assert storage.client.list_parts.call_args.kwargs["PartNumberMarker"] == 1
    storage.complete(file, "session-1", parts)
    assert storage.client.complete_multipart_upload.call_args.kwargs["MultipartUpload"]["Part"] == [
        {"PartNumber": 1, "ETag": '"first"'}, {"PartNumber": 2, "ETag": '"last"'},
    ]
    storage.client.head_object.side_effect = CosServiceError("HEAD", b"", 404)
    assert storage.head(file) is None
    storage.client.head_object.side_effect = None
    headers = {"Content-Length": str(file.file_size), "x-cos-meta-sha256": file.sha256}
    storage.client.head_object.return_value = headers
    with pytest.raises(HTTPException, match="完整性校验失败"):
        verify_object(file, storage.head(file))
    headers["x-cos-hash-crc64ecma"] = file.crc64
    verify_object(file, storage.head(file))
