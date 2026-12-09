-- Freeway Care · core: churches, pastors/roles, helper functions, households, people, threads
-- SPEC.md §4, §5 "People and structure"

create extension if not exists pgcrypto;

-- ── Churches ────────────────────────────────────────────────────────────────
create table public.churches (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  state text,
  pco_org_id text,
  created_at timestamptz not null default now()
);

-- ── Pastors (every app user: admin, pastor, staff, kids/youth pastor, leader) ─
create table public.pastors (
  id uuid primary key references auth.users(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  name text not null,
  phone_e164 text,
  role text not null check (role in ('admin','pastor','staff','children_pastor','youth_pastor','leader')),
  gender text check (gender in ('m','f')),
  public_key text,
  active bool not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on public.pastors (church_id);

-- ── Helper functions used by every RLS policy ───────────────────────────────
-- security definer so they can read pastors without recursing through its RLS.
create or replace function public.my_church_id() returns uuid
language sql stable security definer set search_path = public as $$
  select church_id from public.pastors where id = auth.uid() and active
$$;

create or replace function public.my_role() returns text
language sql stable security definer set search_path = public as $$
  select role from public.pastors where id = auth.uid() and active
$$;

-- Pastors who see full (non-sensitive) profiles. Staff, kids/youth pastors and
-- leaders get narrower access added in their own build steps (§15 16, 18, 23).
create or replace function public.is_pastoral() returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('admin','pastor'), false)
$$;

create or replace function public.is_admin() returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'admin', false)
$$;

-- Pastors + staff: who may see the people list and the two ratings.
create or replace function public.is_pastor_or_staff() returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('admin','pastor','staff'), false)
$$;

grant execute on function public.my_church_id(), public.my_role(), public.is_pastoral(),
  public.is_admin(), public.is_pastor_or_staff() to authenticated;

-- updated_at helper
create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$ begin new.updated_at := now(); return new; end $$;

create trigger pastors_touch before update on public.pastors
  for each row execute function public.touch_updated_at();

-- ── Households & people ────────────────────────────────────────────────────
create table public.households (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  name text not null,
  address text,
  pco_household_id text,
  updated_at timestamptz not null default now(),
  unique (church_id, pco_household_id)
);

create table public.people (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  household_id uuid references public.households(id) on delete set null,
  first_name text not null,
  last_name text,
  nickname text,
  phone_e164 text,
  email text,
  pco_id text,
  gender text check (gender in ('m','f')),
  birthdate date,
  first_visit_on date,
  salvation_on date, baptized_on date, joined_on date, first_served_on date,
  is_leader bool not null default false,
  status text not null default 'guest'
    check (status in ('guest','regular','member','edges','moved','left','deceased')),
  closeness text not null default 'newer' check (closeness in ('close','regular','newer')),
  assigned_pastor uuid references public.pastors(id) on delete set null,
  rhythm_days int check (rhythm_days between 1 and 365),
  path_stage text check (path_stage in ('guest','connect','cultivate','contribute','lead')),
  next_step text,
  photo_url text,
  notes_consent bool not null default false,
  notes_consent_at timestamptz,
  notes_consent_by uuid references public.pastors(id),
  do_not_text bool not null default false,
  preferred_channel text not null default 'text'
    check (preferred_channel in ('text','call','in_person','email')),
  exclude_from_care bool not null default false,     -- own household, staff
  needs_care bool not null default false,
  needs_care_since timestamptz,
  needs_care_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (church_id, phone_e164),
  unique (church_id, pco_id)
);
create index on public.people (church_id);
create index on public.people (assigned_pastor);
create index on public.people (household_id);

create trigger people_touch before update on public.people
  for each row execute function public.touch_updated_at();
create trigger households_touch before update on public.households
  for each row execute function public.touch_updated_at();

-- SPEC deviation: §5 has `is_minor bool generated`. Postgres can't use now() in a
-- generated column, so age is computed here instead.
create or replace function public.age_years(b date) returns int
language sql stable as $$ select extract(year from age(current_date, b))::int $$;

create or replace function public.is_minor(p uuid) returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.age_years(birthdate) < 18, false) from public.people where id = p
$$;

-- ── Threads (solo / couple / teen_parent / group) ──────────────────────────
create table public.threads (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  kind text not null check (kind in ('solo','couple','teen_parent','group')),
  label text,
  owner_pastor uuid references public.pastors(id) on delete set null,
  created_at timestamptz not null default now()
);

create table public.thread_members (
  thread_id uuid not null references public.threads(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  primary key (thread_id, person_id)
);
create index on public.thread_members (person_id);

-- Non-negotiable #7: a thread with a minor must include a parent/guardian.
-- Teens 16–17 only, only in teen_parent threads, with an adult from their household.
-- Under 16: never a thread member ("no text can be addressed to a child").
-- Deferred so a thread and its members can be inserted in one transaction.
create or replace function public.check_thread_minor_rule() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  t uuid := coalesce(new.thread_id, old.thread_id);
  k text;
  bad_child int;
  minors int;
  minors_without_parent int;
begin
  select kind into k from threads where id = t;
  if k is null then return null; end if;   -- thread deleted

  select count(*) into bad_child
  from thread_members tm join people p on p.id = tm.person_id
  where tm.thread_id = t and p.birthdate is not null and age_years(p.birthdate) < 16;
  if bad_child > 0 then
    raise exception 'thread %: children under 16 cannot be in a thread', t using errcode = 'check_violation';
  end if;

  select count(*) into minors
  from thread_members tm join people p on p.id = tm.person_id
  where tm.thread_id = t and is_minor(p.id);
  if minors = 0 then return null; end if;

  if k <> 'teen_parent' then
    raise exception 'thread %: a minor can only be in a teen_parent thread', t using errcode = 'check_violation';
  end if;

  select count(*) into minors_without_parent
  from thread_members tm join people kid on kid.id = tm.person_id
  where tm.thread_id = t and is_minor(kid.id)
    and not exists (
      select 1 from thread_members tm2 join people adult on adult.id = tm2.person_id
      where tm2.thread_id = t and not is_minor(adult.id)
        and adult.household_id is not null and adult.household_id = kid.household_id
    );
  if minors_without_parent > 0 then
    raise exception 'thread %: a minor needs a parent/guardian from their household in the thread', t
      using errcode = 'check_violation';
  end if;
  return null;
end $$;

create constraint trigger thread_minor_rule
  after insert or update or delete on public.thread_members
  deferrable initially deferred
  for each row execute function public.check_thread_minor_rule();

-- If a birthdate or household changes, re-check every thread that person is in.
create or replace function public.recheck_threads_for_person() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update thread_members set person_id = person_id where person_id = new.id;
  return null;
end $$;
create constraint trigger people_minor_recheck
  after update of birthdate, household_id on public.people
  deferrable initially deferred
  for each row execute function public.recheck_threads_for_person();

-- ── RLS ────────────────────────────────────────────────────────────────────
alter table public.churches enable row level security;
alter table public.pastors enable row level security;
alter table public.households enable row level security;
alter table public.people enable row level security;
alter table public.threads enable row level security;
alter table public.thread_members enable row level security;

create policy churches_read on public.churches for select to authenticated
  using (id = public.my_church_id());

create policy pastors_read on public.pastors for select to authenticated
  using (church_id = public.my_church_id());
create policy pastors_admin_write on public.pastors for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());

create policy households_read on public.households for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy households_write on public.households for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());

-- Staff see the people list (names for the staff view, §8b). Not profiles or notes.
create policy people_read on public.people for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy people_write on public.people for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastoral());
create policy people_update on public.people for update to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());
-- Deletes go through data_requests (admin), see 0004.
create policy people_delete on public.people for delete to authenticated
  using (church_id = public.my_church_id() and public.is_admin());

create policy threads_rw on public.threads for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());
create policy thread_members_rw on public.thread_members for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());
