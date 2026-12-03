"""Index media content and store duplicate review decisions."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME


revision = "0033_media_duplicates"
down_revision = "0032_link_sharing"
branch_labels = None
depends_on = None

MYSQL_OPTIONS = dict(mysql_engine="InnoDB", mysql_charset="utf8mb4", mysql_collate="utf8mb4_unicode_ci")


def upgrade():
    op.create_table(
        "media_duplicate_index",
        sa.Column("media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("version", sa.Integer(), nullable=False),
        *(sa.Column(f"band_{i}", sa.Integer()) for i in range(4)),
        sa.Column("fingerprint", sa.LargeBinary()),
        sa.Column("retry_at", DATETIME(fsp=3)),
        sa.Column("created_at", DATETIME(fsp=3), nullable=False),
        sa.Column("updated_at", DATETIME(fsp=3), nullable=False),
        **MYSQL_OPTIONS,
    )
    for i in range(4):
        op.create_index(f"ix_media_duplicate_index_band_{i}", "media_duplicate_index", [f"band_{i}"])
    op.create_table(
        "media_duplicate_pair",
        sa.Column("id", sa.BigInteger(), primary_key=True),
        sa.Column("left_media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), nullable=False),
        sa.Column("right_media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), nullable=False),
        sa.Column("version", sa.Integer(), nullable=False),
        sa.Column("kind", sa.String(16), nullable=False),
        sa.Column("status", sa.String(16), nullable=False),
        sa.Column("created_at", DATETIME(fsp=3), nullable=False),
        sa.Column("updated_at", DATETIME(fsp=3), nullable=False),
        sa.UniqueConstraint("left_media_id", "right_media_id", name="uq_media_duplicate_pair"),
        **MYSQL_OPTIONS,
    )
    op.create_index("ix_media_duplicate_pair_right_media_id", "media_duplicate_pair", ["right_media_id"])
    op.create_index("ix_media_duplicate_pair_review", "media_duplicate_pair", ["version", "status", "id"])


def downgrade():
    op.drop_table("media_duplicate_pair")
    op.drop_table("media_duplicate_index")
