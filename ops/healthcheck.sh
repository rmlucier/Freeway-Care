#!/usr/bin/env bash
# 7:00 health check on Mac 2 (SPEC §13a): last night's backup landed, the monthly restore test is
# recent, and the Supabase project answers (a paused Free project doesn't). Problems → a macOS
# notification on Mac 2 and a line in status/health.txt (the Claude scheduled task reads it and
# tells Roy). Uses only the public URL + publishable key from ~/.freeway/backup.env.
set -uo pipefail
ENV_FILE="${FREEWAY_ENV:-$HOME/.freeway/backup.env}"
# shellcheck disable=SC1090
[ -f "$ENV_FILE" ] && { set -a; . "$ENV_FILE"; set +a; }
BACKUP_DIR="${BACKUP_DIR:-$HOME/Backups/freeway-care}"
problems=()

age_hours() { local f="$1"; [ -f "$f" ] || { echo 99999; return; }
  echo $(( ( $(date +%s) - $(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f") ) / 3600 )); }

b="$BACKUP_DIR/status/backup.txt"
if [ ! -f "$b" ]; then problems+=("no backup has ever run")
elif ! grep -q '^OK' "$b"; then problems+=("last backup failed: $(cut -c1-80 "$b")")
elif [ "$(age_hours "$b")" -gt 26 ]; then problems+=("last backup is $(age_hours "$b")h old")
fi
r="$BACKUP_DIR/status/restore.txt"
if [ ! -f "$r" ] || [ "$(age_hours "$r")" -gt $((24*35)) ]; then problems+=("restore test overdue (monthly)")
elif ! grep -q '^OK' "$r"; then problems+=("last restore test failed")
fi
if [ -n "${SUPABASE_URL:-}" ] && [ -n "${SUPABASE_PUBLISHABLE_KEY:-}" ]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 \
    -H "apikey: $SUPABASE_PUBLISHABLE_KEY" "$SUPABASE_URL/auth/v1/health")
  [ "$code" = "200" ] || problems+=("Supabase didn't answer (HTTP $code). Paused? Restore it in the dashboard.")
else
  problems+=("SUPABASE_URL / SUPABASE_PUBLISHABLE_KEY not set in $ENV_FILE")
fi

mkdir -p "$BACKUP_DIR/status"
if [ ${#problems[@]} -eq 0 ]; then
  echo "OK $(date -u +%Y-%m-%dT%H%MZ)" > "$BACKUP_DIR/status/health.txt"; echo "healthy"
else
  printf 'PROBLEM %s: %s\n' "$(date -u +%Y-%m-%dT%H%MZ)" "$(IFS='; '; echo "${problems[*]}")" > "$BACKUP_DIR/status/health.txt"
  command -v osascript >/dev/null && osascript -e "display notification \"$(IFS='; '; echo "${problems[*]}")\" with title \"Freeway Care health check\"" || true
  cat "$BACKUP_DIR/status/health.txt" >&2; exit 1
fi
