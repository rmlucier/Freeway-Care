#!/usr/bin/env bash
# Nightly prod backup on Mac 2 (SPEC §3b): pg_dump → age encrypt → Backups/.
# Keeps 90 days of nightlies + the first backup of each month for a year.
# Config (never committed): ~/.freeway/backup.env with
#   SUPABASE_DB_URL=postgresql://...      (Supabase → Connect → Session pooler, read with the db password)
#   AGE_RECIPIENT=age1...                 (public key; the private key lives in the church safe, NOT on Mac 2)
#   BACKUP_DIR=$HOME/Backups/freeway-care (optional)
#   PG_DUMP=/opt/homebrew/opt/postgresql@17/bin/pg_dump (optional; must be >= server version 17)
# Writes a one-line status to $BACKUP_DIR/status/backup.txt for the health check. Never prints secrets.
set -euo pipefail
umask 077
ENV_FILE="${FREEWAY_ENV:-$HOME/.freeway/backup.env}"
[ -f "$ENV_FILE" ] || { echo "missing $ENV_FILE" >&2; exit 1; }
# shellcheck disable=SC1090
set -a; . "$ENV_FILE"; set +a
: "${SUPABASE_DB_URL:?set in $ENV_FILE}" "${AGE_RECIPIENT:?set in $ENV_FILE}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/Backups/freeway-care}"
PG_DUMP="${PG_DUMP:-pg_dump}"
mkdir -p "$BACKUP_DIR/nightly" "$BACKUP_DIR/monthly" "$BACKUP_DIR/status"

stamp="$(date -u +%Y-%m-%dT%H%MZ)"
out="$BACKUP_DIR/nightly/freeway-care-$stamp.dump.age"
tmp="$out.partial"
status="$BACKUP_DIR/status/backup.txt"
fail() { echo "FAIL $stamp $1" > "$status"; rm -f "$tmp"; echo "backup failed: $1" >&2; exit 1; }

# Custom format, data + schema for public/auth. Piped straight into age: no plaintext on disk.
"$PG_DUMP" --format=custom --no-owner --no-privileges --schema=public --schema=auth \
  --dbname="$SUPABASE_DB_URL" 2>"$BACKUP_DIR/status/pg_dump.err" \
  | age --encrypt --recipient "$AGE_RECIPIENT" > "$tmp" || fail "pg_dump/age (see status/pg_dump.err)"
size=$(wc -c < "$tmp" | tr -d ' ')
[ "$size" -gt 10000 ] || fail "dump too small ($size bytes)"
mv "$tmp" "$out"

# First backup of the month also goes to monthly/ (kept a year).
month="$(date -u +%Y-%m)"
ls "$BACKUP_DIR/monthly/" 2>/dev/null | grep -q "freeway-care-$month" || cp "$out" "$BACKUP_DIR/monthly/"

find "$BACKUP_DIR/nightly" -name 'freeway-care-*.dump.age' -mtime +90 -delete
find "$BACKUP_DIR/monthly" -name 'freeway-care-*.dump.age' -mtime +366 -delete
echo "OK $stamp $size $(basename "$out")" > "$status"
echo "backup ok: $(basename "$out") ($size bytes)"
