"""Store generated copy and its sources for timeline share cards."""
from alembic import op
import sqlalchemy as sa

revision = "0034_share_card_copy"
down_revision = "0033_media_duplicates"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("timeline_share", sa.Column("card_copy", sa.JSON(), nullable=True))


def downgrade():
    op.drop_column("timeline_share", "card_copy")
