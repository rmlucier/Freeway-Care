#!/usr/bin/env bash
# CI only (deploy job, after Roy approves): build the signed release APK and hand it to the in-app updater.
# Needs SUPABASE_ACCESS_TOKEN + SUPABASE_PROJECT_REF. Fetches the project's keys from the Management API
# (masked in logs), keeps the permanent signing key in the private `ci-private` bucket (made on first run),
# and uploads app.apk + version.json to the `app-releases` bucket that only signed-in app users can read.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SUPABASE_ACCESS_TOKEN:?}" "${SUPABASE_PROJECT_REF:?}" "${GITHUB_RUN_NUMBER:?}"
URL="https://${SUPABASE_PROJECT_REF}.supabase.co"
KEYS=$(curl -fsS -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" \
  "https://api.supabase.com/v1/projects/${SUPABASE_PROJECT_REF}/api-keys?reveal=true")
SERVICE=$(jq -r '[.[] | select(.name == "service_role")][0].api_key // empty' <<<"$KEYS")
PUBLISHABLE=$(jq -r '([.[] | select(.type == "publishable")][0].api_key) // ([.[] | select(.name == "anon")][0].api_key) // empty' <<<"$KEYS")
[ -n "$SERVICE" ] && [ -n "$PUBLISHABLE" ] || { echo "::error::Could not read project API keys"; exit 1; }
echo "::add-mask::$SERVICE"
storage() { curl -fsS -H "apikey: $SERVICE" -H "Authorization: Bearer $SERVICE" "$@"; }

# Permanent signing key: every APK is signed with it, so each one installs as an update over the last.
KS="$RUNNER_TEMP/freeway-release.jks"
if storage -o "$KS" "$URL/storage/v1/object/ci-private/freeway-release.jks" 2>/dev/null; then
  PW=$(storage "$URL/storage/v1/object/ci-private/keystore-password.txt")
else
  echo "First run: making the permanent signing key."
  PW=$(openssl rand -hex 24)
  keytool -genkeypair -keystore "$KS" -alias freeway -keyalg RSA -keysize 4096 -validity 36500 \
    -storepass "$PW" -keypass "$PW" -dname "CN=Freeway Care, O=Freeway Church, C=US" >/dev/null 2>&1
  storage -X POST -H "content-type: application/octet-stream" --data-binary @"$KS" "$URL/storage/v1/object/ci-private/freeway-release.jks" >/dev/null
  printf '%s' "$PW" | storage -X POST -H "content-type: text/plain" --data-binary @- "$URL/storage/v1/object/ci-private/keystore-password.txt" >/dev/null
fi
echo "::add-mask::$PW"

CODE=$((100 + GITHUB_RUN_NUMBER))
(cd android && SUPABASE_URL="$URL" SUPABASE_ANON_KEY="$PUBLISHABLE" APP_VERSION_CODE="$CODE" \
  FREEWAY_KEYSTORE_PATH="$KS" FREEWAY_KEYSTORE_PASSWORD="$PW" ./gradlew --no-daemon -q :app:assembleRelease)
APK=android/app/build/outputs/apk/release/app-release.apk
cp "$APK" FreewayCare.apk
SIZE=$(stat -c%s FreewayCare.apk)
printf '{"versionCode":%s,"versionName":"0.1.%s","sha":"%s","size":%s}\n' "$CODE" "$CODE" "${GITHUB_SHA::7}" "$SIZE" > version.json
storage -X POST -H "x-upsert: true" -H "content-type: application/vnd.android.package-archive" \
  --data-binary @FreewayCare.apk "$URL/storage/v1/object/app-releases/app.apk" >/dev/null
storage -X POST -H "x-upsert: true" -H "content-type: application/json" \
  --data-binary @version.json "$URL/storage/v1/object/app-releases/version.json" >/dev/null
echo "Published build $CODE ($SIZE bytes) for the in-app updater."
