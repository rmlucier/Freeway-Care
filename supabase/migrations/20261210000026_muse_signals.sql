-- Freeway Care · step 22: Muse signal endpoint + pending queue (SPEC §10, §11 muse_signal token)
-- Muse can only add a pending signal: who + type + date + link. No post text, no DMs.
-- The admin confirms the person match; only then does it become a life event.

alter table public.life_events add column if not exists source_url text check (source_url ~ '^https://');

create table public.pending_signals (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  name text not null check (length(name) between 2 and 80),
  event_type text not null check (event_type in ('baby','engagement','wedding','hospital','surgery','death_in_family','move',
    'new_job','job_loss','graduation','retirement','baptism','salvation','other')),
  event_date date check (event_date between date '2000-01-01' and current_date + 366),
  source_url text check (source_url ~ '^https://' and length(source_url) <= 500),
  suggested_person_id uuid references public.people(id) on delete set null,
  status text not null default 'pending' check (status in ('pending','confirmed','dismissed')),
  person_id uuid references public.people(id) on delete cascade,
  life_event_id uuid references public.life_events(id) on delete set null,
  decided_by uuid references public.pastors(id),
  created_at timestamptz not null default now(),
  decided_at timestamptz
);
create index on public.pending_signals (church_id, status, created_at desc);
alter table public.pending_signals enable row level security;
create policy ps_admin_read on public.pending_signals for select to authenticated
  using (church_id = public.my_church_id() and public.is_admin());
-- No insert/update policies: Muse writes through muse_add_signal (owner), the admin decides through the functions below.

-- Called by the connector for a muse token only (runs as the DB owner, church from the token).
create or replace function public.muse_add_signal(p_church uuid, p_name text, p_type text, p_date date, p_url text)
returns uuid language plpgsql security definer set search_path = public as $$
declare id uuid; sug uuid;
begin
  select (array_agg(p.id))[1] into sug from people p
  where p.church_id = p_church and p.status not in ('deceased')
    and lower(concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)) = lower(trim(p_name))
  having count(*) = 1;
  perform set_config('app.via', 'muse', true);
  insert into pending_signals (church_id, name, event_type, event_date, source_url, suggested_person_id)
  values (p_church, trim(p_name), p_type, p_date, p_url, sug) returning pending_signals.id into id;
  insert into audit_log (church_id, actor, via, action, table_name, row_id) values (p_church, null, 'muse', 'insert', 'pending_signals', id);
  return id;
end $$;
revoke execute on function public.muse_add_signal(uuid, text, text, date, text) from public, anon, authenticated;

create or replace function public.confirm_signal(p_signal uuid, p_person uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare s pending_signals; who uuid; le uuid;
begin
  select * into s from pending_signals where id = p_signal and church_id = my_church_id() for update;
  if s.id is null or not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if s.status <> 'pending' then raise exception 'already %', s.status using errcode = 'check_violation'; end if;
  who := coalesce(p_person, s.suggested_person_id);
  if who is null or not exists (select 1 from people where id = who and church_id = s.church_id) then
    raise exception 'which person? no confident match' using errcode = 'check_violation';
  end if;
  insert into life_events (church_id, person_id, author_pastor, event_type, event_date, source, source_url)
  values (s.church_id, who, auth.uid(), s.event_type, coalesce(s.event_date, s.created_at::date), 'muse', s.source_url)
  returning id into le;
  update pending_signals set status = 'confirmed', person_id = who, life_event_id = le, decided_by = auth.uid(), decided_at = now()
  where id = s.id;
  return le;
end $$;

create or replace function public.dismiss_signal(p_signal uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  update pending_signals set status = 'dismissed', decided_by = auth.uid(), decided_at = now()
  where id = p_signal and church_id = my_church_id() and status = 'pending';
end $$;

-- Token for Muse (Roy, in the SQL editor or as admin in the app). Shown once; only the hash is kept.
create or replace function public.issue_muse_token(p_label text default 'Muse', p_church uuid default null)
returns text language plpgsql security definer set search_path = public, extensions as $$
declare tok text; c uuid;
begin
  if auth.uid() is not null then
    if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
    c := my_church_id();
  elsif session_user in ('postgres', 'supabase_admin') then
    c := coalesce(p_church, (select min(id::text)::uuid from churches having count(*) = 1));
    if c is null then raise exception 'more than one church: pass p_church'; end if;
  else raise exception 'admin only' using errcode = 'insufficient_privilege';
  end if;
  tok := 'fwm_' || encode(gen_random_bytes(32), 'hex');
  insert into mcp_tokens (church_id, pastor_id, kind, token_hash, label)
  values (c, null, 'muse', encode(digest(tok, 'sha256'), 'hex'), p_label);
  return tok;
end $$;

revoke execute on function public.confirm_signal(uuid, uuid), public.dismiss_signal(uuid), public.issue_muse_token(text, uuid) from public, anon;
grant execute on function public.confirm_signal(uuid, uuid), public.dismiss_signal(uuid), public.issue_muse_token(text, uuid) to authenticated;
