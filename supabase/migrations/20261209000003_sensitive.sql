-- Freeway Care · sensitive tables (§5 Sensitive, §6, §7)
-- Author-only unless shared. Not directly selectable: read through read_* RPCs,
-- which check access and write a 'read' row to audit_log. Writes are audited by trigger.

create table public.prayer_requests (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid not null references public.pastors(id) on delete cascade,
  request text not null,
  outcome text,                                  -- what "answered" looks like
  asked_on date not null default current_date,
  check_back_on date,
  cadence text not null default 'once' check (cadence in ('once','weekly','monthly')),
  status text not null default 'open' check (status in ('open','answered','ongoing','closed')),
  answered_on date,
  how_god_provided text,
  testimony_ok bool not null default false,
  push_id uuid,                                  -- FK added with pushes (§15 step 20)
  shared_with uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.pressure_points (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid not null references public.pastors(id) on delete cascade,
  description text not null,
  since date,
  resolved_on date,
  shared_with uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.private_notes (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid not null references public.pastors(id) on delete cascade,
  body text not null,
  shared_with uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.can_read_sensitive(author uuid, shared uuid[]) returns bool
language sql stable as $$
  select auth.uid() is not null and (author = auth.uid() or auth.uid() = any(shared))
$$;

do $$
declare t text;
begin
  foreach t in array array['prayer_requests','pressure_points','private_notes'] loop
    execute format('create index on public.%I (person_id)', t);
    execute format('create index on public.%I (author_pastor)', t);
    execute format('create trigger %I_church before insert or update of person_id on public.%I
                      for each row execute function public.set_church_from_person()', t, t);
    execute format('create trigger %I_author before insert or update on public.%I
                      for each row execute function public.set_author()', t, t);
    execute format('create trigger %I_audit after insert or update or delete on public.%I
                      for each row execute function public.audit_row()', t, t);
    execute format('alter table public.%I enable row level security', t);
    execute format('alter table public.%I force row level security', t);

    -- Policy exists so RPCs (security invoker) and returning clauses see only allowed rows.
    execute format($p$create policy %I_read on public.%I for select to authenticated
                      using (church_id = public.my_church_id() and public.can_read_sensitive(author_pastor, shared_with))$p$, t, t);
    -- Only pastors (not staff/leaders) author care notes, and only with consent (§7).
    execute format($p$create policy %I_insert on public.%I for insert to authenticated
                      with check (church_id = public.my_church_id() and public.is_pastoral()
                        and author_pastor = auth.uid()
                        and exists (select 1 from public.people p where p.id = person_id and p.notes_consent))$p$, t, t);
    execute format($p$create policy %I_update on public.%I for update to authenticated
                      using (church_id = public.my_church_id() and author_pastor = auth.uid())
                      with check (author_pastor = auth.uid())$p$, t, t);
    execute format($p$create policy %I_delete on public.%I for delete to authenticated
                      using (church_id = public.my_church_id() and author_pastor = auth.uid())$p$, t, t);

    -- No direct SELECT: forces reads through the audited RPCs below.
    execute format('revoke select on public.%I from authenticated, anon', t);
  end loop;
end $$;

-- ── Audited read RPCs ──────────────────────────────────────────────────────
-- security definer (to bypass the revoked SELECT) but filter with the same
-- church + author/shared rule as the policy. p_person null = all I can see
-- (for sync); p_since = changed since (for Room sync).

create or replace function public.read_prayer_requests(p_person uuid default null, p_since timestamptz default null)
returns setof public.prayer_requests
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select r.* from prayer_requests r
    where r.church_id = my_church_id()
      and can_read_sensitive(r.author_pastor, r.shared_with)
      and (p_person is null or r.person_id = p_person)
      and (p_since is null or r.updated_at > p_since)
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select church_id, auth.uid(), current_via(), 'read', 'prayer_requests', id, person_id from rows
  )
  select * from rows;
end $$;

create or replace function public.read_pressure_points(p_person uuid default null, p_since timestamptz default null)
returns setof public.pressure_points
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select r.* from pressure_points r
    where r.church_id = my_church_id()
      and can_read_sensitive(r.author_pastor, r.shared_with)
      and (p_person is null or r.person_id = p_person)
      and (p_since is null or r.updated_at > p_since)
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select church_id, auth.uid(), current_via(), 'read', 'pressure_points', id, person_id from rows
  )
  select * from rows;
end $$;

create or replace function public.read_private_notes(p_person uuid default null, p_since timestamptz default null)
returns setof public.private_notes
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select r.* from private_notes r
    where r.church_id = my_church_id()
      and can_read_sensitive(r.author_pastor, r.shared_with)
      and (p_person is null or r.person_id = p_person)
      and (p_since is null or r.updated_at > p_since)
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select church_id, auth.uid(), current_via(), 'read', 'private_notes', id, person_id from rows
  )
  select * from rows;
end $$;

revoke execute on function public.read_prayer_requests(uuid, timestamptz),
  public.read_pressure_points(uuid, timestamptz), public.read_private_notes(uuid, timestamptz) from public, anon;
grant execute on function public.read_prayer_requests(uuid, timestamptz),
  public.read_pressure_points(uuid, timestamptz), public.read_private_notes(uuid, timestamptz) to authenticated;

-- UPDATE/DELETE ... WHERE id = x needs SELECT on the columns in the WHERE.
-- Grant only non-content columns; RLS still limits rows to author/shared.
grant select (id, church_id, person_id, author_pastor, shared_with, created_at, updated_at)
  on public.prayer_requests, public.pressure_points, public.private_notes to authenticated;
