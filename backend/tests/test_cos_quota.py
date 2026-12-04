from contextlib import nullcontext
from datetime import date, datetime
from types import SimpleNamespace
from unittest.mock import Mock

from app import cos_quota
from app.cos_storage import COSStorage
from app.models import DisplayPreview, Media, MediaFile


def original(identifier, size, mime_type="image/jpeg"):
    return SimpleNamespace(
        id=identifier,
        oss_object_key=f"originals/{identifier}",
        file_size=size,
        mime_type=mime_type,
        crc64="123",
        sha256="abc",
    )


def test_select_only_enough_complete_objects():
    candidates = [original(1, 110), original(2, 33), original(3, 32), original(4, 32)]
    assert [file.id for file in cos_quota.select_overage(candidates, 100)] == [1]
    assert [file.id for file in cos_quota.select_overage(candidates, 65)] == [2, 3]


def test_archive_eligibility_needs_the_actual_browsing_objects():
    photo, video, missing = original(1, 50), original(2, 100, "video/mp4"), original(3, 25)
    display = SimpleNamespace(
        thumbnail_key="previews/thumbnail", thumbnail_size=12,
        image_key="previews/image", image_size=30,
    )
    incomplete_display = SimpleNamespace(
        thumbnail_key=display.thumbnail_key, thumbnail_size=display.thumbnail_size,
        image_key="previews/missing", image_size=30,
    )
    playback = SimpleNamespace(status="ready", object_key="previews/playback", file_size=20)
    db = Mock()
    db.execute.return_value = [(photo, display, None), (video, display, playback), (missing, incomplete_display, None)]
    sizes = {
        photo.oss_object_key: 50, video.oss_object_key: 100, missing.oss_object_key: 25,
        display.thumbnail_key: 12, display.image_key: 30, playback.object_key: 21,
    }
    assert list(cos_quota.archive_candidates(db, sizes)) == [photo]
    sizes[playback.object_key] = playback.file_size
    assert list(cos_quota.archive_candidates(db, sizes)) == [photo, video]


def test_quota_includes_fragments_and_restored_copies(monkeypatch):
    source = original(7, 25)
    storage = Mock()
    storage.has_version_history.return_value = False
    storage.list_objects.return_value = [
        {"Key": source.oss_object_key, "StorageClass": "STANDARD", "Size": "25"},
        {"Key": "previews/thumb", "StorageClass": "STANDARD", "Size": "60"},
        {"Key": "originals/restored", "StorageClass": "DEEP_ARCHIVE", "RestoreStatus": "DONE", "Size": "10"},
        {"Key": "originals/cold", "StorageClass": "DEEP_ARCHIVE", "Size": "300"},
    ]
    storage.standard_multipart_bytes.return_value = 5
    headers = {
        "Content-Length": "25", "x-cos-hash-crc64ecma": "123",
        "x-cos-meta-sha256": "abc", "x-cos-storage-class": "STANDARD",
    }
    storage.object_headers.return_value = headers
    storage.integrity.side_effect = COSStorage.integrity
    storage.deep_archive.return_value = {**headers, "x-cos-storage-class": "DEEP_ARCHIVE"}
    monkeypatch.setattr(cos_quota, "STANDARD_LIMIT", 100)
    monkeypatch.setattr(cos_quota, "SessionLocal", nullcontext)
    monkeypatch.setattr(cos_quota, "archive_candidates", lambda *_: [source])

    assert cos_quota.balance_standard_storage(storage, apply=False) == cos_quota.QuotaResult(100, 25, 1)
    storage.deep_archive.assert_not_called()
    assert cos_quota.balance_standard_storage(storage) == cos_quota.QuotaResult(100, 25, 1)
    storage.deep_archive.assert_called_once_with(source.oss_object_key, headers)
    storage.list_objects.return_value[0]["StorageClass"] = "DEEP_ARCHIVE"
    assert cos_quota.balance_standard_storage(storage) == cos_quota.QuotaResult(75, 0, 0)
    assert storage.deep_archive.call_count == 1


def test_watch_rechecks_for_new_upload_and_respects_expiration(monkeypatch):
    target = date(2026, 12, 4)
    clock = Mock()
    clock.now.return_value = datetime(2026, 12, 4)
    monkeypatch.setattr(cos_quota, "datetime", clock)
    db = Mock()
    db.scalar.side_effect = ["first upload", None, None, "second upload", None, None, "second upload", None, None]
    monkeypatch.setattr(cos_quota, "SessionLocal", lambda: nullcontext(db))
    storage = Mock()
    balance = Mock(return_value=cos_quota.QuotaResult(12, 0, 0))
    monkeypatch.setattr(cos_quota, "balance_standard_storage", balance)
    stopping = Mock()
    stopping.is_set.side_effect = [False, False, False, True]

    cos_quota.watch_standard_quota(lambda: storage, stopping, date(2027, 6, 4))
    assert balance.call_count == 2

    stopping.is_set.side_effect = [False]
    cos_quota.watch_standard_quota(lambda: storage, stopping, target)
    assert balance.call_count == 2


def test_cos_quota_includes_migrated_original_when_current_cos_has_original_and_previews(context):
    with context.db() as db:
        media = Media(owner_id=1, media_type="photo", status="active", purpose="memory", title="Migration fixture")
        db.add(media)
        db.flush()
        file = MediaFile(
            media_id=media.id, file_role="original", upload_status="complete",
            oss_bucket="previous-bucket", oss_object_key="originals/migration.jpg",
            original_filename="migration.jpg", mime_type="image/jpeg", file_size=50,
            sha256="c" * 64, crc64="123",
        )
        db.add(file)
        db.add(DisplayPreview(
            sha256=file.sha256, status="ready", thumbnail_key="previews/thumbnail", thumbnail_size=12,
            image_key="previews/image", image_size=30,
        ))
        db.commit()

        current_cos = {file.oss_object_key: 50, "previews/thumbnail": 12, "previews/image": 30}
        assert list(cos_quota.archive_candidates(db, current_cos)) == [file]
        current_cos.pop(file.oss_object_key)
        assert list(cos_quota.archive_candidates(db, current_cos)) == []
