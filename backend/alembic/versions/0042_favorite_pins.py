"""Allow each account to pin its own favorites."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME

revision = "0042_favorite_pins"
down_revision = "0041_upload_batches"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("media_favorite", sa.Column("pinned_at", DATETIME(fsp=3), nullable=True))


def downgrade():
    op.drop_column("media_favorite", "pinned_at")
