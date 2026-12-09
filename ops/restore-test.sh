#!/usr/bin/env bash
# Monthly restore test (mandatory, SPEC §3b): decrypt the newest backup and restore it into a
# scratch database on the LOCAL Supabase (never prod), then count rows in key tables.
#   AGE_IDENTITY=path to the age private key (bring it from the safe on a USB stick; remove after)
#   LOCAL_DB_URL (default local Supabase)
set -euo pipefail
umask 077
: "${AGE_IDENTITY:?path to the age private key}"
BACKUP_DIR="${BACKUP_DIR:-$HOME/Backups/freeway-care}"
DB_URL="${LOCAL_DB_URL:-postgresql://postgres:postgres@127.0.0.1:54322/postgres}"
case "$DB_URL" in *127.0.0.1*|*localhost*) ;; *) echo "Refusing: restore tests run on a local database only" >&2; exit 1;; esac
PG_RESTORE="${PG_RESTORE:-pg_restore}"
latest="$(ls -t "$BACKUP_DIR"/nightly/freeway-care-*.dump.age | head -1)"
scratch="restore_test_$(date +%Y%m%d)"
admin="${DB_URL%/*}/postgres"
psql "$admin" -q -c "drop database if exists $scratch" -c "create database $scratch"
age --decrypt --identity "$AGE_IDENTITY" "$latest" | "$PG_RESTORE" --no-owner --no-privileges --dbname="${DB_URL%/*}/$scratch" 2>/dev/null || true
counts="$(psql "${DB_URL%/*}/$scratch" -At -c "select 'people=' || count(*) from public.people" \
                                        -c "select 'contacts=' || count(*) from public.contact_events" \
                                        -c "select 'prayer=' || count(*) from public.prayer_requests" | tr '\n' ' ')"
psql "$admin" -q -c "drop database $scratch"
people="$(echo "$counts" | sed -n 's/.*people=\([0-9]*\).*/\1/p')"
mkdir -p "$BACKUP_DIR/status"
if [ "${people:-0}" -gt 0 ]; then
  echo "OK $(date -u +%Y-%m-%dT%H%MZ) $(basename "$latest") $counts" > "$BACKUP_DIR/status/restore.txt"
  echo "restore ok: $counts"
else
  echo "FAIL $(date -u +%Y-%m-%dT%H%MZ) $(basename "$latest") $counts" > "$BACKUP_DIR/status/restore.txt"
  echo "restore FAILED: $counts" >&2; exit 1
fi
