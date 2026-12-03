"""Persist the automatic retry budget for media previews."""

from alembic import op
import sqlalchemy as sa

revision = "0036_preview_retries"
down_revision = "0035_media_share_visits"
branch_labels = None
depends_on = None


def upgrade():
    for name in ("display_preview", "video_preview"):
        op.add_column(
            name,
            sa.Column("retry_count", sa.Integer(), nullable=False, server_default="0"),
        )


def downgrade():
    for name in ("video_preview", "display_preview"):
        op.drop_column(name, "retry_count")
