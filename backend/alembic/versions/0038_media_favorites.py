"""Keep personal favorites separate from the shared media record."""
from alembic import op
import sqlalchemy as sa

revision = "0038_media_favorites"
down_revision = "0037_account_family_profile"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "media_favorite",
        sa.Column("user_id", sa.BigInteger(), sa.ForeignKey("sys_user.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("media_id", sa.BigInteger(), sa.ForeignKey("media.id", ondelete="CASCADE"), primary_key=True),
        mysql_engine="InnoDB",
        mysql_charset="utf8mb4",
        mysql_collate="utf8mb4_unicode_ci",
    )


def downgrade():
    op.drop_table("media_favorite")
