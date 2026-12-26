"""Session-bound Web Push subscriptions and coalesced delivery state."""
from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects.mysql import DATETIME

revision = "0040_web_push"
down_revision = "0039_family_updates"
branch_labels = None
depends_on = None


def upgrade():
    op.create_table(
        "web_push_target",
        sa.Column("id", sa.BigInteger(), primary_key=True),
        sa.Column("session_id", sa.String(64), sa.ForeignKey("user_session.id", ondelete="CASCADE"),
                  nullable=False, unique=True),
        sa.Column("endpoint_hash", sa.String(64), nullable=False, unique=True),
        sa.Column("subscription", sa.JSON(), nullable=False),
        sa.Column("due_at", DATETIME(fsp=3)),
        sa.Column("first_notice", sa.BigInteger()),
        sa.Column("revision", sa.BigInteger(), nullable=False),
        sa.Column("attempts", sa.Integer(), nullable=False),
        mysql_engine="InnoDB", mysql_charset="utf8mb4", mysql_collate="utf8mb4_unicode_ci",
    )
    op.create_index("ix_web_push_target_due_at", "web_push_target", ["due_at"])


def downgrade():
    op.drop_table("web_push_target")
