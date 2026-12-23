# CLAUDE.md — rules for Claude Code in this repo

Read `SPEC.md` before any work. Start every session in plan mode. Build in the order of SPEC.md §15.

## Hard rules
- Never commit secrets. Never print secret values. `.env.local` is git-ignored; `.env.example` has blank keys only.
- Never run migrations, scripts, or deploys against prod. Prod changes are done by Roy (or by the GitHub Action on merge to `main`).
- Work against local Supabase only (`npx supabase start`). Dev credentials only.
- Seed data is fake only. Never paste real congregant data into code, tests, fixtures, commits, or chat logs.
- Small commits with clear messages. One feature per branch. `main` = production.

## Product rules that the code must enforce (SPEC.md §2)
- Claude never sends a text. Every send needs a human approval.
- No message bodies are stored, sent off the phone, or logged. Ever. The notification listener keeps sender + time, and checks the text in memory against `CareWords` to keep a topic only (Roy, 2026-12-23).
- No giving data. Ever.
- Exactly two ratings exist: Care Level (§8b) and Connectedness ring (§8c). Pastors/staff only, always with reasons, never shown to the person, never in texts, emails, drafts, or exports.
- A thread with a minor must include a parent (enforced in the database). Under-16s are never thread members.
- Sensitive tables (prayer, pressure points, private notes) are author-only unless shared, enforced by RLS, and every read and write is in `audit_log`.

## Database conventions
- Every table has `church_id` and RLS on. Policies fail closed: a role gets access only when a policy grants it.
- Sensitive tables are not directly selectable. Read them through the `read_*` RPCs, which check access and write the audit row.
- New migration per change: `supabase/migrations/<timestamp>_<name>.sql`. Never edit a migration that has reached `main`.
- Run `ops/test-db.sh` (and `ops/test-mcp.sh` for connector changes) before every commit that touches `supabase/`.

## Layout
- `android/` Kotlin + Compose app (step 5+)
- `supabase/migrations/` schema · `supabase/seed.sql` fake data · `supabase/tests/` SQL tests
- `supabase/functions/mcp/` Claude connector (step 3): `ops/test-mcp.sh`
- `ops/` Mac 2 scripts (backups, health check) and dev scripts
- `docs/` policy, crisis protocol, lost-phone card, one-page guide
