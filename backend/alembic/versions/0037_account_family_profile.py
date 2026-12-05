"""Allow a family account to be associated with a person profile."""

from alembic import op
import sqlalchemy as sa

revision = "0037_account_family_profile"
down_revision = "0036_preview_retries"
branch_labels = None
depends_on = None


def upgrade():
    op.add_column("sys_user", sa.Column("family_profile_id", sa.BigInteger(), nullable=True))
    op.create_unique_constraint("uq_user_family_profile", "sys_user", ["family_profile_id"])
    op.create_foreign_key(
        "fk_user_family_profile", "sys_user", "child", ["family_profile_id"], ["id"],
        ondelete="SET NULL",
    )


def downgrade():
    op.drop_constraint("fk_user_family_profile", "sys_user", type_="foreignkey")
    op.drop_constraint("uq_user_family_profile", "sys_user", type_="unique")
    op.drop_column("sys_user", "family_profile_id")
