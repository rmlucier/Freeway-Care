-- Freeway Care · audit log, church-scoping trigger, profile tables (§5 Profile), §6 audit

-- ── Audit log ──────────────────────────────────────────────────────────────
create table public.audit_log (
  id bigint generated always as identity primary key,
  church_id uuid references public.churches(id),
  actor uuid,                  -- auth.uid(); null = system/service role
  via text not null default 'app' check (via in ('app','claude','system','muse')),
  action text not null check (action in ('read','insert','update','delete')),
  table_name text not null,
  row_id uuid,
  person_id uuid,
  at timestamptz not null default now()
);
create index on public.audit_log (church_id, at desc);
create index on public.audit_log (person_id);

-- Where a request came from. The MCP Edge Function sets `app.via = 'claude'`
-- per request (set_config(..., true)); the app leaves it unset.
create or replace function public.current_via() returns text
language sql stable as $$
  select coalesce(nullif(current_setting('app.via', true), ''),
                  case when auth.uid() is null then 'system' else 'app' end)
$$;

create or replace function public.audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare r record := case when tg_op = 'DELETE' then old else new end;
begin
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (r.church_id, auth.uid(), current_via(), lower(tg_op), tg_table_name, r.id, r.person_id);
  return null;
end $$;

alter table public.audit_log enable row level security;
-- Admin can read the church's audit trail. Nobody can write it directly.
create policy audit_admin_read on public.audit_log for select to authenticated
  using (church_id = public.my_church_id() and public.is_admin());
revoke insert, update, delete on public.audit_log from authenticated, anon;

-- ── Church scoping for every person-owned row ──────────────────────────────
-- Forces church_id to the person's church, so a row can't point at a person
-- in another church even if someone guesses a uuid. RLS then checks it's ours.
create or replace function public.set_church_from_person() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  select church_id into new.church_id from people where id = new.person_id;
  if new.church_id is null then
    raise exception 'unknown person %', new.person_id using errcode = 'foreign_key_violation';
  end if;
  return new;
end $$;

-- Generic author default for tables with author_pastor.
create or replace function public.set_author() returns trigger
language plpgsql as $$
begin
  if tg_op = 'INSERT' then
    new.author_pastor := coalesce(auth.uid(), new.author_pastor);
  else
    new.author_pastor := old.author_pastor;   -- authorship never changes
    new.updated_at := now();
  end if;
  return new;
end $$;

-- ── Profile tables (shared tier: every pastor in the church sees them) ─────
create table public.work (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  job_title text, employer text, since date, how_its_going text, current bool not null default true,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.life_goals (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  goal text not null, target_timeframe text,
  status text not null default 'active' check (status in ('active','reached','set_aside')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.dreams (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  dream text not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.bible_reading (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  book_or_plan text not null, started_on date, last_mentioned date, finished_on date,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.relationships (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  related_person_id uuid references public.people(id) on delete set null,
  name text, relation text not null, birthdate date, anniversary date, deceased_on date,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.gifts_skills (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  skill text not null,
  kind text check (kind in ('trade','professional','spiritual_gift','hobby','language')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create table public.interests (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  interest text not null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

do $$
declare t text;
begin
  foreach t in array array['work','life_goals','dreams','bible_reading','relationships','gifts_skills','interests'] loop
    execute format('create index on public.%I (person_id)', t);
    execute format('create trigger %I_church before insert or update of person_id on public.%I
                      for each row execute function public.set_church_from_person()', t, t);
    execute format('create trigger %I_author before insert or update on public.%I
                      for each row execute function public.set_author()', t, t);
    execute format('alter table public.%I enable row level security', t);
    -- Shared tier. §7: without notes_consent a person keeps only basics, family dates
    -- (relationships), conversation status and promises, so other profile inserts need consent.
    execute format($p$create policy %I_read on public.%I for select to authenticated
                      using (church_id = public.my_church_id() and public.is_pastoral())$p$, t, t);
    execute format($p$create policy %I_write on public.%I for insert to authenticated
                      with check (church_id = public.my_church_id() and public.is_pastoral()
                        and (%L = 'relationships'
                             or exists (select 1 from public.people p where p.id = person_id and p.notes_consent)))$p$, t, t, t);
    execute format($p$create policy %I_update on public.%I for update to authenticated
                      using (church_id = public.my_church_id() and public.is_pastoral())
                      with check (church_id = public.my_church_id() and public.is_pastoral())$p$, t, t);
    execute format($p$create policy %I_delete on public.%I for delete to authenticated
                      using (church_id = public.my_church_id() and public.is_pastoral())$p$, t, t);
  end loop;
end $$;
