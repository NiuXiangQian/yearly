from datetime import timedelta, timezone
from io import BytesIO
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock
from urllib.parse import parse_qs, urlsplit
from uuid import uuid4

import pytest
from fastapi import HTTPException
from PIL import Image
from qcloud_cos.cos_exception import CosServiceError

from app.backup import backup_objects, restore_manifest, TABLES
from app.config import settings
from app.cos_storage import COSStorage
from app.db import now
from app.main import app
from app.models import DisplayPreview, MediaFile, UploadTask
from app.preview_cache import PreviewCache
from app.previews import generate_display_one
from app.storage import ObjectStorage, get_storage, get_transfer_storage, verify_object
from app.upload_relay import relay_directory, relay_part
from conftest import FakeStorage, file_payload


def configure_test_buckets(monkeypatch, context):
    storage = ObjectStorage()
    for provider, fake in (("oss", context.storage), ("cos", FakeStorage())):
        name = f"yearly-{provider}"
        fake.bucket = Mock(bucket_name=name)
        fake.sign_part = Mock(return_value=f"https://{name}.invalid/part")
        fake.download_url = Mock(return_value=f"https://{name}.invalid/original")
        fake.bucket.get_object_to_file.side_effect = (
            lambda key, path, fake=fake: Path(path).write_bytes(fake.objects[key])
        )
        fake.bucket.put_object_from_file.side_effect = (
            lambda key, path, headers, fake=fake: fake.objects.update({key: Path(path).read_bytes()})
        )
        fake.bucket.head_object.side_effect = (
            lambda key, fake=fake: SimpleNamespace(content_length=len(fake.objects[key]))
        )
        fake.open_object = lambda key, process="", fake=fake: (
            len(fake.objects[key]), BytesIO(fake.objects[key])
        )
        fake.restore_file = lambda file, source, fake=fake: fake.objects.update(
            {file.oss_object_key: source.read_bytes()}
        )
        setattr(storage, provider, fake)
    app.dependency_overrides[get_storage] = lambda: storage
    app.dependency_overrides[get_transfer_storage] = lambda: storage
    monkeypatch.setattr("app.main.get_transfer_storage", lambda: storage)
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path / "transfer")
    return storage


def test_cutover_pins_both_buckets_through_resume_and_backup(context, monkeypatch):
    from sqlalchemy import delete

    storage = configure_test_buckets(monkeypatch, context)
    cutover = now().replace(microsecond=0)
    monkeypatch.setattr(settings(), "cos_start_at", cutover.replace(tzinfo=timezone.utc))
    monkeypatch.setattr("app.uploads.now", lambda: cutover - timedelta(milliseconds=1))
    client = context.client
    oss_bytes = b"older original"
    uploaded_image = BytesIO()
    Image.new("RGB", (800, 600), "green").save(uploaded_image, "JPEG")
    cos_bytes = uploaded_image.getvalue()

    def payload(content):
        return {
            "media_type": "photo", "files": [file_payload(content)],
            "original_taken_at_local": "2022-01-01T09:00:00",
        }

    old_request = {"Idempotency-Key": str(uuid4())}
    response = client.post("/api/uploads", json=payload(oss_bytes), headers=old_request)
    assert response.status_code == 200, response.text
    old = response.json()["tasks"][0]
    assert "yearly-oss" in client.post(
        f"/api/uploads/{old['id']}/sign?via=oss&number=1", json={},
    ).json()["url"]

    monkeypatch.setattr("app.uploads.now", lambda: cutover)
    assert client.post(
        "/api/uploads", json=payload(oss_bytes), headers=old_request,
    ).json()["tasks"] == [dict(old, status="uploading")]
    created = client.post("/api/uploads", json=payload(cos_bytes))
    assert created.status_code == 200, created.text
    new = created.json()["tasks"][0]
    target = client.post(f"/api/uploads/{new['id']}/sign?via=oss&number=1", json={})
    assert target.json()["url"] == "https://yearly-cos.invalid/part"

    # The server relay and original multipart session remain pinned even when the cutover is removed.
    monkeypatch.setattr(settings(), "cos_start_at", None)
    target = client.post(f"/api/uploads/{new['id']}/sign?number=1", json={}).json()["url"]
    assert client.put(target, content=cos_bytes, headers={"X-Yearly-Part-Receipt": "staged"}).status_code == 202
    assert client.get(f"/api/uploads/{new['id']}?include_staged=true").json()["staged_parts"] == [
        {"number": 1, "size": len(cos_bytes)},
    ]
    relay_part(relay_directory(new["id"]) / "1.part", context.db, lambda: storage)
    for task, provider, data in ((old, storage.oss, oss_bytes), (new, storage.cos, cos_bytes)):
        if task is old:
            target = client.post(f"/api/uploads/{old['id']}/sign?number=1", json={}).json()["url"]
            assert client.put(target, content=data).status_code == 204
        assert client.get(f"/api/uploads/{task['id']}").json()["parts"] == [{"number": 1, "size": len(data)}]
        assert client.post(f"/api/uploads/{task['id']}/complete", json={}).status_code == 200
        route = f"/api/media/{task['media_id']}/files/{task['file_id']}/url"
        assert client.get(route + "?download=true").json()["url"] == provider.download_url.return_value

    with context.db() as db:
        old_file, new_file = [db.get(MediaFile, task["file_id"]) for task in (old, new)]
        assert old_file.oss_bucket == "yearly-oss" and old_file.oss_object_key.startswith("originals/")
        assert new_file.oss_bucket == "yearly-cos" and new_file.oss_object_key.startswith("cos/originals/")
        assert set(storage.cos.objects) == {new_file.oss_object_key}
        assert set(storage.oss.objects) == {old_file.oss_object_key}
        db.add(DisplayPreview(sha256=old_file.sha256, status="ready", thumbnail_key="previews/archive.webp"))
        db.commit()
        route = f"/api/media/{new['media_id']}/files/{new['file_id']}/url?purpose=thumbnail"
        assert client.get(route).json() == {"status": "pending", "url": None}
        assert generate_display_one(db, storage)
        preview = db.get(DisplayPreview, new_file.sha256)
        assert preview.status == "ready" and preview.thumbnail_key.startswith("cos/previews/")
        assert client.get(route + "&via=oss").json()["url"].endswith(preview.thumbnail_key)
        with Image.open(BytesIO(storage.cos.objects[preview.thumbnail_key])) as thumb:
            assert thumb.format == "WEBP" and thumb.size == (480, 360)
    cache = PreviewCache(context.tmp_path / "cache", 1024**2)
    monkeypatch.setattr("app.main.get_preview_cache", lambda: cache)
    try:
        ticket = client.get(route).json()["url"]
        assert client.get(ticket, headers={"Range": "bytes=0-3"}).content == b"RIFF"
    finally:
        cache.workers.shutdown()

    directory = context.tmp_path / "backup"
    assert backup_objects(directory, storage) == 2
    assert (directory / "objects" / str(old["file_id"])).read_bytes() == oss_bytes
    assert (directory / "objects" / str(new["file_id"])).read_bytes() == cos_bytes
    with context.db() as db:
        db.execute(delete(UploadTask))
        for model in reversed(TABLES):
            db.execute(delete(model))
        db.commit()
    storage.oss.objects.clear()
    storage.cos.objects.clear()
    restore_manifest(directory / "manifest.json", 1, storage, directory / "objects")
    assert list(storage.oss.objects.values()) == [oss_bytes]
    assert list(storage.cos.objects.values()) == [cos_bytes]


@pytest.fixture
def cos_configuration(monkeypatch):
    cfg = settings()
    monkeypatch.setattr(cfg, "cos_region", "ap-beijing")
    monkeypatch.setattr(cfg, "cos_bucket", "yearly-test-1250000000")
    monkeypatch.setattr(cfg, "cos_secret_id", "synthetic-secret-id")
    monkeypatch.setattr(cfg, "cos_secret_key", "synthetic-secret-key")
    return cfg


@pytest.mark.parametrize("use_internal, custom_domain", [
    (False, ""),
    (True, ""),
    (True, "https://cos.example.test"),
])
def test_cos_server_endpoint_and_public_signing(monkeypatch, cos_configuration, use_internal, custom_domain):
    monkeypatch.setattr(cos_configuration, "cos_use_internal_endpoint", use_internal)
    monkeypatch.setattr(cos_configuration, "cos_custom_domain", custom_domain)
    storage = COSStorage()
    file = SimpleNamespace(oss_object_key="cos/originals/test.jpg")
    send = Mock(return_value=SimpleNamespace(headers={"Content-Length": "8"}))
    monkeypatch.setattr(storage.client, "send_request", send)
    assert storage.object_size(file.oss_object_key) == 8
    bucket = cos_configuration.cos_bucket
    public_host = f"{bucket}.cos.ap-beijing.myqcloud.com"
    internal_host = f"{bucket}.cos-internal.ap-beijing.tencentcos.cn"
    assert urlsplit(send.call_args.kwargs["url"]).netloc == (internal_host if use_internal else public_host)
    for signed in (storage.sign_part(file, "session-1", 1), storage.download_url(file)):
        assert urlsplit(signed).netloc == (urlsplit(custom_domain).netloc or public_host)


def test_cos_sdk_presigns_parts_and_verifies_cloud_crc(monkeypatch, cos_configuration):
    monkeypatch.setattr(cos_configuration, "cos_custom_domain", "https://cos.example.test")
    storage = COSStorage()
    file = SimpleNamespace(oss_object_key="cos/originals/test.jpg", **file_payload())
    signed = urlsplit(storage.sign_part(file, "session-1", 7))
    query = parse_qs(signed.query)
    assert (signed.scheme, signed.netloc, signed.path) == (
        "https", "cos.example.test", "/cos/originals/test.jpg",
    )
    assert query["partNumber"] == ["7"] and query["uploadId"] == ["session-1"]
    assert query["q-url-param-list"] == ["partnumber;uploadid"]
    assert query["q-header-list"] == ["host"]
    assert query.get("q-signature")
    assert "synthetic-secret-key" not in signed.query

    storage.client = Mock()
    storage.client.create_multipart_upload.return_value = {"UploadId": "session-1"}
    assert storage.initiate(file) == "session-1"
    assert storage.client.create_multipart_upload.call_args.kwargs["x-cos-meta-sha256"] == file.sha256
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
