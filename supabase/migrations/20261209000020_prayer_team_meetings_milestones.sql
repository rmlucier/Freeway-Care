-- Freeway Care · step 18b: prayer team sharing, meetings (logged, not booked), spiritual milestones. §10d.3–5

-- ── Prayer team: trusted members who get requests by text or a weekly digest. Not app users. ──
create table public.prayer_team (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id) default public.my_church_id(),
  name text not null,
  phone_e164 text, email text,
  active bool not null default true,
  created_at timestamptz not null default now()
);
alter table public.prayer_team enable row level security;
create policy prayer_team_read on public.prayer_team for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy prayer_team_admin on public.prayer_team for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());

-- What was shared, exactly, at what privacy, with the person's permission. A snapshot, so the request itself stays private.
create table public.prayer_shares (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  prayer_id uuid not null references public.prayer_requests(id) on delete cascade,
  pastor_id uuid not null references public.pastors(id),
  kind text not null default 'request' check (kind in ('request','praise')),
  privacy text not null check (privacy in ('name_request','first_name','anonymous')),
  permission_confirmed bool not null check (permission_confirmed),   -- asked the person, this time
  text_shared text not null,
  shared_at timestamptz not null default now()
);
alter table public.prayer_shares enable row level security;
create policy prayer_shares_own on public.prayer_shares for select to authenticated using (pastor_id = auth.uid());
revoke insert, update, delete on public.prayer_shares from anon, authenticated;   -- only through share_prayer()

-- Author (or a pastor it was shared with) shares a request or a praise report with the prayer team.
-- Requires permission_confirmed every time. Audited like any sensitive read.
create or replace function public.share_prayer(p_prayer uuid, p_privacy text, p_permission bool, p_kind text default 'request', p_wording text default null)
returns table (share_id uuid, text_shared text, phones text[], emails text[])
language plpgsql security definer set search_path = public as $$
declare r prayer_requests; p people; who text; body text; sid uuid;
begin
  if not coalesce(p_permission, false) then
    raise exception 'ask them first: sharing with the prayer team needs their permission each time' using errcode = 'check_violation';
  end if;
  if p_privacy not in ('name_request','first_name','anonymous') then raise exception 'bad privacy' using errcode = 'check_violation'; end if;
  if p_kind not in ('request','praise') then raise exception 'bad kind' using errcode = 'check_violation'; end if;
  select * into r from prayer_requests where id = p_prayer and church_id = my_church_id() and can_read_sensitive(author_pastor, shared_with);
  if r.id is null then raise exception 'no such prayer request' using errcode = 'insufficient_privilege'; end if;
  if p_kind = 'praise' and r.status <> 'answered' then raise exception 'a praise report is for an answered prayer' using errcode = 'check_violation'; end if;
  select * into p from people where id = r.person_id;
  if is_minor(p.id) and p_privacy <> 'anonymous' then
    raise exception 'requests for minors go to the team anonymously' using errcode = 'check_violation';
  end if;
  who := case p_privacy when 'name_request' then concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)
                        when 'first_name' then coalesce(p.nickname, p.first_name) else 'Someone in our church' end;
  body := case when p_kind = 'praise'
    then 'Praise report: ' || who || ' — ' || coalesce(nullif(trim(p_wording), ''), r.how_god_provided, 'God answered.')
    else 'Please pray: ' || who || ' — ' || coalesce(nullif(trim(p_wording), ''), r.request) end;
  insert into prayer_shares (church_id, prayer_id, pastor_id, kind, privacy, permission_confirmed, text_shared)
  values (r.church_id, r.id, auth.uid(), p_kind, p_privacy, true, body) returning id into sid;
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (r.church_id, auth.uid(), current_via(), 'read', 'prayer_requests', r.id, r.person_id);
  return query select sid, body,
    (select coalesce(array_agg(phone_e164), '{}') from prayer_team where church_id = r.church_id and active and phone_e164 is not null),
    (select coalesce(array_agg(email), '{}') from prayer_team where church_id = r.church_id and active and email is not null);
end $$;

-- This week's shares (mine), as a digest the pastor can email to the team.
create or replace function public.prayer_digest(p_days int default 7)
returns text
language sql stable security invoker set search_path = public as $$
  select coalesce(string_agg(text_shared, E'\n\n' order by kind desc, shared_at), '')
  from prayer_shares where pastor_id = auth.uid() and shared_at > now() - make_interval(days => p_days)
$$;

-- Answered prayers that were shared as requests but have no praise report yet: the team should hear.
create or replace function public.praise_reports_due()
returns table (prayer_id uuid, person text, privacy text, answered_on date)
language sql stable security definer set search_path = public as $$
  select r.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
         (select s.privacy from prayer_shares s where s.prayer_id = r.id and s.kind = 'request' order by s.shared_at desc limit 1),
         r.answered_on
  from prayer_requests r join people p on p.id = r.person_id
  where r.church_id = my_church_id() and r.author_pastor = auth.uid() and r.status = 'answered'
    and exists (select 1 from prayer_shares s where s.prayer_id = r.id and s.kind = 'request')
    and not exists (select 1 from prayer_shares s where s.prayer_id = r.id and s.kind = 'praise')
$$;
revoke execute on function public.share_prayer(uuid, text, bool, text, text), public.praise_reports_due() from public, anon;
grant execute on function public.share_prayer(uuid, text, bool, text, text), public.prayer_digest(int), public.praise_reports_due() to authenticated;

-- ── Meetings: logged, never booked. The app never sends booking links. ──
create table public.meetings (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  pastor_id uuid not null default auth.uid() references public.pastors(id),
  kind text not null check (kind in ('coffee','at_church','home_visit','meal','hospital','other')),
  place text,
  met_at timestamptz not null default now(),
  planned bool not null default false,       -- on the calendar, not yet happened
  source text not null default 'app' check (source in ('app','claude','calendar')),
  created_at timestamptz not null default now()
);
create index meetings_person on public.meetings (person_id, met_at desc);
create trigger meetings_church before insert or update of person_id on public.meetings
  for each row execute function public.set_church_from_person();
alter table public.meetings enable row level security;
create policy meetings_read on public.meetings for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy meetings_write on public.meetings for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral() and pastor_id = auth.uid())
  with check (church_id = public.my_church_id() and public.is_pastoral() and pastor_id = auth.uid());

-- A meeting that happened is a real, in-person conversation for the rhythm engine and Care Level.
create or replace function public.meeting_contact() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not new.planned and new.met_at <= now() + interval '1 hour'
     and (tg_op = 'INSERT' or old.planned) then
    insert into contact_events (church_id, person_id, pastor_id, channel, direction, source, occurred_at)
    values (new.church_id, new.person_id, new.pastor_id, 'in_person',
            'out', case when new.source = 'claude' then 'claude' else 'manual' end, new.met_at);
  end if;
  return new;
end $$;
create trigger meetings_contact after insert or update of planned on public.meetings
  for each row execute function public.meeting_contact();

create or replace function public.last_meeting(p_person uuid)
returns table (met_at timestamptz, kind text, place text, pastor text, upcoming timestamptz)
language sql stable security invoker set search_path = public as $$
  select (select m.met_at from meetings m where m.person_id = p_person and not m.planned order by m.met_at desc limit 1),
         (select m.kind from meetings m where m.person_id = p_person and not m.planned order by m.met_at desc limit 1),
         (select m.place from meetings m where m.person_id = p_person and not m.planned order by m.met_at desc limit 1),
         (select pa.name from meetings m join pastors pa on pa.id = m.pastor_id where m.person_id = p_person and not m.planned order by m.met_at desc limit 1),
         (select min(m.met_at) from meetings m where m.person_id = p_person and m.planned and m.met_at > now())
$$;
grant execute on function public.last_meeting(uuid) to authenticated;

-- ── Spiritual milestones ──
alter table public.people add column if not exists mentorship_started_on date;
create or replace function public.set_mentorship_milestone() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.kind = 'paul_timothy' and new.status = 'active' then
    update people set mentorship_started_on = coalesce(mentorship_started_on, new.started_on, current_date) where id = new.mentee_id;
  end if;
  return new;
end $$;
create trigger mentorships_milestone after insert or update of status on public.mentorships
  for each row execute function public.set_mentorship_milestone();

-- Anniversaries in the next N days: "A year ago today Sam got baptized." My people unless p_all (admin).
create or replace function public.milestones_upcoming(p_days int default 14, p_all bool default false)
returns table (person_id uuid, name text, milestone text, on_date date, years int)
language sql stable security definer set search_path = public as $$
  with p as (
    select * from people
    where church_id = my_church_id() and is_pastoral() and status not in ('moved','left','deceased')
      and (assigned_pastor = auth.uid() or (p_all and is_admin()))
  ), m as (
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as nm, x.label, x.d
    from p cross join lateral (values ('came to faith', p.salvation_on), ('baptized', p.baptized_on), ('joined Freeway', p.joined_on),
                                      ('first visit', p.first_visit_on), ('first served', p.first_served_on),
                                      ('started with their Paul', p.mentorship_started_on)) x(label, d)
    where x.d is not null and x.d < current_date - 300
  ), n as (
    select m.*, (m.d + make_interval(years => extract(year from age(current_date, m.d))::int))::date as this_year from m
  ), nx as (
    select n.*, case when n.this_year < current_date then (n.this_year + interval '1 year')::date else n.this_year end as next_on from n
  )
  select nx.id, nx.nm, nx.label, nx.next_on, extract(year from age(nx.next_on, nx.d))::int
  from nx where nx.next_on between current_date and current_date + p_days
  order by nx.next_on, nx.nm
$$;
grant execute on function public.milestones_upcoming(int, bool) to authenticated;
