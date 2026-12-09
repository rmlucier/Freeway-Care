#!/usr/bin/env bash
# Reset the LOCAL database (migrations + fake seed) and run the SQL tests.
# Needs local Supabase: `npx supabase db start` (or `supabase start`). Never points at prod.
set -euo pipefail
cd "$(dirname "$0")/.."
DB_URL="${LOCAL_DB_URL:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}"
case "$DB_URL" in *127.0.0.1*|*localhost*) ;; *) echo "Refusing: not a local database" >&2; exit 1;; esac
npx supabase db reset
for f in supabase/tests/*.sql; do
  echo "── $f"
  psql "$DB_URL" -v ON_ERROR_STOP=1 -q -o /dev/null -f "$f"
done
