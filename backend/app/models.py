from datetime import date, datetime, time
from decimal import Decimal
from sqlalchemy import (
    Column,
    Table,
    String,
    Text,
    ForeignKey,
    UniqueConstraint,
    Index,
    JSON,
    Integer,
    Boolean,
    LargeBinary,
    Numeric,
    Date,
    Time,
    and_,
    select,
)
from sqlalchemy.orm import Mapped, column_property, mapped_column, query_expression, relationship
from .db import Base, ID, DT, now


class ModifiedBy:
    updated_by: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))


class Timestamp:
    created_at: Mapped[datetime] = mapped_column(DT, default=now)
    updated_at: Mapped[datetime] = mapped_column(DT, default=now, onupdate=now)


class User(Base, Timestamp, ModifiedBy):
    __tablename__ = "sys_user"
    __table_args__ = (UniqueConstraint("family_profile_id", name="uq_user_family_profile"),)
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    username: Mapped[str] = mapped_column(String(80), unique=True)
    nickname: Mapped[str] = mapped_column(String(80), default="", server_default="")
    password_hash: Mapped[str] = mapped_column(String(255))
    role: Mapped[str] = mapped_column(String(16), default="member")
    active: Mapped[bool] = mapped_column(Boolean, default=True)
    family_profile_id: Mapped[int | None] = mapped_column(
        ForeignKey("child.id", use_alter=True, name="fk_user_family_profile", ondelete="SET NULL")
    )

    @property
    def display_name(self):
        return self.nickname or self.username


class UserSession(Base):
    __tablename__ = "user_session"
    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id"), index=True)
    csrf_token: Mapped[str] = mapped_column(String(64))
    expires_at: Mapped[datetime] = mapped_column(DT, index=True)
    created_at: Mapped[datetime] = mapped_column(DT, default=now)


class LoginGuard(Base):
    __tablename__ = "login_guard"
    key: Mapped[str] = mapped_column(String(64), primary_key=True)
    failures: Mapped[int] = mapped_column(Integer, default=0)
    reset_at: Mapped[datetime] = mapped_column(DT, index=True)


class Child(Base, Timestamp, ModifiedBy):
    owner_id: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    __tablename__ = "child"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    name: Mapped[str] = mapped_column(String(80))
    nickname: Mapped[str] = mapped_column(String(80), default="")
    avatar_media_id: Mapped[int | None] = mapped_column(
        ForeignKey("media.id", use_alter=True, name="fk_child_avatar")
    )
    profile_type: Mapped[str] = mapped_column(
        String(16), default="child", server_default="child"
    )
    growth_enabled: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )
    relationship: Mapped[str] = mapped_column(String(80), default="", server_default="")
    species: Mapped[str] = mapped_column(String(80), default="", server_default="")
    breed: Mapped[str] = mapped_column(String(80), default="", server_default="")
    birthday: Mapped[date | None] = mapped_column(Date)
    birth_time: Mapped[time | None] = mapped_column(Time)
    gender: Mapped[str | None] = mapped_column(String(24))
    description: Mapped[str] = mapped_column(Text, default="")
    theme_color: Mapped[str] = mapped_column(String(7), default="#bf775d")
    sort_order: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String(16), default="active", index=True)


class MediaChild(Base):
    __tablename__ = "media_child"
    __table_args__ = (
        UniqueConstraint("media_id", "child_id", name="uq_media_child"),
        Index("ix_child_media", "child_id", "media_id"),
    )
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id"), index=True)
    child_id: Mapped[int] = mapped_column(ForeignKey("child.id"))
    created_at: Mapped[datetime] = mapped_column(DT, default=now)


class TimelineFolder(Base, Timestamp, ModifiedBy):
    owner_id: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    share_allowed: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )
    __tablename__ = "timeline_folder"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    name: Mapped[str] = mapped_column(String(255))
    timeline_date: Mapped[date] = mapped_column(Date, index=True)
    sort_order: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String(16), default="active")


class MediaBatchSetting(Base, Timestamp, ModifiedBy):
    __tablename__ = "media_batch_setting"
    __table_args__ = {"mysql_row_format": "DYNAMIC"}
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    name: Mapped[str] = mapped_column(String(255), unique=True)
    hidden: Mapped[bool] = mapped_column(Boolean, default=False, server_default="0")
    share_allowed: Mapped[bool] = mapped_column(Boolean, default=True, server_default="1")
    note: Mapped[str] = mapped_column(String(500), default="", server_default="")


class Media(Base, Timestamp, ModifiedBy):
    admin_only: Mapped[bool | None] = query_expression()
    share_allowed: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )
    link_share_allowed: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )
    __tablename__ = "media"
    __table_args__ = (
        Index("ix_media_status_taken", "status", "taken_at_local", "id"),
        Index("ix_media_batch", "purpose", "status", "batch_name", mysql_length={"batch_name": 150}),
    )
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    owner_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id"))
    folder_id: Mapped[int | None] = mapped_column(
        ForeignKey("timeline_folder.id"), index=True
    )
    purpose: Mapped[str] = mapped_column(
        String(16), default="memory", server_default="memory"
    )
    media_type: Mapped[str] = mapped_column(String(16))
    title: Mapped[str] = mapped_column(String(255), default="")
    batch_name: Mapped[str] = mapped_column(String(255), default="", server_default="")
    batch_hidden = column_property(and_(
        purpose == "memory",
        select(MediaBatchSetting.id).where(
            MediaBatchSetting.name == batch_name, MediaBatchSetting.hidden.is_(True),
        ).correlate_except(MediaBatchSetting).exists(),
    ))
    batch_share_allowed = column_property(~select(MediaBatchSetting.id).where(
        purpose == "memory", MediaBatchSetting.name == batch_name,
        MediaBatchSetting.share_allowed.is_(False),
    ).correlate_except(MediaBatchSetting).exists())
    timeline_date: Mapped[date | None] = mapped_column(Date)
    sort_order: Mapped[int] = mapped_column(Integer, default=0, server_default="0")
    remark: Mapped[str] = mapped_column(Text, default="")
    tags: Mapped[list] = mapped_column(JSON, default=list)
    original_taken_at_local: Mapped[datetime | None] = mapped_column(DT)
    original_offset_minutes: Mapped[int | None] = mapped_column(Integer)
    original_time_source: Mapped[str] = mapped_column(String(64), default="unknown")
    corrected_taken_at_local: Mapped[datetime | None] = mapped_column(DT)
    corrected_offset_minutes: Mapped[int | None] = mapped_column(Integer)
    taken_at_local: Mapped[datetime | None] = mapped_column(DT, index=True)
    taken_at_utc: Mapped[datetime | None] = mapped_column(DT)
    taken_offset_minutes: Mapped[int | None] = mapped_column(Integer)
    time_source: Mapped[str] = mapped_column(String(64), default="unknown")
    time_confidence: Mapped[str] = mapped_column(String(16), default="unknown")
    time_unknown: Mapped[bool] = mapped_column(
        Boolean, default=False, server_default="0"
    )
    latitude: Mapped[Decimal | None] = mapped_column(Numeric(10, 7))
    longitude: Mapped[Decimal | None] = mapped_column(Numeric(10, 7))
    altitude: Mapped[Decimal | None] = mapped_column(Numeric(12, 3))
    location_name: Mapped[str] = mapped_column(String(255), default="")
    width: Mapped[int | None] = mapped_column(Integer)
    height: Mapped[int | None] = mapped_column(Integer)
    duration_ms: Mapped[int | None] = mapped_column(ID)
    device_make: Mapped[str | None] = mapped_column(String(120))
    device_model: Mapped[str | None] = mapped_column(String(120))
    status: Mapped[str] = mapped_column(String(16), default="uploading")
    children: Mapped[list[Child]] = relationship(
        secondary="media_child", lazy="selectin", viewonly=True
    )
    files: Mapped[list["MediaFile"]] = relationship(lazy="selectin")
    metadata_record: Mapped["MediaMetadata | None"] = relationship(
        lazy="select", uselist=False
    )


class MediaFile(Base):
    __tablename__ = "media_file"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id"), index=True)
    file_role: Mapped[str] = mapped_column(String(24))
    oss_bucket: Mapped[str] = mapped_column(String(100))
    oss_object_key: Mapped[str] = mapped_column(String(191), unique=True)
    original_filename: Mapped[str] = mapped_column(String(255))
    mime_type: Mapped[str] = mapped_column(String(120))
    file_size: Mapped[int] = mapped_column(ID)
    sha256: Mapped[str] = mapped_column(String(64), index=True)
    crc64: Mapped[str] = mapped_column(String(20))
    upload_status: Mapped[str] = mapped_column(String(16), default="pending")
    created_at: Mapped[datetime] = mapped_column(DT, default=now)
    archive_tagged_at: Mapped[datetime | None] = mapped_column(DT)


class DisplayPreview(Base, Timestamp):
    __tablename__ = "display_preview"
    sha256: Mapped[str] = mapped_column(String(64), primary_key=True)
    status: Mapped[str] = mapped_column(String(16), default="processing")
    thumbnail_key: Mapped[str] = mapped_column(String(191), default="")
    thumbnail_size: Mapped[int] = mapped_column(ID, default=0)
    image_key: Mapped[str] = mapped_column(String(191), default="")
    image_size: Mapped[int] = mapped_column(ID, default=0)
    error: Mapped[str] = mapped_column(String(255), default="")
    retry_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")


class VideoPreview(Base, Timestamp):
    __tablename__ = "video_preview"
    sha256: Mapped[str] = mapped_column(String(64), primary_key=True)
    status: Mapped[str] = mapped_column(String(16), default="processing")
    object_key: Mapped[str] = mapped_column(String(191), default="")
    file_size: Mapped[int] = mapped_column(ID, default=0)
    error: Mapped[str] = mapped_column(String(255), default="")
    retry_count: Mapped[int] = mapped_column(Integer, default=0, server_default="0")


class MediaSearchIndex(Base, Timestamp):
    __tablename__ = "media_search_index"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    status: Mapped[str] = mapped_column(String(16), default="pending", index=True)
    description: Mapped[str] = mapped_column(Text, default="")
    analysis_model: Mapped[str] = mapped_column(String(64), default="gpt-4.1-mini", server_default="gpt-4.1-mini")
    embedding: Mapped[list] = mapped_column(JSON, default=list)
    context_description: Mapped[str | None] = mapped_column(Text)
    context_fingerprint: Mapped[str | None] = mapped_column(String(64))
    context_embedding: Mapped[list | None] = mapped_column(JSON(none_as_null=True))
    frame_seconds: Mapped[list] = mapped_column(JSON, default=list)
    error: Mapped[str] = mapped_column(String(255), default="")


class AISpend(Base):
    __tablename__ = "ai_spend"
    month: Mapped[str] = mapped_column(String(7), primary_key=True)
    amount: Mapped[Decimal] = mapped_column(Numeric(12, 6), default=0)


class MediaFaceIndex(Base, Timestamp):
    __tablename__ = "media_face_index"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    model: Mapped[str] = mapped_column(String(64))
    source_sha256: Mapped[str] = mapped_column(String(64))
    managed_child_ids: Mapped[list] = mapped_column(JSON, default=list)
    match_pending: Mapped[bool] = mapped_column(Boolean, default=False, server_default="0", index=True)
    reference_cursor: Mapped[int | None] = mapped_column(ID)


class MediaFace(Base, Timestamp):
    __tablename__ = "media_face"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media_face_index.media_id", ondelete="CASCADE"), index=True)
    box: Mapped[list] = mapped_column(JSON)
    frame_seconds: Mapped[Decimal | None] = mapped_column(Numeric(10, 3))
    embedding: Mapped[list] = mapped_column(JSON)
    alternate_embeddings: Mapped[list | None] = mapped_column(JSON)
    rejected_child_ids: Mapped[list | None] = mapped_column(JSON)
    thumbnail: Mapped[str] = mapped_column(Text)
    child_id: Mapped[int | None] = mapped_column(ForeignKey("child.id"), index=True)
    ignored: Mapped[bool] = mapped_column(Boolean, default=False)
    confirmed_by: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    auto_match_score: Mapped[Decimal | None] = mapped_column(Numeric(7, 4))
    auto_reference_face_id: Mapped[int | None] = mapped_column(ID)
    auto_link_blocked: Mapped[bool] = mapped_column(Boolean, default=False, server_default="0")


class MediaPetIndex(Base, Timestamp):
    __tablename__ = "media_pet_index"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    source_sha256: Mapped[str] = mapped_column(String(64))
    model: Mapped[str] = mapped_column(String(64))
    detections: Mapped[list] = mapped_column(JSON, default=list)
    managed_child_ids: Mapped[list] = mapped_column(JSON, default=list)


class MediaInterview(Base, Timestamp):
    __tablename__ = "media_interview"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    messages: Mapped[list] = mapped_column(JSON, default=list)
    suggestions: Mapped[dict] = mapped_column(JSON, default=dict)
    source_fingerprint: Mapped[str] = mapped_column(String(64), default="")
    applied_message_count: Mapped[int] = mapped_column(Integer, default=0)
    status: Mapped[str] = mapped_column(String(16), default="draft", index=True)
    updated_by: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))


class OrganizationSettings(Base, Timestamp, ModifiedBy):
    __tablename__ = "ai_organization_settings"
    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    options: Mapped[dict] = mapped_column(JSON, default=dict)


class MediaOrganization(Base, Timestamp):
    __tablename__ = "media_organization"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    source_updated_at: Mapped[datetime] = mapped_column(DT)
    status: Mapped[str] = mapped_column(String(16), default="ready")
    error: Mapped[str] = mapped_column(String(255), default="")


class OrganizationReview(Base, Timestamp):
    __tablename__ = "ai_organization_review"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(16), index=True)
    target_id: Mapped[str] = mapped_column(String(80), index=True)
    automatic: Mapped[bool] = mapped_column(Boolean, default=True)
    status: Mapped[str] = mapped_column(String(16), default="pending", index=True)
    before_value: Mapped[dict] = mapped_column(JSON)
    proposed_value: Mapped[dict] = mapped_column(JSON)
    current_value: Mapped[dict] = mapped_column(JSON)
    evidence: Mapped[dict] = mapped_column(JSON, default=dict)
    events: Mapped[list] = mapped_column(JSON, default=list)


class MediaMetadata(Base):
    __tablename__ = "media_metadata"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id"), primary_key=True)
    raw_metadata: Mapped[dict] = mapped_column(JSON, default=dict)
    parser_name: Mapped[str] = mapped_column(String(120))
    parser_version: Mapped[str] = mapped_column(String(80))
    parse_status: Mapped[str] = mapped_column(String(24))
    parse_error: Mapped[str | None] = mapped_column(Text)
    updated_at: Mapped[datetime] = mapped_column(DT, default=now, onupdate=now)


class Event(Base, Timestamp, ModifiedBy):
    share_allowed: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )
    __tablename__ = "timeline_event"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    title: Mapped[str] = mapped_column(String(255))
    content: Mapped[str] = mapped_column(Text, default="")
    start_at: Mapped[datetime | None] = mapped_column(DT, index=True)
    end_at: Mapped[datetime | None] = mapped_column(DT)
    cover_media_id: Mapped[int | None] = mapped_column(ForeignKey("media.id"))
    created_by: Mapped[int] = mapped_column(ForeignKey("sys_user.id"))
    status: Mapped[str] = mapped_column(String(16), default="active", index=True)
    children: Mapped[list[Child]] = relationship(
        secondary="timeline_event_child", lazy="selectin", viewonly=True
    )
    media_links: Mapped[list["EventMedia"]] = relationship(
        lazy="selectin", order_by="EventMedia.sort_order"
    )


class EventMedia(Base):
    __tablename__ = "timeline_event_media"
    event_id: Mapped[int] = mapped_column(
        ForeignKey("timeline_event.id"), primary_key=True
    )
    media_id: Mapped[int] = mapped_column(
        ForeignKey("media.id"), primary_key=True, index=True
    )
    sort_order: Mapped[int] = mapped_column(Integer, default=0)


class EventChild(Base):
    __tablename__ = "timeline_event_child"
    event_id: Mapped[int] = mapped_column(
        ForeignKey("timeline_event.id"), primary_key=True
    )
    child_id: Mapped[int] = mapped_column(
        ForeignKey("child.id"), primary_key=True, index=True
    )


class UploadTask(Base, Timestamp):
    __tablename__ = "upload_task"
    __table_args__ = (Index("ix_upload_status_updated", "status", "updated_at"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    owner_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id"), index=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id"), index=True)
    file_id: Mapped[int] = mapped_column(ForeignKey("media_file.id"), unique=True)
    oss_upload_id: Mapped[str | None] = mapped_column(String(255))
    part_size: Mapped[int] = mapped_column(Integer)
    status: Mapped[str] = mapped_column(String(24), default="pending")
    expires_at: Mapped[datetime] = mapped_column(DT, index=True)


class Captcha(Base):
    __tablename__ = "captcha"
    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    answer_hash: Mapped[str] = mapped_column(String(64))
    expires_at: Mapped[datetime] = mapped_column(DT, index=True)


class TimelineDay(Base):
    updated_by: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    updated_at: Mapped[datetime] = mapped_column(DT, default=now, onupdate=now)
    __tablename__ = "timeline_day"
    timeline_date: Mapped[date] = mapped_column(Date, primary_key=True)
    share_allowed: Mapped[bool] = mapped_column(
        Boolean, default=True, server_default="1"
    )


timeline_share_profile = Table(
    "timeline_share_profile",
    Base.metadata,
    Column("share_id", ID, ForeignKey("timeline_share.id", ondelete="CASCADE"), primary_key=True),
    Column("profile_id", ID, ForeignKey("child.id"), primary_key=True),
)


class TimelineShare(Base):
    profiles: Mapped[list[Child]] = relationship(
        secondary=timeline_share_profile, lazy="selectin", order_by=Child.id
    )
    owner_scope_id: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    updated_by: Mapped[int | None] = mapped_column(ForeignKey("sys_user.id"))
    updated_at: Mapped[datetime] = mapped_column(DT, default=now, onupdate=now)
    __tablename__ = "timeline_share"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    token_hash: Mapped[str] = mapped_column(String(64), unique=True)
    media_ids: Mapped[list[int] | None] = mapped_column(JSON(none_as_null=True), nullable=True)
    batch_name: Mapped[str | None] = mapped_column(String(255))
    created_by: Mapped[int] = mapped_column(ForeignKey("sys_user.id"), index=True)
    title: Mapped[str] = mapped_column(String(120))
    card_copy: Mapped[dict | None] = mapped_column(JSON(none_as_null=True))
    start_date: Mapped[date] = mapped_column(Date)
    end_date: Mapped[date] = mapped_column(Date)
    expires_at: Mapped[datetime] = mapped_column(DT)
    revoked: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = mapped_column(DT, default=now)

    @property
    def profile_ids(self):
        return [profile.id for profile in self.profiles]


class AuditLog(Base):
    __tablename__ = "audit_log"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    actor_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id"), index=True)
    actor_name: Mapped[str] = mapped_column(String(80))
    resource_type: Mapped[str] = mapped_column(String(80), index=True)
    resource_id: Mapped[str] = mapped_column(String(80), index=True)
    action: Mapped[str] = mapped_column(String(24))
    changes: Mapped[dict] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(DT, default=now, index=True)


class ShareVisit(Base):
    __tablename__ = "share_visit"
    share_id: Mapped[int] = mapped_column(ForeignKey("timeline_share.id"), primary_key=True)
    client_hash: Mapped[str] = mapped_column(String(64), primary_key=True)
    visit_count: Mapped[int] = mapped_column(ID, default=1, server_default="1")


class MediaFavorite(Base):
    __tablename__ = "media_favorite"
    user_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id", ondelete="CASCADE"), primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    pinned_at: Mapped[datetime | None] = mapped_column(DT)


class MediaVisit(Base):
    # Reuse the original table so past public-share views stay in the total.
    __tablename__ = "media_share_visit"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    visit_count: Mapped[int] = mapped_column(ID, default=1, server_default="1")


class MediaCuration(Base, Timestamp):
    __tablename__ = "media_curation"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    disposition: Mapped[str] = mapped_column(String(16), default="pending")
    fingerprint: Mapped[str | None] = mapped_column(String(64), index=True)
    quality: Mapped[dict | None] = mapped_column(JSON(none_as_null=True))


class CurationBatch(Base, Timestamp):
    __tablename__ = "curation_batch"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    actor_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id"))
    before: Mapped[dict] = mapped_column(JSON)
    after: Mapped[dict] = mapped_column(JSON)
    undone: Mapped[bool] = mapped_column(Boolean, default=False)


class MediaDuplicateIndex(Base, Timestamp):
    __tablename__ = "media_duplicate_index"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    version: Mapped[int] = mapped_column(Integer)
    band_0: Mapped[int | None] = mapped_column(Integer, index=True)
    band_1: Mapped[int | None] = mapped_column(Integer, index=True)
    band_2: Mapped[int | None] = mapped_column(Integer, index=True)
    band_3: Mapped[int | None] = mapped_column(Integer, index=True)
    fingerprint: Mapped[bytes | None] = mapped_column(LargeBinary)
    retry_at: Mapped[datetime | None] = mapped_column(DT)


class MediaDuplicatePair(Base, Timestamp):
    __tablename__ = "media_duplicate_pair"
    __table_args__ = (
        UniqueConstraint("left_media_id", "right_media_id", name="uq_media_duplicate_pair"),
        Index("ix_media_duplicate_pair_review", "version", "status", "id"),
    )
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    left_media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"))
    right_media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), index=True)
    version: Mapped[int] = mapped_column(Integer)
    kind: Mapped[str] = mapped_column(String(16))
    status: Mapped[str] = mapped_column(String(16), default="pending")


class UploadBatch(Base):
    """One confirmation of an upload queue. Independent of the editable batch name."""
    __tablename__ = "upload_batch"
    id: Mapped[str] = mapped_column(String(36), primary_key=True)
    owner_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id", ondelete="CASCADE"))
    expected: Mapped[int] = mapped_column(Integer)
    completed: Mapped[int] = mapped_column(Integer, default=0)
    closed_at: Mapped[datetime | None] = mapped_column(DT)


class UploadBatchItem(Base):
    __tablename__ = "upload_batch_item"
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"), primary_key=True)
    batch_id: Mapped[str] = mapped_column(ForeignKey("upload_batch.id", ondelete="CASCADE"), index=True)


class UploadNotice(Base):
    __tablename__ = "upload_notice"
    __table_args__ = (
        UniqueConstraint("user_id", "media_id", name="uq_notice_media"),
        Index("ix_notice_inbox", "user_id", "read_at", "id"),
        Index("ix_notice_history", "user_id", "id"),
    )
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    user_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id", ondelete="CASCADE"))
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"))
    created_at: Mapped[datetime] = mapped_column(DT, default=now)
    read_at: Mapped[datetime | None] = mapped_column(DT)


class WebPushTarget(Base):
    __tablename__ = "web_push_target"
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    session_id: Mapped[str] = mapped_column(ForeignKey("user_session.id", ondelete="CASCADE"), unique=True)
    endpoint_hash: Mapped[str] = mapped_column(String(64), unique=True)
    subscription: Mapped[dict] = mapped_column(JSON)
    due_at: Mapped[datetime | None] = mapped_column(DT, index=True)
    first_notice: Mapped[int | None] = mapped_column(ID)
    revision: Mapped[int] = mapped_column(ID, default=0)
    attempts: Mapped[int] = mapped_column(Integer, default=0)


class MemoryPreferences(Base):
    __tablename__ = "memory_preferences"
    user_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id", ondelete="CASCADE"), primary_key=True)
    settings: Mapped[dict] = mapped_column(JSON, default=dict)


class FamilyNote(Base):
    __tablename__ = "family_note"
    __table_args__ = (Index("ix_family_note_media", "media_id", "id"),)
    id: Mapped[int] = mapped_column(ID, primary_key=True)
    media_id: Mapped[int] = mapped_column(ForeignKey("media.id", ondelete="CASCADE"))
    user_id: Mapped[int] = mapped_column(ForeignKey("sys_user.id", ondelete="CASCADE"))
    text: Mapped[str] = mapped_column(String(500))
    created_at: Mapped[datetime] = mapped_column(DT, default=now)


class ArchiveCheck(Base):
    __tablename__ = "archive_check"
    kind: Mapped[str] = mapped_column(String(32), primary_key=True)
    checked_at: Mapped[datetime] = mapped_column(DT, default=now)
    file_count: Mapped[int] = mapped_column(Integer)


for table in Base.metadata.tables.values():
    table.dialect_options["mysql"]["engine"] = "InnoDB"
    table.dialect_options["mysql"]["charset"] = "utf8mb4"
    table.dialect_options["mysql"]["collate"] = "utf8mb4_unicode_ci"
