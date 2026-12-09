-- Freeway Care · Claude connector support (§11): per-pastor tokens, quick notes,
-- audit on every person-data write (so every Claude write lands in audit_log).

-- ── Connector tokens ───────────────────────────────────────────────────────
-- Only the SHA-256 of a token is stored. The plaintext is shown once at issue.
create table public.mcp_tokens (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid references public.pastors(id) on delete cascade,   -- null for muse
  kind text not null check (kind in ('claude','muse')),
  token_hash text not null unique,
  label text,
  created_at timestamptz not null default now(),
  last_used_at timestamptz,
  revoked_at timestamptz,
  check (kind = 'muse' or pastor_id is not null)
);
alter table public.mcp_tokens enable row level security;
-- Admin can list and revoke; nobody reads hashes through the API except admin.
create policy mcp_tokens_admin on public.mcp_tokens for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());

-- Admin issues a Claude token for a pastor. Returns the plaintext once.
create or replace function public.issue_mcp_token(p_pastor uuid, p_label text default null)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare tok text; c uuid;
begin
  -- Allowed for: the admin in the app, or Roy in the Supabase SQL editor (session_user = postgres).
  if auth.uid() is not null then
    if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  elsif session_user not in ('postgres', 'supabase_admin') then
    raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  select church_id into c from pastors where id = p_pastor and active;
  if c is null or (auth.uid() is not null and c <> my_church_id()) then raise exception 'unknown pastor'; end if;
  tok := 'fwc_' || encode(gen_random_bytes(32), 'hex');
  insert into mcp_tokens (church_id, pastor_id, kind, token_hash, label)
  values (c, p_pastor, 'claude', encode(digest(tok, 'sha256'), 'hex'), p_label);
  return tok;
end $$;
revoke execute on function public.issue_mcp_token(uuid, text) from public, anon;
grant execute on function public.issue_mcp_token(uuid, text) to authenticated;

-- ── Quick notes (§9 screen 2) ──────────────────────────────────────────────
-- Raw notes often hold sensitive things before they're filed ("his dad has cancer"),
-- so they're treated like private notes: author-only unless shared, audited reads.
create table public.quick_notes (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid references public.people(id) on delete cascade,     -- null = not matched yet
  author_pastor uuid not null references public.pastors(id) on delete cascade,
  body text not null,
  source text not null default 'app' check (source in ('app','widget','claude')),
  filed_at timestamptz,
  shared_with uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on public.quick_notes (author_pastor, filed_at);
create index on public.quick_notes (person_id);

create or replace function public.set_church_for_note() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.person_id is not null then
    select church_id into new.church_id from people where id = new.person_id;
  else
    new.church_id := coalesce(my_church_id(), new.church_id);
  end if;
  return new;
end $$;
create trigger quick_notes_church before insert or update of person_id on public.quick_notes
  for each row execute function public.set_church_for_note();
create trigger quick_notes_author before insert or update on public.quick_notes
  for each row execute function public.set_author();

alter table public.quick_notes enable row level security;
alter table public.quick_notes force row level security;
create policy quick_notes_read on public.quick_notes for select to authenticated
  using (church_id = public.my_church_id() and public.can_read_sensitive(author_pastor, shared_with));
create policy quick_notes_insert on public.quick_notes for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastoral() and author_pastor = auth.uid());
create policy quick_notes_update on public.quick_notes for update to authenticated
  using (church_id = public.my_church_id() and author_pastor = auth.uid())
  with check (author_pastor = auth.uid());
create policy quick_notes_delete on public.quick_notes for delete to authenticated
  using (church_id = public.my_church_id() and author_pastor = auth.uid());
revoke select on public.quick_notes from authenticated, anon;
grant select (id, church_id, person_id, author_pastor, shared_with, filed_at, created_at, updated_at)
  on public.quick_notes to authenticated;

create or replace function public.read_quick_notes(p_person uuid default null, p_since timestamptz default null,
                                                   p_unfiled_only bool default false)
returns setof public.quick_notes
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select r.* from quick_notes r
    where r.church_id = my_church_id()
      and can_read_sensitive(r.author_pastor, r.shared_with)
      and (p_person is null or r.person_id = p_person)
      and (p_since is null or r.updated_at > p_since)
      and (not p_unfiled_only or r.filed_at is null)
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select church_id, auth.uid(), current_via(), 'read', 'quick_notes', id, person_id from rows
  )
  select * from rows;
end $$;
revoke execute on function public.read_quick_notes(uuid, timestamptz, bool) from public, anon;
grant execute on function public.read_quick_notes(uuid, timestamptz, bool) to authenticated;

-- ── Audit every write to person data ───────────────────────────────────────
-- Generic version: works for tables without an `id` or `person_id` column.
create or replace function public.audit_row() returns trigger
language plpgsql security definer set search_path = public as $$
declare j jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
begin
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values ((j->>'church_id')::uuid, auth.uid(), current_via(), lower(tg_op), tg_table_name,
          (j->>'id')::uuid, coalesce(j->>'person_id', j->>'person_a')::uuid);
  return null;
end $$;

do $$
declare t text;
begin
  foreach t in array array['quick_notes','people','households','threads','thread_members',
    'work','life_goals','dreams','bible_reading','relationships','gifts_skills','interests',
    'promises','commitments','life_events','connections','group_members','contact_events','snoozes',
    'data_requests','mcp_tokens'] loop
    execute format('create trigger %I_audit after insert or update or delete on public.%I
                      for each row execute function public.audit_row()', t, t);
  end loop;
end $$;

-- Next occurrence of a birthday/anniversary (Feb 29 → Feb 28 in non-leap years).
create or replace function public.next_occurrence(d date) returns date
language sql stable as $$
  select case when d is null then null else (
    select case when this_year >= current_date then this_year
                else (make_date(extract(year from current_date)::int + 1, extract(month from d)::int, 1)
                      + (least(extract(day from d)::int,
                               extract(day from (make_date(extract(year from current_date)::int + 1, extract(month from d)::int, 1)
                                                 + interval '1 month - 1 day'))::int) - 1))::date end
    from (select (make_date(extract(year from current_date)::int, extract(month from d)::int, 1)
                  + (least(extract(day from d)::int,
                           extract(day from (make_date(extract(year from current_date)::int, extract(month from d)::int, 1)
                                             + interval '1 month - 1 day'))::int) - 1))::date as this_year) x) end
$$;
