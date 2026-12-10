-- Freeway Care · step 21: integrations (SPEC §10). Google Calendar meetings (through Claude's calendar
-- connector), planned meetings quiet the picks, PCO Workflows cards for guests unconnected at 6 weeks.
-- Block Scheduling needs no code: Claude moves items with both connectors (board_items tool).

-- ── Google Calendar → meetings ──────────────────────────────────────────────
alter table public.meetings add column if not exists calendar_event_id text;
create unique index if not exists meetings_calendar_event on public.meetings (pastor_id, calendar_event_id) where calendar_event_id is not null;

-- A planned meeting counts as upcoming contact: no "text them" pick in the days before (§10d.4).
create or replace function public.meeting_quiets_picks() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.planned and new.met_at > now() then
    insert into snoozes (church_id, person_id, pastor_id, until, reason)
    values (new.church_id, new.person_id, new.pastor_id, (new.met_at at time zone 'UTC')::date, 'meeting planned')
    on conflict (person_id, pastor_id) do update set until = greatest(snoozes.until, excluded.until),
      reason = case when excluded.until >= snoozes.until then 'meeting planned' else snoozes.reason end;
  end if;
  return new;
end $$;
create trigger meetings_quiet after insert or update of planned, met_at on public.meetings
  for each row execute function public.meeting_quiets_picks();

-- Match calendar events to my people: attendee email, or a full name / unique first name in the title.
create or replace function public.match_calendar_people(p_title text, p_emails text[])
returns table (person_id uuid, name text, how text)
language sql stable security definer set search_path = public as $$
  with mine as (
    select p.id, p.first_name, p.nickname, p.last_name, lower(p.email) as email,
           lower(concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)) as full1,
           lower(concat_ws(' ', p.first_name, p.last_name)) as full2
    from people p where p.church_id = my_church_id() and is_pastoral() and p.status not in ('deceased')
  ), by_email as (
    select m.id, 'email' as how from mine m where m.email is not null and m.email = any(select lower(e) from unnest(p_emails) e)
  ), by_full as (
    select m.id, 'name' from mine m
    where m.last_name is not null and (lower(p_title) ~ ('\m' || regexp_replace(m.full1, '([.^$*+?()\[\]{}|\\])', '\\\1', 'g') || '\M')
                                    or lower(p_title) ~ ('\m' || regexp_replace(m.full2, '([.^$*+?()\[\]{}|\\])', '\\\1', 'g') || '\M'))
  ), by_first as (
    select m.id, 'first name' from mine m
    where lower(p_title) ~ ('\m' || lower(coalesce(m.nickname, m.first_name)) || '\M')
      and (select count(*) from mine x where lower(coalesce(x.nickname, x.first_name)) = lower(coalesce(m.nickname, m.first_name))
             and exists (select 1 from people q where q.id = x.id and q.assigned_pastor = auth.uid())) = 1
      and exists (select 1 from people q where q.id = m.id and q.assigned_pastor = auth.uid())
  ), hits as (
    select * from by_email union all select * from by_full where not exists (select 1 from by_email)
    union all select * from by_first where not exists (select 1 from by_email) and not exists (select 1 from by_full)
  )
  select distinct on (h.id) h.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), h.how
  from hits h join people p on p.id = h.id
$$;

-- ── PCO Workflows: guests at 6 weeks without connection ─────────────────────
alter table public.churches add column if not exists pco_guest_workflow_id text check (pco_guest_workflow_id ~ '^\d+$');
create table public.pco_workflow_cards (
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  workflow_id text not null,
  pco_card_id text,
  created_at timestamptz not null default now(),
  primary key (person_id, workflow_id)
);
alter table public.pco_workflow_cards enable row level security;
create policy pwc_read on public.pco_workflow_cards for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());

-- Guests whose first visit was 6–12 weeks ago with no group/team and fewer than 3 Sundays. Runs as the
-- DB owner from the admin-only sync tool, so it takes the church explicitly.
create or replace function public.guests_unconnected(p_church uuid)
returns table (person_id uuid, pco_id text, name text, first_visit_on date, sundays int)
language sql stable security definer set search_path = public as $$
  select p.id, p.pco_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), p.first_visit_on,
         (select count(*)::int from attendance a where a.person_id = p.id and a.service_date >= p.first_visit_on)
  from people p
  where p.church_id = p_church and p.pco_id is not null and p.status not in ('moved','left','deceased')
    and p.first_visit_on between current_date - 84 and current_date - 42
    and not exists (select 1 from group_members gm where gm.person_id = p.id)
    and (select count(*) from attendance a where a.person_id = p.id and a.service_date >= p.first_visit_on) < 3
$$;
revoke execute on function public.guests_unconnected(uuid) from public, anon, authenticated;
revoke execute on function public.match_calendar_people(text, text[]) from public, anon;
grant execute on function public.match_calendar_people(text, text[]) to authenticated;
