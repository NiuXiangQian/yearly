"""Store whether an uploaded media item may appear in public share links."""
from alembic import op
import sqlalchemy as sa

revision = "0032_link_sharing"
down_revision = "0031"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("media", sa.Column("link_share_allowed", sa.Boolean(), nullable=False, server_default="1"))


def downgrade():
    op.drop_column("media", "link_share_allowed")
