"""Count visits to individual media through public shares."""
from alembic import op
import sqlalchemy as sa

revision = "0035_media_share_visits"
down_revision = "0034_share_card_copy"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "media_share_visit",
        sa.Column("media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("visit_count", sa.BigInteger(), nullable=False, server_default="1"),
        mysql_engine="InnoDB",
        mysql_charset="utf8mb4",
        mysql_collate="utf8mb4_unicode_ci",
    )


def downgrade():
    op.drop_table("media_share_visit")
