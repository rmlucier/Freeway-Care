# Freeway Care

Pastoral care app for Freeway Church. Read `SPEC.md` (the product) and `CLAUDE.md` (rules for Claude Code).

## Local dev
```bash
npx supabase db start      # local Postgres with migrations + fake seed data
ops/test-db.sh             # reset + run database tests
```
Seed logins (local only): `roy@example.test`, `elissa@example.test`, `staff@example.test` / `practice-only`.

## Prod setup (Roy, once)
1. Create the Supabase Free project `freeway-care`.
2. GitHub → Settings → Secrets → Actions: `SUPABASE_ACCESS_TOKEN`, `SUPABASE_DB_PASSWORD`, `SUPABASE_PROJECT_REF`.
3. GitHub → Settings → Environments → `production` → add yourself as required reviewer.
4. Merge to `main`. The Deploy workflow applies migrations and deploys Edge Functions.
5. In prod, create the church row and pastor rows by hand (never run `seed.sql` on prod).
