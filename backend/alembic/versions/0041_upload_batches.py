"""Track one family notification per confirmed set of uploads."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME

revision = "0041_upload_batches"
down_revision = "0040_web_push"
branch_labels = None
depends_on = None


def upgrade():
    options = dict(mysql_engine="InnoDB", mysql_charset="utf8mb4", mysql_collate="utf8mb4_unicode_ci")
    op.create_table(
        "upload_batch",
        sa.Column("id", sa.String(36), primary_key=True),
        sa.Column("owner_id", sa.BigInteger(), sa.ForeignKey("sys_user.id", ondelete="CASCADE"), nullable=False),
        sa.Column("expected", sa.Integer(), nullable=False),
        sa.Column("completed", sa.Integer(), nullable=False),
        sa.Column("closed_at", DATETIME(fsp=3)),
        **options,
    )
    op.create_table(
        "upload_batch_item",
        sa.Column("media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("batch_id", sa.String(36), sa.ForeignKey("upload_batch.id", ondelete="CASCADE"), nullable=False),
        **options,
    )
    op.create_index("ix_upload_batch_item_batch_id", "upload_batch_item", ["batch_id"])


def downgrade():
    op.drop_table("upload_batch_item")
    op.drop_table("upload_batch")
