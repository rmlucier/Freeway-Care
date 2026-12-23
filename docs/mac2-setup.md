# Mac 2 setup (backups, health check, scheduled Claude tasks)

Mac 2 is the church Mac mini in the server rack (SPEC §3). It runs two scripts on a timer and
hosts the Claude desktop app's scheduled tasks. It never holds the backup private key.

## 1. One-time machine setup
- Energy: "Start up automatically after a power failure" on; never sleep. UPS + Ethernet.
- User `freeway-server`, auto-login, screen locks immediately. Tailscale + Screen Sharing + SSH.
- Homebrew, then: `brew install postgresql@17 age git`
- `git clone https://github.com/rmlucier/Freeway-Care.git ~/freeway-care` (pull to update scripts).

## 2. Backup key (do this on Roy's laptop, not Mac 2)
- `age-keygen -o freeway-backup-key.txt` → prints the **public** key (`age1…`).
- Print the key file, put it in the church safe, put a copy on a USB stick in the safe, then delete the file.
- Only the public key goes on Mac 2. Without the private key nobody (including Mac 2) can read a backup.

## 3. Config on Mac 2: `~/.freeway/backup.env` (chmod 600, never committed)
```
PATH=/opt/homebrew/bin:$PATH
SUPABASE_DB_URL=<Session pooler URI from Supabase → Connect, with the DB password filled in>
AGE_RECIPIENT=age1…
PG_DUMP=/opt/homebrew/opt/postgresql@17/bin/pg_dump
SUPABASE_URL=https://advzcmzrkqqxwlgluiws.supabase.co
SUPABASE_PUBLISHABLE_KEY=sb_publishable_…
```
The `PATH` line lets the timers find `age`, which Homebrew installs outside the default path.
Copy the exact pooler URL from Supabase → Connect → Session pooler. Roy pastes the password.

## 4. Timers
```
cp ~/freeway-care/ops/launchd/*.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/church.freeway.backup.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/church.freeway.healthcheck.plist
~/freeway-care/ops/backup.sh && ~/freeway-care/ops/healthcheck.sh   # first run by hand
```
- 2:30 nightly backup → `~/Backups/freeway-care/nightly` (90 days) + first of each month in `monthly/` (1 year).
- 7:00 health check → `~/Backups/freeway-care/status/health.txt` + a Mac notification on problems.

## 5. Monthly restore test (mandatory: this is the only backup)
Bring the USB key from the safe, then on Mac 2 with local Supabase running (`npx supabase db start` in ~/freeway-care):
```
AGE_IDENTITY=/Volumes/KEY/freeway-backup-key.txt ~/freeway-care/ops/restore-test.sh
```
Eject the USB and return it to the safe. The health check flags a restore test older than 35 days.

## 6. Scheduled Claude tasks (Claude desktop app on Mac 2, "Require this computer")
Connectors: Freeway Care (a token for each pastor's task) and Block Scheduling. Folder: `Backups/` only.

**6:00 daily picks (one task per pastor)**
> Use Freeway Care. Call get_voice_profile, then get_today. For each person in this week's list, call event_angle; if it returns an event, the opener can be a personal invite to it (a question, not a flyer) and log_event_invite once I've sent it. Write one opener per person in my voice (check_draft until it passes) and save them with set_daily_picks. Then call event_followups and list anyone I should check on after an event. Then list_unfiled_notes and propose how to file each one, but don't save anything. Put today's 3 names on my Block Scheduling board.

**Every 6 hours: church calendar (Roy's task only)**
> Use Freeway Care. Call sync_calendar. For each untagged event, tag_event with the audience and kind it's clearly for (ask me only if it's unclear). Say nothing unless something needs me.

**7:15 backup check**
> Read Backups/freeway-care/status/health.txt. If it doesn't start with OK, tell me exactly what it says and what to do. If it's OK, say nothing.

**Wednesday 6:00 summary (one task per pastor; Roy's also writes the church one)**
> Use Freeway Care. Call get_summary_data and write my Wednesday summary in plain words, short sections, names only for people past their rhythm. Flag answered prayers that are OK to share. Save it with save_summary. (Roy only:) Then call get_summary_data with scope church and save a combined summary with combined=true. No prayer details, pressure points or private notes in the combined one.

**1st of the month, 6:00: board snapshot (Roy's Claude)**
> Use Freeway Care. Call board_snapshot for last month and write a one-page board summary as a doc: counts only, no names, no Care Levels. Lead with the three numbers that moved most, then the full list. Put it in the board packet folder.

**December 1, 7:00: leader thank-you (Roy's Claude)**
> Use Freeway Care. Call create_leader_thankyou, write one warm, specific thank-you per leader in my voice (who they are, one concrete thing they did this year), add_drafts to that batch, then finish_drafting. I review and send in the app.

**Monday 7:00, kids/youth pastors (their own Claude): parent cue reminder**
> Use Freeway Care. Ask me what kids learned Sunday (story, big idea, one question), call create_parent_cue, write a short varied text per family with the child's name and the question, add_parent_cue_drafts, then finish_parent_cue.

**Monday 6:00: week's comms plan (Roy's Claude)**
> Use Freeway Care. Call get_comms_week. Build this week's plan: the big-message angle (which week of it this is), the email theme, the one priority event for personal invites, and a church-wide text only if something needs action. Tell me privately what's working in email (story-led vs event-led). Save with plan_comms_week.

**Tuesday 6:00: Thursday email draft (Roy's Claude)**
> Use Freeway Care. Call get_comms_week and testimony_candidates. Draft the Thursday email in my voice with draft_email: 150–250 words, one story (named only if testimony-OK), one next step, {calendar} for the calendar link, a subject that names the one specific thing. I'll approve it in the app and paste it into PCO People.

**Saturday 7:00: stage line (Roy's Claude)**
> Use Freeway Care. Call get_comms_week and draft one sentence for Sunday's stage with one action, using draft_stage_line. The big message, or something this Sunday or needing action this week. Never a list.

Before any church-wide text about an event, ask Claude for broadcast_exclusions and take those people off the list: personal invites win.

**Pushes (when one is live)**
- In the daily picks task, add: "Call push_picks. Use at most one as a pick with the push as the reason, never for someone who needs care, then mark_push_mention."
- **Monday 6:30 (Roy's Claude):** "If there's a sermon next step from Sunday, draft a personal question per person in its batch (not a reminder), varied, then finish_drafting."
- **Daily (each pastor):** "Call push_followups and fold any due follow-ups into today's list."

**Push response page hosting (one time):** the page is `web/push/index.html` (static). Host it (Vercel or GitHub Pages) at a URL ending in `/push/`, then tell Claude `set_push_page_url`. Supabase only serves HTML on a custom domain, so the page can't live on the Edge Function itself.

**Integrations (step 21)**
- **Daily 6:05 and 13:00, each pastor (needs the Google Calendar connector in that pastor's Claude):** "Read my Google Calendar for the last 2 days and the next 7. Call sync_calendar_meetings with those events (id, title, start, end, location, attendee emails). For each newly held meeting, ask me how it went and offer a quick note."
- **Daily 6:10, each pastor (needs the Block Scheduling connector):** "Call board_items from Freeway Care. Check my board for matching items, then add the missing ones with add_items. Never put prayer, notes, or ratings on the board."
- **Mondays 8:00, Roy:** "Call pco_guest_workflow (dry_run first and show me), then run it." Give the workflow number once.

## 7. Dev machine (build and test the app here)
Two clones: `~/Code/Freeway-Care` is for development. `~/freeway-care` stays on `main` and only runs the timers.
Tools load from `~/.config/freeway-dev.sh` (Java 17, Android SDK, Homebrew, Docker socket). The Supabase CLI is pinned to 3.5.0.
Mac 2 has 8 GB of memory, so don't run the emulator beside the full local Supabase. The trimmed one below is fine.
```
# App: build, test, open in the emulator
cd ~/Code/Freeway-Care/android && ./gradlew --no-daemon :app:assembleDebug :app:testDebugUnitTest
emulator -avd freeway -memory 2048 -no-snapshot-save &
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb shell am start -n church.freeway.care/.MainActivity
adb emu screenrecord screenshot /tmp   # adb screencap is black: the app blocks screenshots
adb emu kill

# Database: start Docker, then test
cd ~/Code/Freeway-Care && colima start && npx supabase db start
ops/test-db.sh && ops/test-mcp.sh      # test-mcp needs the fresh database test-db leaves
colima stop

# Signed-in app with fake people: sign-in and data services only, then build and open the app as above
colima start && npx supabase stop   # a database-only start blocks the next line
npx supabase start -x studio,logflare,vector,imgproxy,storage-api,realtime,edge-runtime,postgres-meta,mailpit,supavisor
npx supabase status                 # publishable key goes in android/local.properties as SUPABASE_ANON_KEY
```
Sign in with a seed login from the README. Only debug builds may use http, and only to 10.0.2.2 (this Mac, seen from the emulator).
`android/local.properties` (git-ignored) points the app at local Supabase, never prod.
