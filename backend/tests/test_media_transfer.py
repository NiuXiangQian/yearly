from io import BytesIO
from threading import Event
from unittest.mock import Mock
from urllib.parse import urlsplit

import anyio
from fastapi.testclient import TestClient

from app.main import app
from app.media_transfer import CACHED_PREVIEW_PATH, CHUNK, ORIGINAL_FILE_PATH, transfer_url
from app.models import MediaFile, VideoPreview
from app.preview_cache import PreviewCache
from conftest import file_payload, upload


def test_original_ticket_requires_authorization_and_streams_cos_ranges(context, monkeypatch):
    data = b"original file without compression"
    result = upload(context, content=data, files=[file_payload(data, "原片.jpg")])
    fid = result["tasks"][0]["file_id"]
    route = f"/api/media/{result['media_id']}/files/{fid}/url?download=true"
    visitor = TestClient(app)
    assert visitor.get(route).status_code == 401
    ticket = context.client.get(route).json()["url"]
    assert urlsplit(ticket).path == f"{ORIGINAL_FILE_PATH}/{fid}"
    assert urlsplit(ticket).netloc == "testserver"
    open_object = Mock(wraps=context.storage.open_object)
    monkeypatch.setattr(context.storage, "open_object", open_object)
    assert visitor.head(ticket).headers["content-length"] == str(len(data))
    assert visitor.get(ticket, headers={"Range": "bytes=999-"}).status_code == 416
    assert visitor.get(ticket.replace("download=True", "download=False")).status_code == 403
    assert visitor.get(ticket.replace(f"/{fid}?", f"/{fid + 1}?")).status_code == 403
    assert visitor.get(transfer_url(f"{ORIGINAL_FILE_PATH}/{fid}", -1, download=True)).status_code == 403
    open_object.assert_not_called()
    response = visitor.get(ticket, headers={"Range": "bytes=-11"})
    assert response.status_code == 206 and response.content == b"compression"
    assert response.headers["Content-Range"] == f"bytes {len(data) - 11}-{len(data) - 1}/{len(data)}"
    assert response.headers["Content-Disposition"] == "attachment; filename*=UTF-8''%E5%8E%9F%E7%89%87.jpg"
    assert open_object.call_args.kwargs["byte_range"] == f"bytes={len(data) - 11}-{len(data) - 1}"
    response = visitor.get(ticket)
    assert response.status_code == 200 and response.content == data
    assert context.client.delete(f"/api/media/{result['media_id']}").status_code == 200
    assert visitor.get(ticket).status_code == 404


def test_preview_ticket_ranges_and_cache_hit(context, monkeypatch):
    result = upload(context, files=[file_payload(name="clip.mov")], media_type="video")
    file_id = result["tasks"][0]["file_id"]
    key = "previews/video-v1/test.mp4"
    data = b"a video preview"
    context.storage.objects[key] = data
    with context.db() as db:
        sha = db.get(MediaFile, file_id).sha256
        db.add(VideoPreview(sha256=sha, object_key=key, file_size=len(data), status="ready"))
        db.commit()
    route = f"/api/media/{result['media_id']}/files/{file_id}/url"
    response = context.client.get(route).json()
    assert response["file_size"] == len(data)
    ticket = response["url"]
    assert urlsplit(ticket).path == CACHED_PREVIEW_PATH
    open_object = Mock(wraps=context.storage.open_object)
    monkeypatch.setattr(context.storage, "open_object", open_object)
    cache = PreviewCache(context.tmp_path, 1024**2)
    monkeypatch.setattr("app.main.get_preview_cache", lambda: cache)
    visitor = TestClient(app)
    try:
        assert visitor.get(route).status_code == 401
        assert visitor.get(ticket.replace("video-v1", "changed")).status_code == 403
        assert visitor.get(transfer_url(CACHED_PREVIEW_PATH, -1, key=key, mime="video/mp4")).status_code == 403
        first = visitor.get(ticket, headers={"Range": "bytes=0-1"})
        assert first.status_code == 206 and first.content == b"a "
        assert first.headers["Content-Range"] == f"bytes 0-1/{len(data)}"
        cache.workers.shutdown()
        assert visitor.head(ticket).headers["Content-Length"] == str(len(data))
        hit = visitor.get(ticket, headers={"Range": "bytes=-7"})
        assert hit.content == b"preview" and hit.headers["X-Preview-Cache"] == "hit"
        assert visitor.get(ticket, headers={"Range": "bytes=90-"}).status_code == 416
        open_object.assert_called_once_with(key)
    finally:
        cache.workers.shutdown()


def test_cold_preview_streams_before_cache_is_complete(tmp_path):
    pulling_second_chunk, release = Event(), Event()
    data = b"a" * CHUNK + b"b" * CHUNK

    class SlowSource(BytesIO):
        def read(self, size):
            if self.tell() == CHUNK:
                pulling_second_chunk.set()
                assert release.wait(10)
            return super().read(size)

    storage = Mock(bucket_name="media")
    storage.open_object.return_value = len(data), SlowSource(data)
    cache = PreviewCache(tmp_path, 2 * len(data))

    async def consume():
        response = cache.response(storage, "video", "video/mp4", None, False)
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
