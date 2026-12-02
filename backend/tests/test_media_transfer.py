from io import BytesIO
import os
from threading import Event
from unittest.mock import Mock

import anyio
import httpx
import oss2
from fastapi.testclient import TestClient

from app.config import settings
from app.main import app, CACHED_PREVIEW_PATH
from app.media_transfer import transfer_url, upload_directory
from app.models import MediaFile, UploadTask, VideoPreview
from app.preview_cache import PreviewCache, CHUNK
from app.previews import generate_one
from app.storage import ObjectStorage, OSSStorage, get_transfer_storage
from app.upload_relay import relay_directory, relay_next, relay_part
from conftest import file_payload, upload


def test_server_part_uses_existing_task_and_video_worker(context, monkeypatch):
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path)
    app.dependency_overrides[get_transfer_storage] = lambda: context.storage
    content = b"video" * (450 * 1024)
    client = context.client
    task = client.post(
        "/api/uploads",
        json={
            "media_type": "video",
            "files": [file_payload(content, "video.mp4")],
        },
    ).json()["tasks"][0]
    path = f"/api/uploads/{task['id']}"
    server_url = client.post(path + "/sign?number=1", json={}).json()["url"]
    assert (
        client.post(path + "/sign?number=1&via=oss", json={}).json()["url"]
        == "https://private.invalid/part"
    )
    assert context.storage.initiations == 1
    visitor = TestClient(app)
    assert (
        visitor.put(server_url.replace("/1?", "/2?"), content=content).status_code
        == 403
    )
    assert visitor.put(server_url, content=b"truncated-part").status_code == 422
    assert visitor.put(server_url, content=content).status_code == 204
    assert client.get(path).json()["parts"] == [{"number": 1, "size": len(content)}]
    assert client.post(path + "/complete", json={}).status_code == 200

    with context.db() as db:
        file = db.get(MediaFile, task["file_id"])
        directory = upload_directory(file)
        assert (directory / "1.part").read_bytes() == content
        context.storage.bucket = Mock()

        def encode(source, target):
            assert source.read_bytes() == content
            target.write_bytes(b"mp4")

        monkeypatch.setattr("app.previews.transcode", encode)
        assert generate_one(db, context.storage)
        assert db.get(VideoPreview, file.sha256).status == "ready"
        context.storage.bucket.get_object_to_file.assert_not_called()
        assert not directory.exists()


def test_server_stages_complete_part_before_oss_and_retries_failures(context, monkeypatch):
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path)
    app.dependency_overrides[get_transfer_storage] = lambda: context.storage
    data = b"first-second"
    task = context.client.post("/api/uploads", json={
        "media_type": "video", "files": [file_payload(data, "clip.mp4")],
    }).json()["tasks"][0]
    url = context.client.post(f"/api/uploads/{task['id']}/sign?number=1", json={}).json()["url"]

    async def exercise():
        forwarded = 0

        def forward(file, uid, number, source):
            nonlocal forwarded
            forwarded += 1
            body = oss2.utils.make_crc_adapter(source)
            assert body.len == len(data)
            payload = body.read(5) + body.read()
            assert payload == data
            if forwarded == 1:
                raise oss2.exceptions.RequestError(OSError("synthetic OSS disconnect"))
            context.storage.uploads[uid]["parts"][number] = payload

        monkeypatch.setattr(context.storage, "upload_part", forward)

        async def send(*pieces):
            started = forwarded
            yield b"fi"
            yield b"rst"
            for piece in pieces:
                yield piece
                assert forwarded == started

        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app)) as client:
            for pieces in [(b"-",), (b"-second", b"extra")]:
                response = await client.put(url, content=send(*pieces))
                assert response.status_code == 422
                assert not any(p.is_file() for p in context.tmp_path.rglob("*"))
            assert forwarded == 0
            assert (await client.put(url, content=send(b"-se", b"cond"))).status_code == 502
            assert not any(p.is_file() for p in context.tmp_path.rglob("*"))
            assert (await client.put(url, content=send(b"-se", b"cond"))).status_code == 204
            assert forwarded == 2

    anyio.run(exercise)
    assert next(context.tmp_path.rglob("1.part")).read_bytes() == data
    assert context.client.post(f"/api/uploads/{task['id']}/complete", json={}).status_code == 200


def test_upload_can_resume_through_other_route(context, monkeypatch):
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path)
    monkeypatch.setattr(settings(), "upload_part_size", 1024 * 1024)
    app.dependency_overrides[get_transfer_storage] = lambda: context.storage
    first = b"x" * (1024 * 1024)
    second = b"second part"
    client = context.client
    result = client.post(
        "/api/uploads",
        json={
            "media_type": "photo",
            "files": [file_payload(first + second)],
        },
    ).json()
    task = result["tasks"][0]
    path = f"/api/uploads/{task['id']}"
    assert client.post(path + "/sign?number=1&via=oss", json={}).status_code == 200
    with context.db() as db:
        upload_id = db.get(UploadTask, task["id"]).oss_upload_id
    context.storage.uploads[upload_id]["parts"][1] = first
    assert client.get(path).json()["parts"] == [{"number": 1, "size": len(first)}]
    server_url = client.post(path + "/sign?number=2&via=server", json={}).json()["url"]
    assert TestClient(app).put(server_url, content=second).status_code == 204
    assert client.post(path + "/complete", json={}).status_code == 200
    assert list(context.storage.objects.values()) == [first + second]
    assert context.storage.initiations == 1


def test_staged_receipt_releases_phone_before_oss_and_survives_relay_failure(context, monkeypatch):
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path)
    app.dependency_overrides[get_transfer_storage] = lambda: context.storage
    data = b"background-video-original"
    task = context.client.post("/api/uploads", json={
        "media_type": "video", "files": [file_payload(data, "clip.mp4")],
    }).json()["tasks"][0]
    endpoint = f"/api/uploads/{task['id']}"
    url = context.client.post(endpoint + "/sign?number=1", json={}).json()["url"]
    visitor = TestClient(app)
    headers = {"X-Yearly-Part-Receipt": "staged"}

    assert visitor.put(url, content=data[:-1], headers=headers).status_code == 422
    assert visitor.put(url, content=data, headers=headers).status_code == 202
    assert visitor.put(url, content=data, headers=headers).status_code == 202
    assert visitor.put(url, content=b"x" * len(data), headers=headers).status_code == 422
    assert context.client.get(endpoint).json()["parts"] == []
    receipt = context.client.get(endpoint, params={"include_staged": True}).json()
    assert receipt["staged_parts"] == [{"number": 1, "size": len(data)}]
    waiting = context.client.post(endpoint + "/complete", json={})
    assert waiting.status_code == 503 and waiting.headers["Retry-After"] == "15"
    assert context.storage.completions == 0

    path = relay_directory(task["id"]) / "1.part"
    monkeypatch.setattr("app.upload_relay.relay_part", lambda part: relay_part(part, context.db, lambda: context.storage))
    with monkeypatch.context() as failure:
        failure.setattr(context.storage, "upload_part", Mock(side_effect=oss2.exceptions.RequestError(OSError("synthetic disconnect"))))
        assert relay_next()
        assert not relay_next()
    assert path.read_bytes() == data
    os.utime(path)
    assert relay_next()
    assert not path.exists()
    receipt = context.client.get(endpoint, params={"include_staged": True}).json()
    assert receipt["parts"] == [{"number": 1, "size": len(data)}] and receipt["staged_parts"] == []
    assert context.client.post(endpoint + "/complete", json={}).status_code == 200
    assert list(context.storage.objects.values()) == [data]
    with context.db() as db:
        assert (upload_directory(db.get(MediaFile, task["file_id"])) / "1.part").read_bytes() == data


def test_direct_video_can_complete_while_an_older_server_copy_is_staged(context, monkeypatch):
    monkeypatch.setattr(settings(), "media_transfer_directory", context.tmp_path)
    app.dependency_overrides[get_transfer_storage] = lambda: context.storage
    first = b"a" * (1024 * 1024)
    second = b"last part of the video"
    monkeypatch.setattr(settings(), "upload_part_size", len(first))
    task = context.client.post("/api/uploads", json={
        "media_type": "video", "files": [file_payload(first + second, "clip.mp4")],
    }).json()["tasks"][0]
    endpoint = f"/api/uploads/{task['id']}"
    url = context.client.post(endpoint + "/sign?number=1", json={}).json()["url"]
    assert TestClient(app).put(url, content=first, headers={"X-Yearly-Part-Receipt": "staged"}).status_code == 202

    with context.db() as db:
        upload_id = db.get(UploadTask, task["id"]).oss_upload_id
    direct_parts = context.storage.uploads[upload_id]["parts"]
    direct_parts[1] = first
    assert context.client.post(endpoint + "/complete", json={}).status_code == 409
    direct_parts[2] = second
    assert context.client.post(endpoint + "/complete", json={}).status_code == 200
    assert list(context.storage.objects.values()) == [first + second]
    retained = relay_directory(task["id"]) / "1.part"
    assert retained.read_bytes() == first
    relay_part(retained, context.db, lambda: context.storage)
    assert not retained.exists()


class Source(BytesIO):
    @property
    def content_length(self):
        return len(self.getbuffer())


def oss_storage_with_bucket(bucket):
    storage = OSSStorage.__new__(OSSStorage)
    storage.bucket = bucket
    return storage


def test_preview_ticket_ranges_and_cache_hit(context, monkeypatch):
    result = upload(context, files=[file_payload(name="clip.mov")], media_type="video")
    file_id = result["tasks"][0]["file_id"]
    key = "previews/video-v1/test.mp4"
    data = b"a video preview"
    with context.db() as db:
        sha = db.get(MediaFile, file_id).sha256
        db.add(
            VideoPreview(
                sha256=sha, object_key=key, file_size=len(data), status="ready"
            )
        )
        db.commit()
    route = f"/api/media/{result['media_id']}/files/{file_id}/url"
    response = context.client.get(route).json()
    assert response["file_size"] == len(data)
    ticket = response["url"]
    assert CACHED_PREVIEW_PATH in ticket
    assert (
        context.client.get(route + "?purpose=original&via=server")
        .json()["url"]
        .endswith("signed-original")
    )

    bucket = Mock(bucket_name="media")
    bucket.get_object.side_effect = lambda *_, **__: Source(data)
    storage = ObjectStorage()
    storage.oss = oss_storage_with_bucket(bucket)
    monkeypatch.setattr("app.main.get_transfer_storage", lambda: storage)
    cache = PreviewCache(context.tmp_path, 1024**2)
    monkeypatch.setattr("app.main.get_preview_cache", lambda: cache)
    visitor = TestClient(app)
    try:
        assert visitor.get(route + "?via=server").status_code == 401
        assert visitor.get(ticket.replace("video-v1", "changed")).status_code == 403
        assert (
            visitor.get(
                transfer_url(
                    CACHED_PREVIEW_PATH, -1, key=key, process="", mime="video/mp4"
                )
            ).status_code
            == 403
        )
        first = visitor.get(ticket, headers={"Range": "bytes=0-1"})
        assert first.status_code == 206 and first.content == b"a "
        assert first.headers["Content-Range"] == f"bytes 0-1/{len(data)}"
        cache.workers.shutdown()
        assert visitor.head(ticket).headers["Content-Length"] == str(len(data))
        hit = visitor.get(ticket, headers={"Range": "bytes=-7"})
        assert hit.content == b"preview" and hit.headers["X-Preview-Cache"] == "hit"
        assert visitor.get(ticket, headers={"Range": "bytes=90-"}).status_code == 416
        bucket.get_object.assert_called_once_with(key, params=None)
    finally:
        cache.workers.shutdown()


def test_cold_preview_streams_before_cache_is_complete(tmp_path):
    pulling_second_chunk = Event()
    release = Event()
    data = b"a" * CHUNK + b"b" * CHUNK

    class SlowSource(Source):
        def read(self, size):
            if self.tell() == CHUNK:
                pulling_second_chunk.set()
                assert release.wait(10)
            return super().read(size)

    bucket = Mock(bucket_name="media")
    bucket.get_object.return_value = SlowSource(data)
    cache = PreviewCache(tmp_path, 2 * len(data))

    async def consume():
        response = cache.response(oss_storage_with_bucket(bucket), "video", "", "video/mp4", None, False)
        assert await anext(response.body_iterator) == b"a" * CHUNK
        assert pulling_second_chunk.wait(1)
        assert not list(tmp_path.glob("*.preview"))
        release.set()
        assert await anext(response.body_iterator) == b"b" * CHUNK
        assert [part async for part in response.body_iterator] == []

    try:
        anyio.run(consume)
    finally:
        release.set()
        cache.workers.shutdown()
    assert len(list(tmp_path.glob("*.preview"))) == 1


def test_server_preview_accepts_oss_processed_images_before_derivatives_are_ready(
    context, monkeypatch
):
    result = upload(context, files=[file_payload(name="photo.heic")])
    file_id = result["tasks"][0]["file_id"]
    with context.db() as db:
        key = db.get(MediaFile, file_id).oss_object_key
    route = f"/api/media/{result['media_id']}/files/{file_id}/url?purpose=thumbnail&via=server"
    ticket = context.client.get(route).json()["url"]
    bucket = Mock(bucket_name="media")
    bucket.get_object.side_effect = lambda *_, **__: Source(b"webp thumbnail")
    storage = ObjectStorage()
    storage.oss = oss_storage_with_bucket(bucket)
    monkeypatch.setattr("app.main.get_transfer_storage", lambda: storage)
    cache = PreviewCache(context.tmp_path, 1024**2)
    monkeypatch.setattr("app.main.get_preview_cache", lambda: cache)
    try:
        response = TestClient(app).get(ticket)
        assert response.content == b"webp thumbnail"
        assert response.headers["Content-Type"] == "image/webp"
        bucket.get_object.assert_called_once_with(
            key,
            params={
                "x-oss-process": "image/resize,m_lfit,w_480,h_480,limit_1/format,webp/quality,q_70",
            },
        )
    finally:
        cache.workers.shutdown()
