"""Per-account upload inbox, memories, family notes and verified archive runs."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME

revision = "0039_family_updates"
down_revision = "0038_media_favorites"
branch_labels = None
depends_on = None

OPTIONS = dict(mysql_engine="InnoDB", mysql_charset="utf8mb4", mysql_collate="utf8mb4_unicode_ci")


def relation(name, target, primary=False):
    return sa.Column(name, sa.BigInteger(), sa.ForeignKey(target, ondelete="CASCADE"), nullable=False, primary_key=primary)


def upgrade():
    op.create_table(
        "upload_notice",
        sa.Column("id", sa.BigInteger(), primary_key=True),
        relation("user_id", "sys_user.id"),
        relation("media_id", "media.id"),
        sa.Column("created_at", DATETIME(fsp=3), nullable=False),
        sa.Column("read_at", DATETIME(fsp=3)),
        sa.UniqueConstraint("user_id", "media_id", name="uq_notice_media"),
        **OPTIONS,
    )
    op.create_index("ix_notice_inbox", "upload_notice", ["user_id", "read_at", "id"])
    op.create_index("ix_notice_history", "upload_notice", ["user_id", "id"])
    op.create_table(
        "memory_preferences", relation("user_id", "sys_user.id", True),
        sa.Column("settings", sa.JSON(), nullable=False), **OPTIONS,
    )
    op.create_table(
        "family_note",
        sa.Column("id", sa.BigInteger(), primary_key=True),
        relation("media_id", "media.id"),
        relation("user_id", "sys_user.id"),
        sa.Column("text", sa.String(500), nullable=False),
        sa.Column("created_at", DATETIME(fsp=3), nullable=False), **OPTIONS,
    )
    op.create_index("ix_family_note_media", "family_note", ["media_id", "id"])
    op.create_table(
        "archive_check",
        sa.Column("kind", sa.String(32), primary_key=True),
        sa.Column("checked_at", DATETIME(fsp=3), nullable=False),
        sa.Column("file_count", sa.Integer(), nullable=False), **OPTIONS,
    )


def downgrade():
    for name in ("archive_check", "family_note", "memory_preferences", "upload_notice"):
        op.drop_table(name)
