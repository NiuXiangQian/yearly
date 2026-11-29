"""Store visibility and notes for named batches."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME

revision = "0029"
down_revision = "0028"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "media_batch_setting",
        sa.Column("id", sa.BigInteger(), primary_key=True),
        sa.Column("name", sa.String(255), nullable=False, unique=True),
        sa.Column("hidden", sa.Boolean(), nullable=False, server_default="0"),
        sa.Column("note", sa.String(500), nullable=False, server_default=""),
        sa.Column("updated_by", sa.BigInteger(), sa.ForeignKey("sys_user.id")),
        sa.Column("created_at", DATETIME(fsp=3), nullable=False),
        sa.Column("updated_at", DATETIME(fsp=3), nullable=False),
        mysql_engine="InnoDB", mysql_charset="utf8mb4", mysql_collate="utf8mb4_unicode_ci",
        mysql_row_format="DYNAMIC",
    )
    op.create_index("ix_media_batch", "media", ["purpose", "status", "batch_name"],
                    mysql_length={"batch_name": 150})


def downgrade():
    op.drop_index("ix_media_batch", table_name="media")
    op.drop_table("media_batch_setting")
