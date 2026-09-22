"""enable row level security on every remaining public table

Revision ID: ec59c034f881
Revises: e4a1c9d27f6b
Create Date: 2026-09-22 10:00:00.000000

e4a1c9d27f6b enabled RLS on the app's 18 tables but hardcoded that list,
so it missed `alembic_version` (created by Alembic itself, not a model) —
Supabase's linter still flagged it, which is why the rls_disabled_in_public
warning came back after that patch. Rather than hardcode another list and
risk the same gap the next time a table is added, this scans pg_tables for
anything in `public` still missing RLS and enables it dynamically. Same
reasoning as before: this app connects as the `postgres` role (BYPASSRLS),
so enabling RLS with no policies closes the PostgREST API without touching
how the backend talks to Postgres.
"""
from typing import Sequence, Union

from alembic import op

# revision identifiers, used by Alembic.
revision: str = 'ec59c034f881'
down_revision: Union[str, None] = 'e4a1c9d27f6b'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute("""
        DO $$
        DECLARE r record;
        BEGIN
          FOR r IN
            SELECT tablename FROM pg_tables
            WHERE schemaname = 'public' AND rowsecurity = false
          LOOP
            EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', r.tablename);
          END LOOP;
        END $$;
    """)


def downgrade() -> None:
    op.execute('ALTER TABLE "alembic_version" DISABLE ROW LEVEL SECURITY')
