#!/usr/bin/env bash
# Run Claude connector tests against LOCAL Supabase. Needs deno and `npx supabase db start`.
set -euo pipefail
cd "$(dirname "$0")/.."
export LOCAL_DB_URL="${LOCAL_DB_URL:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}"
case "$LOCAL_DB_URL" in *127.0.0.1*|*localhost*) ;; *) echo "Refusing: not a local database" >&2; exit 1;; esac
deno test --allow-net --allow-env --allow-read supabase/functions/mcp/mcp_test.ts supabase/functions/_shared/pco_test.ts supabase/functions/_shared/voice_test.ts supabase/functions/_shared/ical_test.ts supabase/functions/_shared/comms_test.ts supabase/functions/push/handler_test.ts supabase/functions/invite/handler_test.ts
