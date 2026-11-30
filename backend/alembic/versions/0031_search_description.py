"""Retain the searchable description composed from visual and capture information."""
from alembic import op
import sqlalchemy as sa

revision = "0031"
down_revision = "0030"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("media_search_index", sa.Column("context_description", sa.Text()))


def downgrade():
    op.drop_column("media_search_index", "context_description")
