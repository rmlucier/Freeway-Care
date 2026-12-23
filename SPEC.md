# Freeway Care — Complete App Spec

Pastoral care app for Freeway Church (Albion, MI).
Pastors: Roy (admin) and Elissa. Future: trusted leaders with scoped access.
Stack: Android (Kotlin + Jetpack Compose) · Supabase Free (DB + Edge Functions for the Claude connector) · Claude · church Mac mini (Mac 2).
Built with Claude Code. Start every session in plan mode with this file.

---

## 1. Purpose

**Goal:** Every adult at Freeway has a real two-way conversation with a pastor at least every 2 weeks, every reply gets answered within a day, and nobody walks through a big life moment alone.

**A conversation** = they replied and a pastor replied back. A sent text with no reply is not a conversation.

**Who pastors whom**
- Roy ↔ men 18+ (one-on-one)
- Elissa ↔ women 18+ (one-on-one)
- Couple threads (pastor + both spouses) for household moments and holidays
- Teens 16–17: always teen + parent (+ same-gender pastor). Never one-on-one.
- Leaders (later): scoped to their assigned people only

**The rhythm**
- **Daily (10 min):** open the app → whoever is left on this week's list + anyone whose text needs extra care → tap to text or call.
- **After any conversation:** a quick note in the app (keyboard voice-to-text) or tell Claude; Claude files it.
- **Wednesday:** staff summary.
- **Seasonal:** Christmas, Easter, birthdays, anniversaries → drafted, approved, sent.

**Design test for every screen:** *Would Elissa use this without training?*

**Scale (Dec 2026):** ~120 people, ~80 adults → ~40 per pastor, which fits the 2-week goal at 3 picks a day. Both pastors are on Android. PCO People data is clean. Board approved note-keeping.

---

## 2. Non-negotiables

1. A human approves every text. Claude can never send.
2. Texts come from the pastor's own number, one-to-one or a defined couple/teen thread.
3. No message bodies are ever stored, sent off the phone, or shown to Claude. The one read (Roy, 2026-12-23): the phone checks an incoming text's notification against a word list (hospital, hurt, died…) and keeps only the topic, never the words. All other context comes from what a pastor dictates or types.
4. Openers are questions, not announcements. Announcements belong to email and church comms.
5. Sensitive content (prayer, pressure points, private notes) is visible only to its author (and anyone they share it with), enforced by RLS. App-level encryption is deferred; see §6.
6. **No giving data in this app. Ever.**
7. A thread with a minor must include a parent/guardian (enforced in the database).
8. Batch sends: 30–60s randomized spacing, max 80 per batch, quiet hours 8:00–21:00, each draft sends once.
9. The app has exactly **two ratings**, and no others: the **Care Level** (§8b: what this person needs from the church right now) and the **Connectedness ring** (§8c: Core / Connected / Fringe, how woven into the church they are). Neither measures spiritual worth. Both are visible to pastors and staff only, always show *why*, and are never shown to the person, sent in a text or email, used in a draft, or exported. No other scores, streaks, or percentages are shown.
10. People can ask what's kept about them and ask for it to be deleted, and it gets done.
11. **No reply = change the angle or channel, never re-send.** The app never drafts "did you get my text?" and always tells the pastor why it's suggesting what it suggests.

---

## 3. Infrastructure

| Piece | Choice | Notes |
|---|---|---|
| Database + auth | Supabase **Free** project `freeway-care` (roy@freeway.church) | No paid plan. Backups handled by Mac 2; pausing prevented by daily jobs (§3b) |
| Server logic | Supabase Edge Functions + Postgres functions | Rhythm calc, status views, scheduled jobs (pg_cron) |
| MCP server | **Supabase Edge Functions** (MCP streamable HTTP) | Included in Free. Tokens: `claude_mcp`, `muse_signal` (write-only) |
| Android | Kotlin, Compose, Room (offline), WorkManager, Android Keystore | Sideloaded; same app for all users, screens by role |
| Input | Android keyboard voice-to-text, or just tell Claude | No custom speech/parsing in the app |
| Backups | Mac 2 nightly `pg_dump` → `age` encryption → 90-day retention + monthly copy kept 1 year | Restore test monthly |
| Scheduled Claude tasks | Mac 2 (Claude desktop app, "Require this computer") | Daily picks, Wednesday summary, backup check |
| People source | Planning Center People API (personal access token) | Nightly sync; PCO stays the master for basics |

**Mac 2 (server rack):** always on, restart after power loss, auto-login `freeway-server` + immediate screen lock, FileVault off (backups encrypted at file level), Tailscale + Screen Sharing + SSH, Claude desktop app as login item, connected folders: `Backups/`, `Freeway Care/` only. UPS, Ethernet, HDMI to security TV, wireless keyboard at rack.

---

## 3a. Repo, hosting, and deployment

**Where things live**
| Piece | Home | How it updates |
|---|---|---|
| All code | **Private GitHub repo `freeway-care`** (under the church/Roy's account) | Claude Code commits; Roy reviews and pushes |
| Claude connector (MCP server) | **Supabase Edge Functions**, code in `/supabase/functions/mcp` | GitHub Action deploys on push to `main` via Supabase CLI. Roll back by reverting the commit. |
| Database | **Supabase Free** `freeway-care` (prod, cloud) + **local Supabase** for dev (Supabase CLI + Docker on Roy's Mac) | Migrations in `/supabase/migrations`, tested locally first, then pushed to prod deliberately |
| Android app | Built from `/android` | Signed release → **Firebase App Distribution** → Roy and Elissa get an update prompt |
| Backups + scheduled Claude tasks | **Mac 2** (church server rack) | Scripts live in `/ops` in the repo; Mac 2 pulls them |

**Repo layout**
```
freeway-care/
  SPEC.md
  SETUP-NEW-CHURCH.md
  CLAUDE.md                 # rules for Claude Code (see below)
  .gitignore                # includes .env*, keystore files, google-services.json
  android/                  # Kotlin + Compose app
  supabase/
    functions/mcp/          # Claude connector (Edge Function)
    migrations/
    seed.sql                # fake people only (Practice Pete, etc.)
  ops/
    backup.sh               # pg_dump → age encrypt → Backups/
    healthcheck.sh
  docs/
    crisis-protocol.md
    board-policy.md
    lost-phone.md
    one-page-guide.md
```

**Secrets — never in the repo**
- Supabase URL/keys, PCO token, Claude connector tokens, Muse token, Sentry DSN, Android signing keystore.
- Production values live only in **Supabase secrets** (for Edge Functions), GitHub Actions secrets (for deploy), and on Mac 2.
- Local development uses `.env.local` (git-ignored). Provide `.env.example` with blank keys.
- Claude Code works with **dev** credentials only; prod keys are never on Roy's laptop in plain files.

**CLAUDE.md (first file in the repo)**
- Read SPEC.md before any work. Start in plan mode.
- Never commit secrets. Never print secret values.
- Never run migrations or scripts against prod. Prod changes are done by Roy.
- Seed data is fake only. Never paste real congregant data into code, tests, or commits.
- Small commits with clear messages; one feature per branch.

**Branching**
- `main` = production. Feature branches → test against local Supabase → merge → GitHub Action deploys Edge Functions + runs pending migrations on prod.

**For other churches (later)**
- Mark the repo a GitHub **template**. `SETUP-NEW-CHURCH.md` walks a church through: use template → create a free Supabase project → add secrets → run the setup Action (migrations + Edge Function deploy).
- Each church runs its own copy (own Supabase, own tokens). `church_id` stays in the schema so a hosted multi-church version is possible later without a rebuild.

---

## 3b. Running on Supabase Free (no paid plan)

| Free-plan gap | How it's covered |
|---|---|
| No automatic backups | Mac 2 nightly `pg_dump` → `age` encrypted → 90 days kept + monthly copies for a year. **Monthly restore test into local Supabase is mandatory**, since this is the only backup. Optional second copy to Google Drive (already encrypted). |
| Pauses after a week of no activity | The 6:00 daily-picks job and Mac 2's 7:00 health check both hit the database every day. Health check alerts Roy if the project ever reports paused. |
| Only 2 active free projects | Prod uses one. Dev runs locally, so no second cloud slot needed. Check whether Block Scheduling or another app already uses a free slot. |
| Worst-case data loss | Up to ~24 hours (since last nightly backup). Acceptable for this app. |
| Upgrade trigger | Revisit Pro only if: a third church joins on this project, the database nears 500 MB, or nightly backups ever fail twice in a month. |

---

## 4. Users, roles, visibility

```sql
pastors (
  id uuid pk,                 -- = auth.users.id
  name text,
  phone_e164 text,
  role text check (role in ('admin','pastor','staff','children_pastor','youth_pastor','leader')),
  gender text check (gender in ('m','f')),
  public_key text,
  active bool default true
)
```

| Data | Author | Other pastors | Leaders |
|---|---|---|---|
| Basics, household, family dates, work, Bible, gifts, path stage, connections | ✓ | ✓ | Only their assigned people |
| Contact log (who/when/which pastor) | ✓ | ✓ (mutual accountability) | Own only |
| Promises | ✓ | ✓ | Own only |
| Prayer, pressure points, private notes | ✓ | Only if shared | Only if shared with them |
| Care Level (color, label, reasons) + Paul/Timothy | ✓ | ✓ | Staff: ✓ for everyone · Leaders: their people only |
| Connectedness ring (ring, reasons) + vibe check-ins | ✓ | ✓ | Staff: ✓ for everyone, can enter vibe · Leaders: no |
| Kids/youth pastor | Their families only: parents, kids, their own notes, parent Care Level color + label | — | — |
| Batches, import, settings, assignments | Admin only | — | — |

---

## 5. Data model

### People and structure
```sql
churches (id uuid pk, name text, state text, pco_org_id text, created_at timestamptz)

-- every table below carries church_id uuid fk -> churches; RLS scopes all reads/writes to the user's church

households (id uuid pk, church_id uuid fk, name text, address text, pco_household_id text)

people (
  id uuid pk, household_id uuid fk,
  first_name text, last_name text, nickname text,
  phone_e164 text unique, email text,
  pco_id text unique,
  gender text check (gender in ('m','f')),
  birthdate date, is_minor bool generated,
  first_visit_on date,
  salvation_on date, baptized_on date, joined_on date, first_served_on date,
  is_leader bool default false,
  status text check (status in ('guest','regular','member','edges','moved','left','deceased')) default 'guest',
  closeness text check (closeness in ('close','regular','newer')) default 'newer',
  assigned_pastor uuid fk -> pastors,
  rhythm_days int,                      -- null = use rules (§8)
  path_stage text check (path_stage in ('guest','connect','cultivate','contribute','lead')),
  next_step text,
  photo_url text,                       -- from PCO
  notes_consent bool default false, notes_consent_at timestamptz, notes_consent_by uuid,
  do_not_text bool default false,
  preferred_channel text check (preferred_channel in ('text','call','in_person','email')) default 'text',
  exclude_from_care bool default false,
  needs_care bool default false, needs_care_since timestamptz, needs_care_note text,
  updated_at timestamptz
)

threads (id uuid pk, kind text check (kind in ('solo','couple','teen_parent','group')), label text, owner_pastor uuid fk)
thread_members (thread_id uuid fk, person_id uuid fk, primary key (thread_id, person_id))
```

### Profile (each table has `author_pastor uuid`, `created_at`, `updated_at`)
```sql
work          (id, person_id, job_title, employer, since date, how_its_going text, current bool)
life_goals    (id, person_id, goal text, target_timeframe text, status text check (status in ('active','reached','set_aside')))
dreams        (id, person_id, dream text)
bible_reading (id, person_id, book_or_plan text, started_on date, last_mentioned date, finished_on date)
relationships (id, person_id, related_person_id uuid null, name text, relation text, birthdate date, anniversary date, deceased_on date)
gifts_skills  (id, person_id, skill text, kind text check (kind in ('trade','professional','spiritual_gift','hobby','language')))
interests     (id, person_id, interest text)          -- fishing, Michigan football, coffee
```

### Sensitive (author-only via RLS)
```sql
prayer_requests (
  id, person_id, author_pastor,
  request text, outcome text,          -- outcome = what "answered" looks like
  asked_on date, check_back_on date,
  cadence text check (cadence in ('once','weekly','monthly')),
  status text check (status in ('open','answered','ongoing','closed')),
  answered_on date, how_god_provided text,
  testimony_ok bool default false,
  push_id uuid null,                   -- linked campaign (e.g. Breakthrough Month)
  shared_with uuid[] default '{}'      -- pastor ids
)
pressure_points (id, person_id, author_pastor, description text, since date, resolved_on date, shared_with uuid[])
private_notes   (id, person_id, author_pastor, body text, shared_with uuid[])
```
Column names are kept plain so app-level encryption can be added later by swapping these columns to `*_enc bytea` without changing the rest of the model.

### Commitments, events, connections
```sql
promises (
  id, person_id, author_pastor,
  promise text, due_on date,
  status text check (status in ('open','done','dropped')), done_on date
)

commitments (
  id, person_id, push_id uuid null, author_pastor,
  kind text,                      -- e.g. scripture, serve, invite, prayer, generosity (no financial detail stored)
  description text, chosen_on date, check_back_on date,
  status text check (status in ('open','kept','adjusted','dropped'))
)

life_events (
  id, person_id, event_type text, event_date date, note text,
  source text check (source in ('pastor','pco','muse','birthday_engine')),
  acknowledged bool default false      -- has a pastor reached out since?
)
-- event_type: baby, engagement, wedding, hospital, surgery, death_in_family, move, new_job, job_loss,
-- graduation, retirement, baptism, salvation, first_visit, joined_group, started_serving, other

connections (
  person_a uuid fk, person_b uuid fk,
  kind text check (kind in ('invited_by','friends','small_group','serves_with','coworkers','neighbors','introduced_by_pastor')),
  since date, primary key (person_a, person_b, kind)
)

groups (id, name, kind text check (kind in ('small_group','serve_team','class','mens','womens','youth')), pco_group_id text, leader_person_id uuid)
group_members (group_id, person_id, joined_on date, role text)
```

### Attendance (from PCO Check-Ins / Services, if used)
```sql
attendance (person_id, service_date date, source text, primary key (person_id, service_date))
```

### Conversation tracking (metadata only)
```sql
contact_events (
  id, person_id, thread_id null, pastor_id,
  channel text check (channel in ('sms','call','in_person','video','email','card')),
  direction text check (direction in ('out','in')),
  occurred_at timestamptz,
  source text check (source in ('tap_to_text','tap_to_call','batch_send','call_log','notification','share','note','claude','manual','waiting_cleared'))
  -- no 'sms_log': RCS stays on, so there is no SMS log reader (§9)
)
```

### Derived views
```sql
person_status (
  person_id, pastor_id,
  last_out_at, last_in_at, last_real_conversation_at,
  awaiting_reply bool, awaiting_since timestamptz,
  days_since_conversation int, rhythm_days int,
  overdue_by int,                       -- internal only
  unanswered_streak int,                -- consecutive outbound texts with no reply; internal only
  missed_sundays int,                   -- from attendance
  open_promises int, prayer_checkbacks_due int,
  unacknowledged_events int
)

person_timeline (person_id, at timestamptz, kind text, summary text, sensitive bool, author_pastor uuid)
```

### Workflow tables
```sql
daily_picks (id, pastor_id, pick_date, person_id, thread_id, reason text, opener text, status text check (status in ('shown','texted','called','skipped','snoozed')))
batches (id, name, occasion text, status text, created_by uuid, created_at)
drafts (id, batch_id, thread_id, body text, status text, idempotency_key text unique, sent_at, error, unique(batch_id, thread_id))
weekly_summaries (id, pastor_id null, week_of date, body_md text)
snoozes (person_id, pastor_id, until date, reason text)   -- "on vacation", "asked for space"
data_requests (id, person_id, kind text check (kind in ('view','delete')), requested_on date, completed_on date, handled_by uuid)
pastor_rest (id, pastor_id, weekday int null, starts_on date null, ends_on date null, note text)
onboarding_progress (pastor_id uuid pk, current_step int, steps jsonb, practice_mode bool default true, completed_at timestamptz)
invites (id, church_id, name, phone_e164, gender, role, code text, sent_at, accepted_at)
voice_profiles (pastor_id uuid pk, profile_md text, samples text[], updated_at timestamptz)
banned_phrases (id, phrase text, is_regex bool, scope text check (scope in ('all','batch','opener')))
draft_edits (id, pastor_id, original text, edited text, context text check (context in ('opener','batch')), created_at)
audit_log (id, actor text, action text, table_name text, row_id uuid, at timestamptz)   -- who viewed/changed sensitive rows
```

RLS on every table, per §4.

---

## 6. Security (now) and encryption (later)

**Now:**
- Supabase encryption at rest + TLS in transit (built in).
- RLS: sensitive tables readable only by `author_pastor` and pastors in `shared_with`.
- Each pastor's Claude connector token acts *as that pastor*, so Claude sees exactly what that pastor can see, nothing more.
- **App lock (changed 2026-12-10):** the app asks for fingerprint/face (or the phone PIN) when it opens and again after it has been away from the screen for a set time. Each pastor picks the time in Setup: *Immediately*, *5 min*, *15 min* (default) or *1 hour*. Before this change it locked on every background, which meant a fingerprint every time a pastor tapped Text, sent the message, and came back.
  - Unlocking the app also opens Prayer and the Care tab for that session (one prompt, not three). In *Immediately* mode they still ask every time, as before.
  - The timer uses the phone's uptime clock and boot count, so changing the phone's time or restarting it can't skip the lock. If Android closes the app in the background, the same window applies when it reopens.
  - Unchanged: screenshots and the recent-apps preview stay blocked (FLAG_SECURE); signing out wipes the phone copy; every sensitive read is still in `audit_log`.
  - Trade-off for the board: for up to the chosen time after use, someone holding an *unlocked* phone could open care notes without a fingerprint. The phone's own screen lock is the guard in that window. A pastor who wants the old behaviour picks *Immediately*.
- `audit_log` records every read/write of sensitive tables (who, when, via app or Claude).
- Supabase dashboard access: Roy only, with 2FA.

**Later (when the church grows or a third user is added):** move sensitive columns to on-device encryption (per-row data keys wrapped per pastor, keys in Android Keystore, recovery QR in church safe). Note: once encrypted, Claude can no longer read those fields, so decide then whether Claude's help with prayer/pressure points is worth more than the extra protection.

**Succession:** if a pastor leaves Freeway, their sensitive notes are deleted unless they explicitly share them with their successor first. Board-approved policy.

---

## 7. Sensitive-data rules

- Author-only unless shared (RLS).
- Never used in batch/holiday drafts. Never in a prefilled opener. May set a daily pick's *reason*, shown only to that pastor.
- Never exported, never sent to Muse or any third party. (The only thing Muse ever gets from us is the names-only people list below, pasted by the admin.)
- Without `notes_consent`, a person keeps only basics, family dates, conversation status, and promises.
- Consent script: *"I keep a few notes so I can pray for you and remember what matters to you. Is that okay?"* Logged with date and pastor.
- `do_not_text` and `snoozes` are always respected.
- Deletion request → all rows for that person deleted within 7 days, logged in `data_requests`.

---

## 8. Rhythm engine

Default `rhythm_days` (overridable per person):

| Situation | Days |
|---|---|
| First 6 weeks after `first_visit_on` | 7 |
| member / regular | 14 |
| edges | 30 |
| close | 14 (warmth, not frequency) |
| snoozed | paused until `until` |

**Moves to the top regardless of rhythm:**
- A text mentioned something hard (pinned, see §9 "Extra care")
- Promise due today or overdue
- Prayer check-back due
- Life event in the last 14 days with no contact since
- Birthday or anniversary (theirs, spouse's, kids') today or tomorrow
- Anniversary of a death in the family (from `relationships.deceased_on`)

---

**When someone doesn't reply**

Silence is normal. Most people mean to reply and forget. The rule is to **change the angle or the channel, never double-text the same thing.** The app never drafts "did you get my text?"

| Situation | What the app does |
|---|---|
| Routine check-in, no reply | Nothing next day. Person comes back up a little sooner than their rhythm (≈7 days instead of 14) with a **different** angle (different topic, or a photo/meme if that's the pastor's style). |
| Event invite, no reply | One follow-up max, 1–2 days before the event, short: "saving you a seat if you can make it". Then drop it. |
| Push / sermon-step ask, no reply | No text follow-up. Person shows in the close summary for an in-person mention on Sunday. |
| Prayer check-back or known hard season, no reply in 48h | Moves to **Call** on the next day's card ("Mark didn't reply about his dad — maybe call"). |
| `needs_care`, no reply in 24h | Pinned, Call first, and a prompt to involve someone close to them if appropriate. |
| **3 texts in a row with no reply** | Stops suggesting texts. Card switches to: "Try a different way: call, catch him Sunday, or a handwritten card." Adds him to the Sunday check-in list with a small marker. |
| Replies to calls/in person but not texts | After a few of these, the app suggests setting `preferred_channel = call` (or in_person). Future cards default to that. |
| Long silence across all channels (~60 days, not attending) | Surfaces in the Wednesday summary as "might be drifting," with the suggestion to ask someone who knows them well. |

**Best time to reach each person (learned)**

The app learns when each person actually responds and suggests the best window to text them.

- **Signals (timestamps only):** when their texts arrive (`contact_events` inbound), how fast they reply to the pastor's texts by hour and day sent, when they answer or return calls, and Sunday check-in times.
- **Model (simple, per person):** a 7×24 grid (day × hour) of *reply likelihood* and *reply speed*, weighted toward the last 90 days. Best window = the 1–2 slots with the highest chance of a reply within an hour.
- **Cold start:** until there are ~8 replies, use defaults: weekdays 7–8am, 12–1pm, 6–8pm; Saturday mid-morning; never Sunday before noon. If their `work` says shifts or nights, shift the defaults accordingly. Show "still learning."
- **Shown on the Person header:** "Best time: weekday evenings, about 6–8" (or "still learning"). Tap to see "Usually replies within 20 min on weekday evenings; slow on Monday mornings."
- **Used on the Today card:** if now is a poor time for that person, the card says "Best after 6pm" with a **Remind me then** button (a phone notification at that time with the draft ready). It never sends on its own.
- **Used in batches:** the send service orders and spaces each person's text into their best window within the batch's allowed hours (still 8:00–21:00, still throttled). A Christmas Eve batch might send across 8:30–11:30 with each person landing in their own best slot.
- **Used by Claude:** `get_person` includes `best_window`; "When should I text Richard?" gets a plain answer.
- **Accuracy depends on capture.** Inbound timing comes from the notification listener (sender + time, works with RCS on). Outbound timing comes only from in-app Text/Call taps and the call log. Texts a pastor sends straight from Google Messages are not seen, so the model is noisier than it would be with an SMS log reader. Accepted trade-off: RCS stays on.

```sql
contact_windows (
  person_id uuid pk,
  grid jsonb,                 -- 7x24 reply likelihood + median reply minutes
  best_window text,           -- "weekday 18:00-20:00"
  sample_size int,            -- replies observed
  updated_at timestamptz      -- recomputed nightly on Mac 2
)
```

**Making it clear in the moment**
- Every Today card that's shaped by a non-reply says so in plain words on the card, e.g.:
  - "No reply to last week's text. Try something different." (opener is a new topic)
  - "Three texts, no reply. Try calling or catch him Sunday." (Call button first, no Text opener)
  - "Didn't hear back about his dad. Maybe call."
- Long-press any card → "Why this suggestion?" shows the reason in one or two sentences.
- Claude follows the same rule in chat: if asked to draft a follow-up to someone who hasn't replied, it writes a new angle and says why.

Data: `people.preferred_channel text check (preferred_channel in ('text','call','in_person','email')) default 'text'`; `person_status` adds `unanswered_streak int` (consecutive outbound texts with no inbound). Never shown as a number; only used to change the suggestion.

---

## 8a. What the app learns (and how it shows it)

Everything learned is explained in plain words, never as a score, and can be viewed or reset per person ("What the app has learned about Richard" → reset any item). All learning runs nightly on Mac 2 from timestamps, taps, and pastor-entered data — never message content.

**About each person**
| Learns | From | Changes |
|---|---|---|
| Best time to reach them | reply timing (see §8) | Remind-me time, batch send slot |
| What gets them talking | which openers got replies, tagged by type (family, work, faith, interests, humor, invite, prayer) | Openers lean toward what lands: "Richard usually replies to family and football, rarely to event invites" |
| Their natural rhythm | how engagement changes when contacted weekly vs. every 2–3 weeks | Suggests a rhythm change ("Richard engages more with weekly check-ins — switch?") |
| Preferred channel | replies by text vs. call vs. in person | Card defaults to that channel |
| Their normal | their own usual reply speed, attendance, response rate | Gentle flag when they drift from **their own** baseline ("usually replies within an hour; last three took days") rather than a church-wide rule |
| Event fit | which kinds of events they attend vs. skip | Better invites, fewer misses |
| Household pattern | who in a couple usually replies | Couple-thread drafts address that person first |

**About the pastor (private to that pastor)**
| Learns | Changes |
|---|---|
| When you actually do your picks | Morning notification moves to that time |
| How many you complete | Daily count auto-adjusts (2–5) to what's sustainable |
| Who you keep skipping or snoozing | Asks once: "You've skipped Richard 4 times — snooze a month, hand him to someone, or keep him coming?" |
| Your drafting edits | Voice profile improves (§12a) |
| Your blind spots | **Monthly private note**: who tends to fall through (e.g. quieter men, newer people, people outside your groups), with 3–5 names to reach this month. No numbers, no grades. |

**About the church (aggregate, both pastors)**
| Learns | Changes |
|---|---|
| Prayer themes across the church this month (from request categories, no names or details) | Wednesday summary: "Lots of job stress and family health this month." Feeds sermon and prayer planning |
| Which opener styles and ask phrasings get replies | Better batch and push drafts |
| Which email subjects/stories get opened and clicked | Monday comms plan tells you what's working |
| Which push asks got responses | Suggestions for the next push |
| Which events convert guests to returning | Wednesday summary and invite priority |

**Data**
```sql
learned_traits (
  person_id uuid, trait text, value jsonb, explanation text,   -- explanation is the plain-words sentence shown
  sample_size int, updated_at timestamptz, reset_at timestamptz null,
  primary key (person_id, trait)
)
pastor_patterns (pastor_id uuid, trait text, value jsonb, explanation text, updated_at timestamptz, primary key (pastor_id, trait))
opener_outcomes (draft_or_pick_id uuid, person_id, pastor_id, opener_type text, sent_at, replied bool, reply_minutes int)
prayer_categories (prayer_request_id uuid pk, category text)   -- health, work, family, finances, faith, relationships, grief, other; used only in aggregate
```

**Guardrails**
- Nothing learned is ever shown as a number, rank, or grade (Care Level §8b and Connectedness ring §8c are the two deliberate exceptions).
- Learning never touches sensitive content beyond its category (prayer themes are counted by category only, never quoted).
- Any learned trait can be reset; reset traits relearn from that day forward.
- Suggestions that change something (rhythm, channel, pick count) are asked once, not applied silently.

---

## 8b. Care Level (1–10) and Paul / Timothy

### Care Level
A 1–10 number with a color and a plain label that tells staff **what this person needs from the church right now**. It's computed from the data the app already has, explains itself, and a pastor can override it.

**Bands**
| Level | Color | Label | What it means | Default action |
|---|---|---|---|---|
| **1–2** | 🔴 Red | **Needs care now** | Flagged `needs_care`, or a crisis/loss in the last 30 days with no recent conversation | Pastor calls within 24h |
| **3–4** | 🟠 Orange | **Needs outreach** | No real conversation in 2× their rhythm, replies stopped | Personal contact this week; try a call or in person |
| **5–6** | 🟡 Yellow | **Needs connection** | Attends, but no group, no serving, few relationships at church | Invite to a group or serve team; introduce to someone |
| **7–8** | 🟢 Light green | **Needs a next step** | Connected and engaged; ready to grow (no mentor yet, or path stage stalled 6+ months) | Offer a mentor (a Paul) or a next step |
| **9–10** | 🟢 Green | **Thriving — ready to pour out** | Connected, serving, growing, has a mentor or has been mentored | Ask them to mentor someone (be a Paul) or lead |

New guests show **"New — first 6 weeks"** in blue instead of a number until they've had 2 real conversations.

**How it's calculated (transparent)**
Starts at 6, then adjusts (each factor capped so no single thing dominates):
| Factor | Effect |
|---|---|
| Real conversation within rhythm | +1 · overdue by 2× rhythm: −2 |
| In a group | +1 |
| Serving | +1 |
| Has a Paul (mentor) | +1 |
| Is someone's Paul | +1 |
| Path stage moved forward in last 6 months | +1 |
| Replies stopped (unanswered streak ≥ 3) | −1 |
| Open hard life event / pressure point in last 30 days, no conversation since | −2 |
| `needs_care` flag | forces level 1–2 |
Clamped to 1–10. Recalculated nightly on Mac 2.

**Always explains itself**
- Tap the badge → "Why 4: no real conversation in 5 weeks · not in a group."
- Reasons list only shared-tier facts. A pressure point or prayer request can lower the level, but the reason shown to staff is only "going through something — Pastor Roy knows," never the detail.

**Override**
- Pastors (not staff) can override with a required one-line reason and an expiry date (default 30 days). Overridden badges show a small pin.

**Where it appears**
- Person header (badge + label).
- People list: color dot, filter by band ("show me everyone who needs connection").
- Wednesday summary: who moved into red/orange this week, who moved up to green.
- Staff view (new role `staff`): a read-only list by band with names, labels, reasons, and assigned pastor. No Care tab, no notes.
- Claude: `care_level(person)`, `list_by_care_level(band)`.

**Never**
- Shown to the person, mentioned in a text or email, exported, or used in batch drafts.
- Used for anything related to giving (there is no giving data).
- Called a "spiritual" rating. It's about how the church is caring for them.

```sql
care_levels (
  person_id uuid pk,
  level int check (level between 1 and 10) null,   -- null while "New"
  band text check (band in ('care_now','outreach','connection','next_step','thriving','new')),
  reasons text[],                                  -- shared-tier, plain words
  computed_at timestamptz,
  override_level int null, override_reason text null, override_by uuid null, override_until date null
)
care_level_history (person_id, level, band, at date)   -- for "moved into red this week"
```

### Paul / Timothy (mentoring)
Every person can have a **Paul** (someone mentoring them) and one or more **Timothys** (people they're mentoring). Optional **Barnabas** for a peer encourager.

```sql
mentorships (
  id uuid pk, church_id,
  mentor_id uuid fk -> people,      -- Paul
  mentee_id uuid fk -> people,      -- Timothy
  kind text check (kind in ('paul_timothy','barnabas')) default 'paul_timothy',
  started_on date, focus text,      -- "new believer", "marriage", "leadership", "recovery"
  rhythm text,                      -- "weekly coffee", "every other week"
  status text check (status in ('proposed','active','paused','completed')),
  last_met_on date,
  ended_on date, notes text
)
```
Rules: same gender by default; minors only with a parent-approved mentor and group settings (never one-on-one private texting by the mentor through this app).

**On the Person screen**
- A "Paul & Timothy" row: *Paul: Dave H. (since March, weekly coffee)* · *Timothys: Sam, Tyler.* Tap a name to jump to them.
- Missing a Paul and at Care Level 7–8 → prompt: "Ready for a mentor? Suggested Pauls: …"

**Matching (Claude suggests, pastor decides)**
- Paul candidates: Care Level 9–10, path stage contribute/lead, same gender, available (fewer than 2 active Timothys), life-stage or interest overlap, ideally already know each other (connections).
- Timothy candidates: Care Level 7–8 ("needs a next step"), new believers, recent baptisms, push responses asking for growth.
- `suggest_mentor(person)` returns 2–3 Pauls with one-line reasons.

**Keeping mentorships alive**
- If `last_met_on` is older than 2× the rhythm, the pastor gets a card to check in with the **Paul** ("How's it going with Sam?"), not the Timothy.
- Mentorships show in the Wednesday summary: new, stalled, completed.
- A completed mentorship moves the Timothy's path stage forward and can make them a Paul candidate later (multiplication, 2 Tim 2:2).

### Network view (how the church is being knit together)

A visual map of who's mentoring whom, and who's out of reach. Pastors and staff only.

**Layout**
- **Mentoring tree (default):** Paul → Timothy chains drawn top-down by generation. Pastors at the top, then their Timothys, then *their* Timothys. Shows multiplication at a glance (2 Tim 2:2: Paul → Timothy → faithful men → others).
- **Network (toggle):** force-directed graph adding groups, serve teams, and friendships/connections as lighter lines, so clusters become visible.
- **Out of reach (side panel / bottom sheet):** everyone not touched by the network, sorted by Care Level (lowest first).

**Nodes**
- Circle = person, colored by Care Level band; blue ring = new guest.
- Size = number of active Timothys (bigger = pouring into more people).
- Badges: ⭐ available Paul (9–10, under 2 Timothys) · ⏸ stalled mentorship · 🔒 minor (shown only within their family/teen thread context).
- Tap a node → mini card (name, Care Level, Paul, Timothys, groups) → open Person.

**Edges**
- Solid = active Paul→Timothy · dashed = proposed or stalled · dotted = Barnabas · thin grey (Network mode) = same group / serve team / friendship.

**"Out of reach" means any of:**
- No Paul, no group, no serve team, and ≤1 connection at church.
- Only connected to people who are themselves out of reach (an isolated cluster).
- No real conversation with any pastor or leader in 2× their rhythm.

**Filters**
Gender · Care Level band · path stage · group · "mentoring only" · "show out of reach only" · assigned pastor.

**Insights panel (plain words, no scores)**
- "Generations: Roy → Dave → Sam → Tyler (4 deep)."
- "Available Pauls: Dave H., Jim L., Mark P."
- "Out of reach: 14 people — 6 men, 8 women. Suggested first 3: …"
- "Isolated cluster: the Johnsons and the Reeds know each other but no one else."
- Each insight has an action: **Suggest a Paul**, **Introduce**, **Add to picks**.

**Where it lives**
- Android: **Network** tab (pastors/staff). Pan, pinch-zoom, tap. Built with a Compose canvas graph renderer; layout computed nightly on Mac 2 and cached so the phone just draws it.
- Claude: `network_overview()` returns generations, available Pauls, out-of-reach list, isolated clusters; Claude can also render the map as a chart in chat on request ("show me the mentoring tree").
- Wednesday summary: one line on change ("2 new mentorships, out of reach went from 16 to 14").

```sql
-- view: network_edges (from_person, to_person, kind, status)  -- union of mentorships, group co-membership, connections
-- view: out_of_reach (person_id, reasons text[], care_level)
network_layout_cache (id, mode text, computed_at timestamptz, layout jsonb)   -- node positions for the phone
```

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `network_overview()` | generations, available Pauls, out-of-reach, isolated clusters |
| `care_level(person)` / `list_by_care_level(band)` | level, band, reasons |
| `override_care_level(person, level, reason, until)` | pastors only |
| `get_mentorships(person)` | their Paul, Timothys, Barnabas |
| `suggest_mentor(person)` / `suggest_timothys(person)` | matches with reasons |
| `start_mentorship` / `log_mentor_meeting` / `end_mentorship` | lifecycle |

---

## 8c. Connectedness rings (Core / Connected / Fringe)

A **second, separate** rating from Care Level. Care Level answers *"what does this person need from us right now?"* The ring answers *"how woven into the life of the church are they?"* Someone can be Core and red (a deeply involved elder whose wife just died), or Fringe and green-ish (a new, happy attender with no group yet). Showing both side by side is the point.

**Rings**
| Ring | Color | Meaning |
|---|---|---|
| **Core** | Deep purple | Here most Sundays, in a group and/or serving, shows up to events, and staff would call them "family" |
| **Connected** | Teal | Here regularly, has some ties (a group, a team, or a few friends), but not carrying weight |
| **Fringe** | Grey | Attends sometimes, few or no ties, rarely at events |
| **New** | Blue ring | First 6 weeks after `first_visit_on`; not rated yet |

**Inputs (each scored Fringe 0 · Connected 1 · Core 2)**
| Input | Fringe | Connected | Core | Source |
|---|---|---|---|---|
| How often they come | Every few months / holidays / not in a year+ | Monthly | Weekly or 2–3× a month | Set on the profile by pastors from what they know (Roy, 2026-12-10: nobody marks attendance each Sunday). If not set, it's left out of the score. A kid's check-in never counts for or against a parent. |
| Groups and serving | neither | one | both, or leads one | `group_members`, `groups.kind` |
| Events, last 90 days (non-Sunday) | 0 | 1 | ≥2 | event attendance/registrations (§10a) |
| Staff vibe | latest median vibe from staff/pastors in last 90 days | | | `vibe_checks` |

Sum 0–8 → **0–2 Fringe · 3–5 Connected · 6–8 Core.** If an input has no data (e.g. attendance isn't tracked for that person), it's dropped and the cut-offs rescale. **Vibe can move the result by at most one ring**, so one staff member's gut can't override what the data shows, and a disagreement is surfaced, not hidden: "Data says Connected · staff vibe says Fringe."

Recalculated nightly on Mac 2. History kept for movement.

**Staff vibe check-in**
- Once a month (staff choose the day), each pastor/staff member gets one notification: "Vibe check: 10 people." Swipe cards: photo + name → tap **Core / Connected / Fringe / Don't know**. About 2 minutes.
- The 10 are chosen to cover everyone over a quarter, weighted toward people whose data and last vibe disagree, and people the staff member actually knows (shared groups/teams).
- No free-text field. A vibe is a tap, not a note. Notes go in the person's timeline the normal way.
- Individual vibes are visible only to the person who entered them; everyone else sees the median and how many staff weighed in ("2 staff say Connected").

**Always explains itself**
- Tap the ring → "Connected: comes monthly (staff know) · on the parking team · no events since August · 2 staff say Connected."
- Reasons use shared-tier facts only. Never prayer, pressure points, or private notes.

**Override**
- Pastors can override with a one-line reason and an expiry (default 90 days). Pinned badge, same as Care Level.

**Rings dashboard (pastors and staff)**
- Three concentric rings; each person is a dot (colored by Care Level band, so both ratings read at once). Tap a dot → mini card → open Person.
- Ring sizes are shown as counts (pastors/staff only; same rule as the board snapshot).
- **Moving out:** who dropped a ring in the last 30 days, with reasons. One action each: **Add to picks**, **Invite to a group/event**, **Ask someone close to them**.
- **Moving in:** who moved inward. Action: **Celebrate** (opens a text draft about the *thing*, e.g. joining the team; never mentions the ring).
- **Disagreements:** data and vibe more than one ring apart.
- Filters: assigned pastor · gender · group/team · Care Level band · age bracket (adults only by default).
- Network view (above) gets a toggle: color nodes by **Care Level** or by **Ring**.

**Never**
- Shown to the person, put in any text, email, export, or batch draft, or mentioned in a push.
- Used as a reason to withhold care or leadership from anyone. It's a map for where to send love, not a rank.
- Shown to leaders or care volunteers.

```sql
connectedness (
  person_id uuid pk,
  ring text check (ring in ('core','connected','fringe','new')),
  score int check (score between 0 and 8) null,   -- internal only, never displayed
  reasons text[],                                 -- shared-tier, plain words
  data_ring text, vibe_ring text,                 -- for "data says / vibe says"
  computed_at timestamptz,
  override_ring text null, override_reason text null, override_by uuid null, override_until date null
)
connectedness_history (person_id, ring, at date)
vibe_checks (
  id uuid pk, church_id, person_id uuid fk, staff_id uuid fk -> pastors,
  ring text check (ring in ('core','connected','fringe','unknown')),
  checked_on date
)   -- RLS: insert by pastors/staff; select own rows only; medians served via a security-definer view
```

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `connectedness(person)` | ring, reasons, data vs. vibe |
| `list_by_ring(ring)` / `ring_movement(days)` | lists and movement |
| `override_ring(person, ring, reason, until)` | pastors only |

Claude never writes vibe checks. A vibe is a human tap.

---

## 9. Android app

### Screens for everyone
1. **Today (home)**
   - *Needs extra care:* people flagged Needs care, and people whose text mentioned something hard, with the topic. **Handled ✓** clears the text's flag.
   - *This week:* everyone not reached yet. Each: photo, name, one-line reason, suggested opener, **Text** / **Call**, swipe to skip or snooze.
   - Tap Text → logs `contact_events` → opens Google Messages to the right thread with the opener prefilled. Tap Call → logs and dials.
   - **The whole list, all week** (Roy, 2026-12-22/23): Monday lists every person in the pastor's care pool, due or not. Each later day lists whoever is left. Text, call, skip, snooze, **Talked ✓** (texted or talked outside the app), or any other logged contact takes someone off until next Monday; something newly due (promise, prayer check-back, birthday, life event) can bring them back, never the day after. A rest day means no list. Days follow the church's time zone.
   - **Sort my list** (shortcut on Today while anyone is unsorted): a swipe deck of everyone who could be the pastor's, including people with no gender in PCO, who the import never assigned. Right = my list, left = not mine, plus Under 16, Woman and Archive. Undo restores the row exactly. PCO never re-assigns someone the pastor decided on. "Take off my list / Put on my list" is also under Adjust and on the profile.
   - **Adjust** on every card: the profile sliders, plus, for someone with no birthday on file, one tap for **Under 16** (no age needed) or a rough age ("about 4"). The same control is on the profile, under the name. Under 16 comes off the list. Either one counts for every age rule, is never shown or used as a birthday, and gives way to a real one from PCO or the profile.
   - **Swipe left on any person's card** (list, milestone, leader check-in) = off my list, with Undo and Archive in a bar at the top. Milestones show only for people in the care pool, and archived people show on no card (Roy, 2026-12-23: "I don't even know who he is").
   - Nothing else on this screen.
2. **Quick note** (bottom-center button + home-screen widget)
   - Pick a person (or it's prefilled from the card you just tapped) → one text box → type or use the keyboard's voice-to-text → Save. Lands as a timeline note.
   - Structuring that note into prayer/promises/work/etc. happens through Claude: "Claude, file today's notes" (see §11), or by tapping a section and editing directly.
   - Works offline; syncs later.
   - Alternative input: skip the app and tell Claude in chat ("Talked to Mark…") — Claude writes it through the connector.
3. **People** — search, filter chips (mine / overdue / guests / by group). No counts or scores shown.
4. **Person**
   - Header: photo, name, household, phone buttons, path stage + next step.
   - **Where they're at** (under name + photo, foldable): sliders for Connectedness ring (9 stops, three per ring: Fringe −/Fringe/Fringe +, Connected −/Connected/Connected +, Core −/Core/Core +; the ring is still the rating, the stop is stored as `connectedness.override_position`), Care Level (1–10), how often they come, and path stage. Drag by feel, saves on release. A ring/Care Level slide is a pastor override: default reason "Pastor's read" plus one-tap reason chips, "Reset to auto", audit-logged. Still only the two ratings (§8b, §8c).
   - **Timeline** (default tab): everything in date order.
   - **About**: Family · Work · Goals · Dreams · Bible · Gifts · Interests · Groups · Connections.
   - **Care** (behind the app lock, §6; its own biometric tap in *Immediately* mode): Prayer · Pressure points · Private notes · Share toggles.
   - **Promises**.
5. **Prayer** — open requests by check-back date; Answered → "How did God provide?" → testimony permission. Also an *Answered* tab to scroll back through.
6. **Promises** — open, by due date. One tap to mark done.

### Admin screens (Roy)
7. **Batches** — create from occasion (Christmas Eve, Easter, custom) → Claude drafts → swipe review → Send (confirm count + first 3) → foreground service, pause/cancel, progress.
8. **People admin** — assignments, rhythms, threads, status changes, merge duplicates.
9. **PCO sync** — last sync time, conflicts to review.
10. **Data requests** — view/delete requests and their status.
11. **Settings** — quiet hours, batch limits, pick count, summary day.

### Background on the phone
- **RCS stays on.** There is no SMS log reader (it can't see RCS chats, and turning RCS off costs the pastors read receipts, typing, and group chats).
- **Outgoing** contacts are logged when the pastor taps **Text** or **Call** in the app (`tap_to_text`, `tap_to_call`), plus the call log reader for calls.
- **Incoming** contacts are logged by the notification listener on Google Messages (sender + time, plus the extra-care check below; the text is never kept). Works for SMS and RCS, one-to-one and group chats (in a group, the sender of the newest message gets the log; pastors and staff in the chat are skipped). Only texts that post a notification while notification access is on: a text that arrives while that chat is open on screen posts none and isn't logged.
- **Not captured:** texts the pastor sends from Google Messages without going through the app. Known gap, accepted.
- **A reply is not a to-do** (Roy, 2026-12-23): the app is for making contact, and the pastor runs the conversation in Messages. Someone who texts back within a week of the pastor's contact is done for the week. No "waiting on you" card, nudge, or summary line. An incoming text that doesn't follow the pastor's own contact (a group chat "lol") doesn't take anyone off the list.
- **Extra care:** the notification listener checks each incoming text on the phone against fixed word lists (`CareWords.kt`, no AI) for six topics: not safe, death or grief, hospital or health scare, pain/injury/sick, hard time, prayer request. A match stores only person + topic + time in `care_flags`: author-only, reads audited, no staff or other pastor access, no effect on Care Level or rings. It pins the person on that pastor's Today, whoever they're assigned to (16+), with "Call" first. **Handled ✓** clears it; the same topic then stays quiet for 3 days (except not safe), and the row is deleted on the first clear after 7 days. Reactions that quote the pastor's text are ignored. It misses: texts read while that chat is open on screen, texts the pastor sends, photos and voice messages, anything worded another way, and people not in Freeway Care.
- Share target: share a conversation → logs a contact.
- Offline-first: Room DB, sync via WorkManager.
- Biometric on open and after the chosen time away (§6); Care tab and Prayer follow the app lock.

### Notifications (few, on purpose)
- **7:00** — "Today: Mark, Dave, Jim" (one notification, tap opens Today).
- **Promise due today** — once.
- Nothing else. No badges with numbers.

---

## 10. Integrations

| System | Direction | What |
|---|---|---|
| **PCO People** | PCO → app, nightly | People, households, phones, emails, birthdays, anniversaries, photos, membership status. App never writes sensitive data to PCO. |
| **PCO Groups** | PCO → app | Groups, members, leaders → `groups`, `connections (small_group)` |
| **PCO Check-Ins / Services** | PCO → app | Attendance (if Freeway uses it) |
| **Church calendar (iCal) + PCO Registrations/Services** | → app, every 6 hrs | Events, signups, attendance, series → personal invitations (§10a) |
| **PCO Workflows** | app → PCO (optional) | Create a PCO workflow card when a guest hits 6 weeks without connection, so staff see it in PCO too |
| **Block Scheduling board** | via Claude | Claude reads Freeway Care and writes to the board through both connectors (e.g. today's 3, promise due dates). No app-to-board code needed. |
| **Google Calendar** | Calendar → app | Meetings with a person's name/email auto-log an `in_person` contact after the event |
| **Claude** | MCP (§11) | Picks, parsing, drafting, search, summaries |
| **Muse (Meta)** | Muse → app, write-only | `add_signal` → `life_events` (who + type + date + link + optionally ONE photo from the post). No post text, no DMs. Approval on in Muse. Photos (Roy, 2026-12-10): copied into the private `signal-photos` bucket (no public URL), visible to pastoral staff only, deleted when the signal is dismissed or the person/life event is deleted. Never exported or sent anywhere. |
| **Church texting service** (Twilio, separate project) | shared `people` table | Broadcast opt-ins and replies appear on the timeline as church-channel events |

---

## 10a. Church calendar → personal invitations

The app knows what's happening at Freeway and turns the right events into **personal invitations** for the right people. Not announcements: invitations from a pastor who knows them.

**Source (whichever Freeway uses; both supported)**
- **Public calendar feed (iCal URL)** — works with PCO Calendar, Google Calendar, or the website calendar. Synced every 6 hours.
- **PCO Registrations** — who signed up / attended, so the app knows who's already in.
- **PCO Services** (optional) — sermon series name and dates, so openers can reference "this series."

**Data**
```sql
church_events (
  id uuid pk, church_id, source text, source_id text unique,
  title text, starts_at timestamptz, ends_at timestamptz, location text,
  audience text[],          -- tagged by admin or Claude: men, women, couples, parents_kids_under_12, youth, everyone, guests, serving
  kind text check (kind in ('gathering','group','class','serve','outreach','special_service','social')),
  signup_url text,
  invite_priority int default 0,   -- admin can boost an event ("push Marriage Night")
  updated_at
)
event_registrations (event_id, person_id, status text check (status in ('registered','attended','no_show')))
event_invites (event_id, person_id, pastor_id, invited_at, via text check (via in ('pick','batch','manual')))
```

**How it shows up**
1. **Daily picks get an event angle when it fits.** If someone on today's list matches an upcoming event (next 3–14 days), their card says why ("Men's breakfast Sat — he hasn't been to one") and the opener can be an invite in the pastor's voice: "you coming saturday morning? save you a seat"
2. **Event-driven picks.** Admin boosts an event → over the 10 days before it, Claude works the best-fit people into daily picks (no more than 1 extra per day per pastor).
3. **Event batches.** For big moments (Christmas Eve, Easter, Marriage Night), "Create batch from event" → Claude drafts personal invites for the matching audience → same review/send flow.
4. **Follow-up after.** Attended → next-day pick: "how'd you like it?" Registered but no-show → gentle "missed you, everything ok?" a few days later.
5. **Next step match.** If a person's `next_step` or gifts match an event (serve team night, membership class, Flight School), they're prioritized for that invite.

**Matching rules (Claude)**
- Audience fit first (gender, life stage, kids' ages, path stage, groups).
- Skip anyone already registered.
- **Max one event mention per person per week.** The goal is a conversation, not a flyer.
- Never invite someone flagged `needs_care` to an event as the opener; care comes first.
- New guests: only invite to low-barrier events (Sunday, socials) in their first 6 weeks.

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `list_events(range)` | upcoming events with audience and who's registered |
| `who_should_I_invite(event)` | best-fit people not yet registered, with reasons |
| `tag_event(event, audience, kind)` | Claude or admin tags new events |
| `boost_event(event, level)` | admin pushes an event into picks |
| `create_batch_from_event(event)` | personal invite drafts for the audience |

Ask Claude: "Who should I personally invite to the men's breakfast?" → list with reasons → "draft them" → batch.

---

## 10b. Pushes (church-wide campaigns)

A **push** is a season with one ask of every person: a discipleship push → "take the assessment"; Breakthrough Month → "what's your breakthrough prayer?" The app turns the push into personal conversations, tracks each person's response, and brings the results back into their profile, so the push becomes ongoing care instead of a one-time announcement.

**Anatomy of a push** (examples only — pushes are generic and defined per season)
| Field | Example: discipleship push | Example: Breakthrough Month |
|---|---|---|
| Name + dates | e.g. a fall discipleship series | e.g. Breakthrough Month, January |
| Audience | adults 18+ | everyone 16+ (teens via teen+parent thread) |
| The ask | Take the pre-mentoring assessment | Share your breakthrough prayer |
| Response type | `assessment` (link + results) | `prayer` (becomes a prayer request) |
| Where answers land | path stage, next step, gifts, goals | `prayer_requests` tagged with the push, check-back weekly |
| Follow-up | results conversation → mentoring match | weekly check-in during month; monthly after |
| Close | who completed, who got a mentor | answered prayers + testimony-ok stories |

**Data**
```sql
pushes (
  id uuid pk, church_id, name text, starts_on date, ends_on date,
  audience text[], ask text,                    -- in plain words
  kind text check (kind in ('season','sermon_step')) default 'season',
  response_kind text check (response_kind in ('assessment','prayer','commitment','signup','reflection')),
  response_url text,                            -- assessment link / form
  sermon_series text,                           -- ties to the Sunday series
  followup_rule jsonb,                          -- e.g. {"after_response_days":3,"then_every_days":7}
  status text check (status in ('planning','live','closing','closed')),
  priority int default 0
)
push_participation (
  push_id, person_id, pastor_id,
  status text check (status in ('not_asked','asked','responded','followed_up','completed','declined')),
  asked_at, responded_at, completed_at,
  response_ref uuid,                            -- -> prayer_requests.id, assessment_results.id, etc.
  primary key (push_id, person_id)
)
assessment_results (
  id, person_id, push_id, taken_on date,
  scores jsonb, summary text,                   -- imported from the assessment tool
  suggested_path_stage text, suggested_next_step text
)
```
`prayer_requests` gets `push_id uuid null` so Breakthrough prayers stay linked to the month.


**Built-in response page (no outside tools required)**
- Each push can generate a simple mobile page hosted by the Edge Function: `/{church}/push/{slug}` with the push's questions (short text, multiple choice, 1–5 sliders, or a prayer box).
- Each person gets a personal link in their invite text (signed token), so responses land on the right person with no login.
- Outside tools still work: any form or assessment can post results to `record_push_response` (webhook) or be CSV-imported.

**How a push runs through normal daily operation**

1. **Launch (Sunday)** — stage ask + QR/keyword. Admin taps "Launch push" → personal batch to everyone in the audience, drafted in each pastor's voice with the ask as a question ("what's one thing you're believing God for this year?"). Status → `asked`.
2. **Daily picks get a push angle.** Anyone `asked` but not `responded` can be surfaced with the push as the reason. Rules:
   - Max **one push mention per person per week** (shared cap with event invites).
   - Never more than 1 of the 3 daily picks is push-driven; regular care still comes first.
   - `needs_care` people are never pushed.
3. **Responses flow in automatically.**
   - Breakthrough prayer: they reply by text → pastor tells Claude or adds a quick note → Claude files it as a prayer request with `push_id`, outcome, weekly check-back. Status → `responded`.
   - Assessment/survey: results come in from the built-in response page (or an outside tool via webhook/CSV) → `assessment_results` → Claude suggests path stage + next step for the pastor to confirm. Status → `responded`.
4. **Follow-up is built in.** Check-backs follow `followup_rule`: Breakthrough = weekly during January, monthly after. Discipleship push = results conversation within 3 days, then next-step match.
5. **Close (last Sunday).** Claude writes a push summary for the pastors: participation, answered prayers, testimony-ok stories, people who never responded (for gentle personal follow-up, not a batch). Optional wrap-up batch: "how have you seen God move on that this month?"
6. **It keeps living afterward.** Breakthrough prayers stay open prayer requests until answered; assessment results stay in the profile and keep driving next steps. Next January, the app can ask: "last year you were praying for X — how's that now?"

**Sermon next-step follow-up (a one-week push)**
For when Sunday ended with a specific next step and you want every person to have a real conversation about it.

- **Trigger:** after the Sunday check-in, the app asks "Was there a next step today worth following up?" → pastor types it in one line ("choose one step of generosity", "read John this week", "reach out to one person"). Or tell Claude.
- **Audience:** defaults to people who were there (check-ins + Sunday check-in taps). Optional second version for people who missed ("we talked about X Sunday, want the 2-minute version?").
- **Monday morning:** Claude drafts a personal batch in each pastor's voice, a question, not a reminder: "hey what next step did you land on from sunday?" Varied per §12a. Pastor reviews and sends.
- **Replies:** pastor tells Claude or adds a quick note → filed as a **commitment** on the person (what they chose, date) with a check-back in 14–21 days: "how's that going?"
- **Close (end of week):** Claude lists who responded and who chose what (for the pastor only), plus stories worth asking to share.
- Uses the push machinery (`response_kind = 'commitment'`, `push.kind = 'sermon_step'`) with a 7-day window. Doesn't count against the one-live-push limit; does count against the one-mention-per-week cap.

**Money topics (giving, generosity, debt)**
- The no-giving-data rule still holds. For these Sundays, the follow-up asks about the step in general terms ("what stood out to you Sunday?" / "what step are you taking?") and the app **does not record amounts, whether someone gave, or financial details**. Commitments on money topics are stored only as `kind = 'generosity'` with no text unless the person volunteers a non-financial detail.
- Default for money Sundays: send only to people the pastor marks `close` or `regular`, not to newer people or guests, where a personal text about giving can read as pressure.

**Planning a push (admin, with Claude)**
- "Claude, set up Breakthrough Month for January" → Claude proposes the ask, audience, launch batch, follow-up rule, and close plan → admin confirms → push is `planning` until launch Sunday.
- One push live at a time (recommended). Two allowed if audiences don't overlap.

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `create_push` / `update_push` / `launch_push` / `close_push` | lifecycle |
| `push_status(push)` | participation by status (names, no percentages shown in app) |
| `record_push_response(push, person, kind, payload)` | files the response to the right table |
| `import_assessment_results(push, rows)` | bulk import from the assessment tool |
| `push_summary(push)` | close-out report + testimony candidates |

Ask Claude: "Who hasn't shared a breakthrough prayer yet that I'm close with?" or "Draft follow-ups for everyone whose results came in this week."

---

## 10c. Whole-church communication rhythm (stage · email · texts)

Video, social, and outreach live outside this app. This section covers how the app coordinates what the **congregation** hears.

**Every channel has one job**
| Channel | Job | Never |
|---|---|---|
| **Stage (Sunday)** | Vision + **one** thing. Points to "you'll get a text" or "it's in the app." | A list of announcements |
| **Weekly email (Thursday)** | A pastoral note (story, what God's doing, answered prayer) + **one** next step + calendar link | An event list as the main content |
| **Church text number** (separate service) | Short, timely, action: day-of reminders, "reply YES" | Pastoral content |
| **Personal texts (this app)** | Relationship. Invitations from someone who knows you. | Announcements |
| **Public calendar** | Where every event lives. Everything else links to it. | Being promoted by itself |

**The monthly big message**
- Each month has one big message (usually tied to a push or the sermon series). Every channel carries it for four weeks. Everything else gets a calendar link, not airtime.
- Stored as `comms_months (month, big_message, push_id, series)`.

**The weekly loop (what the app produces)**
| When | What the app does | Who acts |
|---|---|---|
| **Monday** (Mac 2, 6:00) | Claude builds the **week's comms plan**: this week's big-message angle, the one stage item for Sunday, the email theme, which events need personal invites, any church-wide text | Roy reviews on phone (2 min) |
| **Tuesday** | Claude drafts the **Thursday email** in Roy's voice: 150–250 words, one story (from answered prayers/testimony-ok, a recent life event, or the series), one next step, calendar link | Roy edits, pastes into PCO People email, schedules for Thursday |
| **Wed staff meeting** | Wednesday summary (§12) + the comms plan, so staff all say the same one thing | Staff |
| **Thu–Sat** | Personal invites for this week's priority event flow through daily picks (§10a caps apply) | Roy/Elissa |
| **Saturday** | Claude drafts the **stage line** for Sunday: one sentence + one action ("If you want to be part of Breakthrough Month, you'll get a text from me this week — just reply") | Roy |
| **Sunday** | Sunday check-in (§13a) | Roy/Elissa |

**Coordination rules (so people don't get hit three times)**
- The same person never gets a church broadcast text and a personal invite about the same thing within 48 hours. Personal wins; they're removed from the broadcast.
- Email never repeats the full event list; it links the calendar.
- Stage mentions at most one item. If it's not the big message, it's only on stage if it's this Sunday or needs action this week.
- Testimonies in email or from stage only with `testimony_ok = true`.

**Email specifics**
- Sent from PCO People to a PCO list (no Mailchimp). The app drafts; Roy sends from PCO.
- Subject line = the one specific thing ("What 40 of you are praying for this month"), not "Freeway Weekly."
- Track opens/clicks from PCO monthly; Claude compares story-led vs. event-led weeks and tells Roy what's working (privately, in the Monday plan).

**Data**
```sql
comms_months (id, church_id, month date, big_message text, push_id uuid null, series text)
comms_weeks (
  id, church_id, week_of date,
  big_message_angle text, stage_line text,
  email_subject text, email_body_md text, email_status text check (email_status in ('draft','approved','sent')),
  broadcast_text text null, priority_event_id uuid null,
  notes text
)
```

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `get_comms_week(week)` / `plan_comms_week(week)` | build or read the weekly plan |
| `draft_email(week)` | Thursday email draft in pastor's voice |
| `draft_stage_line(week)` | Sunday one-liner |
| `set_big_message(month, message, push)` | monthly focus |
| `testimony_candidates(range)` | answered prayers / stories marked shareable |

---

## 10d. Wider care: the pastor, the church, the leaders

### 1. Care for the pastor ("My circle")
- Each pastor has a private **My circle**: accountability partner, mentors, pastor friends, a counselor if they choose. Same rhythm engine, same Today cards, same quick notes. Only that pastor can see it.
- Also tracks the pastor's own rhythms they choose to add (day off kept, retreat days, date night), shown as gentle Today cards, never as streaks.
- The pastor's own Paul and Barnabas appear in the Network view at the top of their tree.
- Monthly private prompt: "When did someone last ask how *you're* doing?" If it's been 30+ days, the next Today card is someone from My circle.

### 2. The church caring (care tasks for members)
- A pastor can turn any need into a **care task**: meal train, hospital visit, ride, help moving, yard work, a card, a phone call.
- Tasks go to **care volunteers** (members marked willing, with gifts/skills) by a personal text: "Could you take a meal to the Hendersons Thursday? Reply YES." Replies are logged; the pastor sees who said yes.
- Meal trains: date slots, dietary notes (only what the family shares), auto-reminders to volunteers the day before.
- Volunteers see only the task (who, what, when, address if needed), never the Care tab, Care Level, or notes.
- Completed tasks appear on the recipient's timeline ("Meals from 4 families after surgery") and count as care for their Care Level.

### 3. Prayer team
- A small trusted **prayer team** (members, not app users) receives requests by text or a weekly email digest.
- Sharing requires the person's permission each time; the pastor picks **Name + request**, **First name only**, or **Anonymous**.
- When a request is answered, the team gets the praise report (same privacy level).
- Prayer team members receive nothing else from the app.

### 4. Meetings (logged, not booked)
- The pastor schedules meetings personally. **The app never sends booking links.**
- A **meeting** is logged on the person: type (coffee, at the church, home visit, meal, hospital, other), place (optional), date, and a quick note after.
- Logging is one tap from the Person screen or Today card ("Met with him"), or tell Claude ("met Mark for coffee this morning").
- If the pastor puts the meeting on Google Calendar with the person's name, the app picks it up and logs it automatically after it ends, then asks one question: "How'd coffee with Mark go?" → quick note. Optional; nothing breaks without it.
- Person header shows **Last met: Nov 18, coffee**. Timeline shows every meeting.
- A planned meeting (on the calendar) counts as upcoming contact, so the app won't suggest texting that person in the days before.

### 5. Spiritual milestones
- New dates on people: `salvation_on`, `baptized_on`, `joined_on`, `first_visit_on`, `first_served_on`, `mentorship_started_on`.
- Anniversaries surface like birthdays: "A year ago today Sam got baptized." Opener suggestion in the pastor's voice.
- Optional yearly "Freeway anniversary" note for everyone.

### 6. Family ministry mode (kids and youth pastors)

**Philosophy:** the kids/youth pastor disciples children by helping **parents** lead them. The pastor's relationships and texts are with **parents**; each child is tracked *through* their parents.

**Who uses it:** users with role `children_pastor` or `youth_pastor`. Same app, different home screen.

**What they see**
| Data | Kids/youth pastor |
|---|---|
| Parents in families with kids in their age range | ✓ names, phones, household, kids |
| Each child: name, age, grade, birthday, check-in attendance, milestones (salvation, baptism, first serve), what they're learning | ✓ |
| Their own notes and prayer for each family/child | ✓ private to them |
| Parent's **Care Level color + label** (set by Roy/Elissa's system) | ✓ color and label only, plus "Pastor Roy/Elissa is aware" if it's red/orange |
| Parent's Care Level reasons, Care tab, prayer, pressure points, private notes, adult timeline | ✗ hidden |
| Anything about adults without kids in their range | ✗ hidden |

**Rules**
- **No direct texts to children.** All texts go to a parent (or a teen + parent thread for 16–17, per §2.7).
- A family whose parent is red ("Needs care now") or orange shows a banner: "Pastor Roy/Elissa is caring for this family right now — check with them before reaching out." Their cards default to gentle, non-ministry openers.
- Kids are never given a Care Level.

**Home screen (Today for families)**
- Up to 3 **families** a day, chosen by the rhythm the pastor picked at setup.
- Each card: parent name(s), kids' names and ages, one-line reason, and an opener aimed at helping the parent lead: "how's Tyler doing with the memory verse this week?" / "Ella got baptized a year ago today — want an idea to celebrate it at home?"
- Tap Text → opens Messages to the parent (or both parents in a couple thread).

**Parent cue (weekly)**
- Each week the kids/youth pastor enters (or tells Claude) what kids learned Sunday: the story, the big idea, one question.
- Claude turns it into a **parent cue**: a short, varied text per family in the pastor's voice with one dinner-table question and the child's name in it. Goes through the normal batch review → send flow, and replies are logged as conversations.
- Optional: the same cue appears in the weekly church email's family line.

**Child profile (lives under the family)**
- Grade, school (optional), birthday, allergies/medical notes **only if PCO Check-Ins already holds them and the user has permission there** (read-only pass-through; never stored separately).
- Milestones: first visit, salvation, baptism, first serve, moving up a class, moving to youth.
- What they're working on (memory verse, a habit, a question they asked).
- Notes from the kids/youth pastor (private to them; can share with Roy/Elissa).
- At 12/13 (configurable), a "moving to youth" handoff: children's pastor → youth pastor, with a note.

**Contact rhythm chosen at setup**
- During orientation: **"How often do you want to connect with each family?"** → Once a week · Once every 2 weeks · Once a month.
- Sets the default rhythm for all their families. Can be changed per family later, and the setting can be revisited from Settings.
- The app sizes the daily list to fit: e.g. 40 families on every-2-weeks ≈ 3 a day.

**Learning (same as §8a, scoped to families)**
- Best time to text each parent, what gets parents talking, which parent replies.
- Drift from a family's normal (attendance, replies) → gentle flag, plus a note to Roy/Elissa only if it crosses into orange.

**Claude connector (scoped to their families only)**
| Tool | Purpose |
|---|---|
| `get_family(name)` | parents, kids, milestones, their notes, parent Care Level color/label |
| `today_families()` | today's family picks |
| `log_family_contact` / `add_child_note` / `add_child_milestone` | |
| `create_parent_cue(week, lesson)` | drafts the weekly parent texts |
| `handoff_to_youth(child, note)` / `flag_for_pastor(family, reason)` | handoffs up and across |

### 7. Leader care
- Staff, group leaders, serve team leads, Pauls, and care volunteers are tagged **leaders** in the data.
- Leaders get their own rhythm (default 14 days) with a focus on *them*, not their ministry: openers like "how are *you* doing with everything?"
- Burnout signals (learned, private to pastors): serving every week for 8+ weeks with no break, two or more roles, slower replies than their normal, skipped their own group. → Wednesday summary: "Might be carrying a lot: …" with a suggestion (thank-you, a week off, share the load).
- Yearly **leader thank-you** batch (December) drafted in the pastor's voice.

### 8. Board snapshot (monthly, no names)
- One page generated on the 1st, for the board meeting:
  - People connected to a group or team; people with a Paul; active mentorships; mentoring generations.
  - Real conversations this month (pastors + leaders), care tasks completed, meal trains run.
  - Prayers answered (count), testimonies shared with permission.
  - New guests and how many reached 6 weeks connected.
  - Out-of-reach count and the change from last month.
- Counts only, no names, no individual Care Levels. Exported as a doc for the board packet.
- Same data, pastor-only version with names lives in the Wednesday summary.

```sql
pastor_circle (id, pastor_id, name text, phone_e164 text, role text, rhythm_days int, notes text)   -- private to pastor
care_volunteers (person_id uuid pk, willing_for text[], max_per_month int, active bool)
care_tasks (
  id uuid pk, church_id, for_person_id uuid, kind text,          -- meal, visit, ride, moving, yard, card, call, other
  details text, due_on date, address text null,
  assigned_to uuid null, status text check (status in ('open','asked','accepted','done','cancelled')),
  created_by uuid, completed_on date
)
meal_trains (id, for_person_id, starts_on date, ends_on date, notes text)
meal_train_slots (meal_train_id, slot_date date, volunteer_id uuid null, status text)
prayer_team_members (person_id uuid pk, active bool, delivery text check (delivery in ('text','email')))
prayer_shares (prayer_request_id uuid, privacy text check (privacy in ('name','first_name','anonymous')), consent_at timestamptz, shared_at timestamptz)
meetings (id uuid pk, person_id uuid, pastor_id uuid, kind text check (kind in ('coffee','church','home_visit','meal','hospital','other')), place text null, met_on date, planned_for timestamptz null, calendar_event_id text null, note_id uuid null)
board_snapshots (id, church_id, month date, body_md text, created_at)
children (id uuid pk, church_id, household_id uuid, first_name text, last_name text, birthdate date, grade text, pco_id text, school text null, salvation_on date, baptized_on date, first_visit_on date, moved_to_youth_on date)
child_notes (id, child_id, author_pastor, body text, shared_with uuid[], created_at)
child_milestones (id, child_id, kind text, on_date date, note text)
parent_cues (id, church_id, week_of date, age_range text, lesson text, big_idea text, question text, batch_id uuid null)
family_rhythm (pastor_id uuid, household_id uuid, rhythm_days int, primary key (pastor_id, household_id))
```
`people` adds: `salvation_on date, baptized_on date, joined_on date, first_served_on date, is_leader bool default false`.
`pastors.role` adds `children_pastor`.

**Claude connector additions**
| Tool | Purpose |
|---|---|
| `my_circle()` / `log_circle_contact` | pastor's own care |
| `create_care_task` / `ask_volunteer` / `start_meal_train` | church caring |
| `share_with_prayer_team(request, privacy)` | requires recorded consent |
| `log_meeting(person, kind, date, place)` / `last_met(person)` | meetings |
| `upcoming_milestones(range)` | spiritual anniversaries |
| `handoff_to_children_pastor(person, reason)` | family signal (see §10d.6 for the full family ministry tools) |
| `leaders_at_risk()` | burnout signals |
| `board_snapshot(month)` | counts-only report |

---

## 11. Claude connector (MCP server) — the main way to work with the data

The connector is a first-class interface, not an add-on. Anything Roy would otherwise build a screen for, he can ask Claude instead: "Who hasn't heard from me in a month?", "Add a prayer request for Mark's interview, check back Saturday", "Put today's 3 on my board", "What did Dave say he's reading?"

One token per pastor; Claude acts as that pastor and sees only what they can see (RLS). Install in Claude (desktop, web, phone) the same way as Block Scheduling.

### Read tools
| Tool | Purpose |
|---|---|
| `get_today` | texts that need extra care + today's picks with reasons and openers |
| `get_person(name_or_id)` | full profile incl. sensitive sections the pastor can see, timeline, promises, status |
| `search_people(query)` | natural-language search across profiles ("who works in healthcare?", "babies this year") |
| `list_candidates` | rhythm status, flags, upcoming dates |
| `list_promises(status)` | open/overdue promises |
| `list_prayer(status)` | open, due for check-back, answered |
| `list_unfiled_notes` | quick notes from the app not yet structured |
| `suggest_introductions` / `suggest_next_step` | relationship + path helpers |

### Write tools
| Tool | Purpose |
|---|---|
| `log_contact(person, channel, direction, when)` | record a conversation |
| `add_note(person, text)` | timeline note |
| `file_note(note_id, updates)` | turn a quick note into structured fields; marks it filed |
| `update_person(person, fields)` | work, Bible, goals, dreams, family, gifts, interests, path stage, next step, closeness, rhythm, status |
| `add_prayer_request` / `update_prayer_request` / `mark_prayer_answered` | SMART prayer flow |
| `add_pressure_point` / `resolve_pressure_point` | |
| `add_promise` / `complete_promise` | |
| `add_life_event` | |
| `add_connection` | |
| `snooze_person(person, until, reason)` | |
| `set_daily_picks` | used by the 6:00 job |
| `write_weekly_summary` | used by the Wednesday job |
| `create_batch` / `add_drafts` / `update_draft` / `submit_batch` | seasonal drafts |

### Rules for Claude
- Confirm before any write that changes more than one person, or that changes status, assignment, or deletes anything.
- Never send texts, approve drafts, or mark batches ready to send. Those happen only in the app.
- Never put prayer/pressure/private content into drafts or openers.
- When a name is ambiguous, ask.
- Every write is recorded in `audit_log` with `actor = claude:<pastor>`.

### `muse_signal` token
| Tool | Access |
|---|---|
| `add_signal(name, event_type, event_date, source_url, photo_url?)` | write-only into `pending_signals` → admin confirms person match → becomes `life_events` (photo copied privately; deleted on dismiss) |

### `muse_signal` token
| Tool | Access |
|---|---|
| `add_signal(name, event_type, event_date, source_url, photo_url?)` | write-only to a `pending_signals` queue → admin confirms the person match → becomes `life_events` (photo copied privately; deleted on dismiss) |

---

## 12. Claude behaviors

### Daily picks (6:00, per pastor, on Mac 2)
Order: needs extra care (pinned) → promises due → prayer check-backs → birthdays/anniversaries → unacknowledged life events → most overdue vs rhythm → stale field worth asking about. No daily cap: see "The whole list, all week" (§9). Respect snoozes and `do_not_text`.

### Openers
Follow the pastor's voice profile and §12a. Under 160 chars. Usually a question. Match closeness. Use only true, non-sensitive context. Stale fields are good openers ("Still in Romans? What's stood out?"). Never mention sensitive content, even gently by name.

### Filing notes (when asked, or as part of the 6:00 job for unfiled notes — proposes, doesn't save without confirmation)
From a quick note or a chat message, extract: people mentioned (ask if ambiguous) · contact event · work · Bible · goals · dreams · family/relationships · gifts · interests · life events · prayer (request, outcome, check-back) · pressure points · **promises (any "I'll…", "I told him I'd…")** · connections ("he knows Dave from work") · path changes ("he wants to serve"). Never invent dates; "Friday" resolves to the next Friday.

### Batches
One per thread. Couple threads name both. End with an open question when natural. Vary phrasing; no two identical. Never sensitive content.

### Wednesday summary (Wednesday 6:00)
Per pastor + combined: past rhythm (names only) · answered prayers (testimony-ok flagged) · overdue promises · next 14 days of birthdays/anniversaries/death anniversaries · guests and their 6-week status · 1–3 suggested introductions · people who changed path stage.

---

## 12a. Authenticity (texts must sound like the pastor, not a tool)

Goal: full productivity, no added steps. Drafts arrive ready to send in the pastor's own voice; the pastor can edit any of them but is never forced to.

**1. Voice profile (`voice/<pastor>.md`)**
- One-time setup: the pastor pastes 40–50 of their own real texts to church people.
- Claude builds a profile: typical length, capitalization, punctuation, sign-offs (or none), go-to phrases, slang, emoji habits, how they open, how they ask questions, how they text close friends vs. newer people.
- Stored in Supabase (`voice_profiles` table, author-only) and passed to Claude with every opener/draft request.
- Pastor can add more samples anytime ("add these to my voice") to keep it current.

**2. Banned-phrase check (server-side, enforced in `add_drafts`, `update_draft`, and `set_daily_picks`)**
- Rejects any text containing: "just wanted to reach out", "hope this finds you well", "in this season", "journey", "navigate", "I'm so grateful for you" (unless closeness = close), "blessed season", "thinking of you during this time", "don't hesitate", "touch base", "circle back", em dashes (—), semicolons, three-adjective runs, exclamation marks on more than one sentence, emoji the pastor doesn't use per voice profile, and anything over 2 sentences unless the voice profile says otherwise.
- Rejects grammar/capitalization that doesn't match the profile (e.g. perfect title case if the pastor texts lowercase).
- Rejected drafts go back to Claude to rewrite automatically; the pastor never sees a rejected version.
- List lives in `banned_phrases` table so it can grow ("never say 'fam'").

**3. Human-style recall**
- Openers reference things the way people remember them: "how'd that interview go?" not "How did your March 3rd interview at Denso go?"
- No exact dates, no details older than ~60 days unless the pastor added them recently, no listing two facts at once.
- Max one personal reference per text.

**4. Batch variation**
- Within a batch: lengths vary (some 4–6 words, some 2 sentences), at least 4 different opening structures, some with no greeting, some questions, some statements. No two drafts share the same first 4 words.
- Server check: rejects a batch where >20% of drafts share a sentence pattern.
- Send timing: spread across a window (e.g. 8:30–11:30) with irregular gaps, not fixed intervals.

**5. Natural cadence**
- Daily picks never produce texts at the exact same time each day; the pastor sends when they tap.
- No two people in the same household get texts within the same hour unless it's a couple thread.

**6. Light-touch learning**
- When the pastor edits a draft before sending, the before/after pair is saved (`draft_edits`) and fed back into the voice profile weekly, so drafts drift closer to how they actually text. No prompts, no extra steps.

**Honesty line:** if anyone asks, the true answer is "I use a tool to remind me who to check on and help me keep up." The pastor approves and sends every text from their own phone.

---

## 13a. Pastoral safeguards and operations

**1. Sunday check-in (Sunday 1:00 pm notification)**
- Screen: "Who did you talk with today?" — list of people checked in at PCO (or everyone assigned to you if no check-ins), with photos. Tap to mark talked with → logs `in_person` contact for each.
- Optional one-line note per person (goes to unfiled notes for Claude to file).
- Takes ~30 seconds. Keeps the app from prompting a text to someone you saw that morning.

**2. Crisis path ("needs more than a text")**
- Any person can be flagged `needs_care` (from the Person screen, the Today card, or by Claude when filing a note that mentions self-harm, abuse, violence, or a marriage in crisis — Claude flags, never acts).
- Flagged people are pinned above everything on Today with **Call** first, and a link to the protocol.
- Protocol page in the app (`crisis_protocol.md`, editable by admin): steps for suicidal risk (988 Suicide & Crisis Lifeline, stay with them, involve family/911 if imminent), abuse disclosures, and domestic violence.
- **Michigan clergy are mandated reporters of suspected child abuse or neglect.** The protocol lists the reporting steps and the Michigan Centralized Intake number. Verify the current number and requirements with MDHHS before launch.
- Flag clears only when a pastor marks it resolved with a short note.

**3. Rest days**
- `pastor_rest` table: weekly day off + vacation ranges. No picks, no notifications, nothing marked overdue during rest. Rhythm clocks pause.

**4. Exclusions**
- Pastor's own household and church staff are excluded from picks and batches by default (`exclude_from_care bool`).

**5. Environments**
- Dev = local Supabase on Roy's Mac (Supabase CLI + Docker), fake seed data only. Claude Code works here.
- Prod = one Supabase Free cloud project with real people. Uses one of the two free project slots.
- Separate MCP tokens for local and prod.

**6. App updates**
- Firebase App Distribution (free) for sideloaded builds; app checks for a new version on launch and prompts once.

**7. Monitoring**
- Sentry (free tier) for Android + MCP server crashes.
- Mac 2 health check at 7:00: did picks run, did last night's backup land and verify? If not, a text/notification to Roy.

**8. Lost or replaced phone**
- Admin screen + written steps: sign out all sessions for that pastor in Supabase, revoke their Claude token, issue a new one.
- Printed one-page "lost phone" card kept with the board policy.

**9. Per-pastor voice profiles**
- Each pastor builds their own voice profile from their own texts during orientation (§13b).

**10. Guest capture**
- Confirm PCO connect card collects mobile number + first visit date. New PCO people appear next morning with `status = guest`, 7-day rhythm, assigned by gender.

---

## 13b. New user orientation (guided, slow, one step at a time)

For Elissa, future leaders, and pastors at other churches who receive this app. Assume the person is not technical and is nervous about breaking something.

**Principles**
- **One thing per screen.** Each step has a title, one or two plain sentences, a picture or short animation, and one button.
- **The app waits for them.** "Next" only lights up after the step is actually done (permission granted, toggle flipped, text sent). No skipping ahead into a half-set-up app.
- **No jargon.** Never "MCP", "RLS", "token", "sync". Say "connect Claude", "private", "your code".
- **Can stop anytime.** Progress is saved; reopening the app resumes at the same step with "Welcome back — you were on step 6 of 14."
- **Help on every step.** A "I'm stuck" button shows a 20-second screen recording of that exact step and a "Text Roy" button (prefilled: "I'm stuck on step 6, [step name]").
- **Reassurance built in.** Practice mode is on until the last step; a banner says "Practice mode — nothing is being sent."

**The guided walkthrough (≈15 minutes, 16 steps)**

*Part 1 — Why (2 screens)*
1. "This app helps you remember people and reminds you who to reach out to. You do the caring. It does the remembering."
2. "Every text comes from your phone and you approve it. Nothing is ever sent without you."

*Part 2 — Set up your phone (5 screens, each waits until done)*
3. Sign in.
4. Turn on fingerprint/face unlock. → "Your notes stay locked if someone picks up your phone."
5. Turn on notification access. → "So the app knows who texted you back (name and time only, never the words)." Big screenshot, "Open settings for me" button, app checks when they return.
6. Allow calls and notifications — one permission per screen, each with one sentence of why. Then one screen: "Tip: text from the app's Text button so it remembers. If you reply straight from Messages, tap Replied ✓ on the card."
7. Pick your day off. → "The app goes quiet that day."
7a. *(Kids/youth pastors only)* **"How often do you want to connect with each family?"** → Once a week · Every 2 weeks · Once a month. Shows how many families a day that means.

*Part 3 — Make it sound like you (2 screens)*
8. "Copy 20 or more of your own texts to people at church and paste them here." → shows a counter "12 of 20" and examples of what to copy. "This is how drafts learn to sound like you."
9. Shows one sample draft in their voice. "Does this sound like you?" → Yes / Not quite (opens a box: "What would you change?").

*Part 4 — Learn the daily flow with practice people (5 screens)*
10. **Today.** Three practice people appear (Practice Pete, Practice Paula, Practice Sam). "Tap Text on Pete." → opens Messages in practice mode (draft shown, nothing sent). "That's your whole morning: three of these."
11. **Quick note.** "Tap the note button and say one thing you learned about Pete." → "Claude will sort that into the right place."
12. **Care tab.** "Prayer requests and private notes live here. Only you can see them unless you choose to share."
13. **When people don't reply.** "Silence is normal. The app won't have you send the same text twice. It'll suggest a new angle in about a week, and after a few tries, a call or a Sunday conversation instead."
14. **When it's serious.** Short screen on the "needs more than a text" flag and the crisis protocol. One sentence on mandated reporting with a link to the full page.

*Part 5 — Go live (2 screens)*
15. Connect Claude (optional, can do later). → Step-by-step with screenshots: "Open Claude → Settings → Connectors → Add → paste your code." "Test it: ask Claude 'Who's on my list today?'"
16. "You're ready." Practice mode turns off. "Your first real people will be here tomorrow morning."

**After orientation**
- Day 1 morning: a one-time tip card on Today: "Tap Text, change anything you want, send."
- No surveys. (The Day 7 "how many a day?" question went away with the daily cap.)
- Settings → "Walk me through it again" replays any part.

**For the person setting them up (admin)**
- Admin screen: "Invite a pastor" → enter name, phone, gender, role → app texts them a download link + a sign-in code.
- Admin can see each person's orientation progress (which step, no content) to know who needs a hand.
- Printed one-page guide to leave with them: daily flow, quick note, Care tab, crisis path, "text Roy if stuck."

**Pastors at other churches**
- Every table includes `church_id` from day one, and RLS scopes everything to the user's church. This costs almost nothing now and means other churches can use the same app later without a rebuild.
- Each church gets its own setup: their PCO connection, their admin, their crisis protocol (with their state's reporting rules), their board policy.
- **Church setup** (admin-only, separate guided flow, same one-step-per-screen style): church name → connect PCO → invite pastors → set crisis protocol → import people.
- Until there's a hosted version, a new church needs someone technical for the initial server setup (Supabase + MCP). Write `SETUP-NEW-CHURCH.md` alongside the code.

---

## 13. Lifecycle

| Change | What happens |
|---|---|
| New guest (PCO or manual) | status guest, `first_visit_on` set, 7-day rhythm, assigned by gender |
| 6 weeks without a real conversation | flagged in Wednesday summary; optional PCO workflow card |
| Moves away | status `moved`, picks stop, kept 1 year then archived |
| Leaves church | status `left`, picks stop, sensitive notes auto-deleted after 90 days |
| Death | status `deceased`, picks stop; spouse/family get the death anniversary in their rhythm |
| Teen turns 18 | prompt to move from teen+parent thread to one-on-one |
| Deletion request | everything deleted within 7 days, logged |

---

## 14. Policy (for the board)

One page, approved by the board, covering:
- What's kept, why, and who can see it
- Consent before notes
- No giving data
- Minors: never one-on-one; parent in every thread
- Mutual visibility of contact logs between pastors
- Data requests and deletion
- What happens to notes when a pastor leaves
- Breach response: who's told, within how long
- Crisis protocol and mandated reporting (Michigan)

---

## 15. Build order (dependencies, not deadlines)

1. GitHub repo + CLAUDE.md + .gitignore/.env.example + deploy Action
2. Local Supabase (dev) + Free cloud project (prod), schema, RLS, pastors/roles, audit log, seed data
3. **Claude connector (MCP) with read + write tools** — usable from Claude before the app exists
4. PCO import/sync
5. Android shell: login, biometric, Room offline DB, sync
6. People + Person (About, Timeline, Care tab)
7. Quick note + widget
8. Voice profile + banned-phrase checks + draft_edits learning
9. Rhythm engine + daily picks + Today + tap-to-text/call + crisis flag + exclusions

> **No pilot (Roy, 2026-12-09).** Build continues straight through the order above; feedback from real use reorders the remaining steps as it comes in.

10. Promises + Prayer screens
11. Batches + throttled send service
12. Background capture: call log, notification listener (incoming sender + time), share target, Waiting-card "Replied ✓". No SMS log reader (RCS stays on).
13. Notifications + rest days + Sunday check-in
14. Mac 2 backups + scheduled tasks (picks, summary, health check) + Sentry + Firebase App Distribution
15. Wednesday summary
16. Groups, connections, path stages, next steps, introductions, Care Level, Paul/Timothy mentoring, Network view, staff view
16a. Connectedness rings (§8c): nightly calc, monthly staff vibe check-in, Rings dashboard, Network color toggle
17. Church calendar sync + event matching + event batches + post-event follow-up
18. My circle, care tasks + meal trains + volunteers, prayer team sharing, meeting log, spiritual milestones, family ministry mode (kids/youth: parent-first home screen, child profiles, parent cue, rhythm chosen at setup), leader care, board snapshot
19. Whole-church comms rhythm: monthly big message, Monday plan, Thursday email draft, Saturday stage line, broadcast/personal dedupe
20. Pushes: setup, launch batch, push-angle picks, response filing, assessment import, follow-up rules, close summary
21. Integrations: Block Scheduling, Google Calendar, PCO Workflows
22. Muse signal endpoint + pending queue
23. Orientation (first run, checklist, practice mode) → Elissa onboarding; leader role
24. Data requests + audit log screens
25. Board policy doc + crisis protocol + lost-phone card

---

## 16. Test checklist

- [ ] Teen thread rejected without a parent
- [ ] Elissa can't read Roy's unshared Care items, and vice versa; sharing works both ways
- [ ] Elissa's Claude token can't read Roy's unshared Care items
- [ ] Batch drafts and openers never contain sensitive content (seeded test)
- [ ] Claude token can't send, approve batches, or delete
- [ ] Every Claude write appears in `audit_log`
- [ ] Muse token can only add to `pending_signals`
- [ ] "I'll send him…" in a filed note becomes a promise
- [ ] "Put today's 3 on my board" works from Claude with both connectors on
- [ ] Kill app mid-batch → no duplicates
- [ ] Send at 21:05 blocked
- [ ] Offline quick note syncs later
- [ ] PCO sync never overwrites a pastor-edited field without showing a conflict
- [ ] Deletion request removes every row for that person
- [ ] Nightly backup lands on Mac 2 encrypted and restores to a scratch DB
- [ ] The only ratings shown are Care Level and Connectedness ring, only to pastors/staff; neither appears in texts, emails, exports, drafts, or to the person
- [ ] Connectedness: vibe moves the ring by at most one step; data-vs-vibe disagreements are listed
- [ ] A staff member can read only their own vibe rows; others see the median and count
- [ ] Claude has no tool that writes vibe checks
- [ ] Leaders and care volunteers never see rings
- [ ] Notification listener logs inbound RCS and SMS (sender + time) with no text stored; a hot word stores only its topic
- [ ] Someone who texts back within a week of my contact is done for the week: no card, no nudge
- [ ] A text with a hot word pins the person until Handled ✓; only the pastor who got the text sees the topic
- [ ] Care Level reasons never reveal prayer/pressure details to staff
- [ ] Override requires a reason and expires
- [ ] Network tab shows mentoring generations, colors nodes by Care Level, and lists everyone out of reach with reasons
- [ ] Minors appear in the network only in family/teen-thread context
- [ ] Paul/Timothy shows on both people's screens; stalled mentorships prompt a check-in with the Paul
- [ ] A draft containing a banned phrase is rejected and rewritten before the pastor sees it
- [ ] Christmas batch: no two drafts share the first 4 words; lengths vary
- [ ] Sunday check-in logs in-person contacts and removes those people from Monday's picks
- [ ] `needs_care` pins the person above everything with Call first
- [ ] Rest day: no picks, no notifications, rhythms paused
- [ ] Own household and staff never appear in picks or batches
- [ ] Claude Code session can't reach prod database credentials
- [ ] `git log -p` contains no secrets (run a secret scanner, e.g. gitleaks, in CI)
- [ ] Merge to main deploys the Edge Function and applies migrations; nothing deploys from other branches
- [ ] Practice mode never sends a real text
- [ ] Orientation can't advance past a step until it's actually done (permission granted, notification access on, etc.)
- [ ] Closing the app mid-orientation resumes at the same step
- [ ] A pastor at church B can never see anything from church A
- [ ] Mac 2 health check alerts when a backup is missing
- [ ] Registered people are never invited to the same event
- [ ] No person gets more than one event mention in a week
- [ ] Attended → next-day follow-up pick; no-show → gentle check-in a few days later
- [ ] A push never fills more than 1 of 3 daily picks; one push/event mention per person per week
- [ ] Breakthrough reply filed via Claude becomes a prayer request with `push_id` and weekly check-back
- [ ] Assessment import suggests path stage/next step but doesn't change them until a pastor confirms
- [ ] Nobody gets a broadcast and a personal text about the same thing within 48 hours
- [ ] Weekly email draft links the calendar instead of listing events, and only uses testimony_ok stories
- [ ] Sermon-step follow-up goes only to Sunday attendees by default; replies become commitments with a 14–21 day check-back
- [ ] Generosity commitments never store amounts or whether someone gave
- [ ] No reply → no double-text next day; person resurfaces ~7 days later with a different angle
- [ ] After 3 unanswered texts, cards suggest call / Sunday / card instead of another text
- [ ] The app never drafts 'did you get my text?'
- [ ] Any card shaped by a non-reply explains it in plain words; long-press shows 'Why this suggestion?'
- [ ] Person header shows a learned best window after ~8 replies, 'still learning' before
- [ ] 'Remind me then' fires a notification at the person's best window and never auto-sends
- [ ] Batch sends land each person in their best window inside 8:00–21:00
- [ ] Every learned trait has a plain-words explanation and a reset
- [ ] Monthly blind-spot note shows names only, no counts or grades (Care Level aside)
- [ ] Church prayer themes are category-only and never include names or request text
- [ ] My circle is visible only to its pastor
- [ ] Care volunteers see only their task, never notes or Care Level
- [ ] Prayer team sharing is blocked without recorded consent and respects the chosen privacy level
- [ ] App never generates booking links; logged meetings show as 'Last met' on the person and suppress text suggestions before a planned meeting
- [ ] Kids/youth pastor sees only families with kids in their range; parent Care Level shows color + label only, no reasons or Care tab
- [ ] No text can be addressed to a child; teen threads always include a parent
- [ ] Rhythm picked at orientation sets every family's default and sizes the daily list
- [ ] Parent cue batch names the child and varies per family
- [ ] Board snapshot contains counts only, no names
- [ ] Edited drafts are saved to `draft_edits` and show up in the next voice-profile refresh

### Change log 2026-12-10 (Roy)
- **No manual Sunday attendance.** The "Who was here?" Sunday tab and the `mark_attended` tool are gone. Each profile has **Comes:** Weekly / 2–3× a month / Monthly / Every few months / Holidays only / Not in a year+ (`people.attend_pattern`, tool `set_attendance_pattern`). It feeds the ring and the care pool ("not in a year+" doesn't add someone to the pool). Nobody counts adults on Sundays, so nothing guesses who was or wasn't there (Roy, 2026-12-23): no "missed Sundays" reason, Care Level points, ring points or burnout flag. A kid's check-in only shows that the family is around.
- **Contact logs can be fixed.** On a profile's timeline, swipe your own log left to remove it or right to change what it was; right after tapping Text/Call there's an Undo. Tool `undo_contact_log`. Every change and removal is in `audit_log`.
- **Muse photos** (see §10): one optional photo per signal, private, deleted on dismiss.
- **People clean-up** (PCO has ~10 years of names; ~120 attend). Setup → Admin → *Clean up people*: (1) bulk-archive everyone with no sign of life in N years (preview first), (2) swipe the rest, likely regulars first: right Keep (care pool), left Archive, or Fringe (in the pool, comes now and then). Possible duplicates (same name) are flagged on the card. Archived = `people.archived_at`: out of lists, picks and the care pool; never deleted; PCO sync leaves it; Undo/`sort_people undo` restores. Tools: `cleanup_queue`, `sort_people`, `archive_inactive` (confirm first).
- **PCO photos** show on People, profiles and clean-up cards (`photo_url`, refreshed every PCO sync). Sign-out clears the photo cache.
- **Not ours** (Roy): people in PCO who aren't Freeway people (gave once, another church, moved, deceased). Archive with a reason (`people.archive_reason`, `archive_note` = which church). From the clean-up card or the profile (admin). Hidden everywhere, stays hidden across PCO syncs, never deleted (PCO would re-import). Tool `mark_not_ours`; undo via `sort_people undo`.
- **Services = core team** (Roy): anyone on a PCO Services team gets the Core ring automatically (a pastor's override still wins). Their team positions (e.g. "Greeters (Front door, Coffee)") sync from PCO into the role and show on the profile and in the ring's reasons.
- **Everyone is visible; only my assigned people get nudges.** People opens on everyone (men, women, kids); *Mine* narrows it, and search always looks at everyone. Texts and calls are logged for anyone who matches, and Care Level and rings cover the whole care pool. Daily picks, the rhythm, batches and follow-up nudges stay limited to the people assigned to me (Roy: men). On a shared family phone the sender's name decides who gets the log, before "assigned to me".
- **Muse people list** (Roy): Setup → Admin → *Muse people list* copies a prompt with the **names** of the adults in the care pool (no one under 18, no archived/Not ours, nothing else: no phones, emails, ages, ratings or notes) so Muse watches only church people among Roy's Facebook/Instagram friends and sends `add_signal` for them. Muse can't read the list itself; the admin pastes it. Each copy and who was on it is recorded (`muse_list_copies`, audited). *Copy new* sends only people added since. Optional Weekly/Monthly reminder on Today ("Muse check-in: N new people", Copy for Muse / Later). Muse is Meta: its consent screen says connector info can be used to improve Meta AI, so names pasted there leave our control.
- **Profile = one scrolling card** (Roy): header (sliders, care level, Text/Call/Note), then Contact (phone, email, birthday, names: tap to add or change), Household, Family, Work, Goals, Dreams, Bible, Gifts, Interests (each with + Add; tap a line to change or remove), Groups and teams, Promises, Timeline, and Care (opened on purpose, since care reads are audited). Beyond family, the first + Add asks the §7 consent question and records it. A phone or email added here survives PCO sync (PCO only overwrites a field it changed itself, and then files a conflict), and a new phone starts matching texts and calls after the next sync.
