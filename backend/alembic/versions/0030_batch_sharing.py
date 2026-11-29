"""Store the batch link permission and exact batch share scope."""
from alembic import op
import sqlalchemy as sa

revision = "0030"
down_revision = "0029"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("media_batch_setting", sa.Column("share_allowed", sa.Boolean(), nullable=False, server_default="1"))
    op.add_column("timeline_share", sa.Column("batch_name", sa.String(255)))


def downgrade():
    # Keep the older API from broadening a batch link or exposing blocked media.
    op.execute("UPDATE timeline_share SET revoked = 1 WHERE batch_name IS NOT NULL")
    op.execute("UPDATE media_batch_setting SET hidden = 1 WHERE share_allowed = 0")
    op.drop_column("timeline_share", "batch_name")
    op.drop_column("media_batch_setting", "share_allowed")
