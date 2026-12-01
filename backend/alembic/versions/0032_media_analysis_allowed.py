"""Store whether an uploaded media item may be analyzed."""
from alembic import op
import sqlalchemy as sa

revision = "0032"
down_revision = "0031"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("media", sa.Column("analysis_allowed", sa.Boolean(), nullable=False, server_default="1"))


def downgrade():
    op.drop_column("media", "analysis_allowed")
