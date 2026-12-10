-- Freeway Care · step 18d: leader care (§10d.7) and the monthly board snapshot (§10d.8)
-- Leaders get a check-in about *them*, not their ministry. Burnout signals are private to pastors.
-- The board snapshot is counts only: no names, no individual Care Levels.

-- ── Who's a leader, and what they carry ─────────────────────────────────────
-- Roles: leads a group/team, serves on a team, Paul to someone, care volunteer, marked leader by a pastor.
create or replace function public.leader_roles(p uuid) returns text[]
language sql stable security definer set search_path = public as $$
  select array_remove(array[
      case when x.is_leader then 'leader' end,
      case when x.care_volunteer then 'care volunteer' end] ||
    coalesce((select array_agg(case when (gm.role = 'leader' or g.leader_person_id = p)
                                    then 'leads ' || g.name else 'serves on ' || g.name end order by g.name)
              from groups g left join group_members gm on gm.group_id = g.id and gm.person_id = p
              where not g.archived and (g.leader_person_id = p or gm.role = 'leader' or (gm.person_id = p and g.kind = 'serve_team'))), '{}') ||
    coalesce((select array_agg('Paul to ' || coalesce(t.nickname, t.first_name))
              from mentorships m join people t on t.id = m.mentee_id
              where m.mentor_id = p and m.status = 'active' and m.kind = 'paul_timothy'), '{}'),
    null)
  from people x where x.id = p
$$;

-- Leaders = anyone with a role beyond simply serving on a team.
create or replace function public.leader_care(p_mine_only bool default false)
returns table (person_id uuid, name text, phone text, roles text[], last_contact timestamptz, due bool,
               signals text[], opener text)
language sql stable security definer set search_path = public as $$
  with l as (
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as name, p.phone_e164, p.assigned_pastor,
           leader_roles(p.id) as roles
    from people p
    where p.church_id = my_church_id() and not p.exclude_from_care and p.status not in ('moved','left','deceased')
      and (p.birthdate is null or age_years(p.birthdate) >= 18)
  ), lead as (
    select * from l where exists (select 1 from unnest(l.roles) r where r not like 'serves on %')
  ), sig as (
    select lead.id,
      array_remove(array[
        case when exists (select 1 from unnest(lead.roles) r where r like 'serves on %' or r like 'leads %')
              and (select count(distinct a.service_date) from attendance a
                   where a.person_id = lead.id and a.service_date > current_date - 56) >= 8
             then 'Here and serving every Sunday for 8+ weeks, no break' end,
        case when cardinality(lead.roles) >= 2 then format('Carrying %s roles', cardinality(lead.roles)) end,
        case when (select count(*) from contact_events c where c.person_id = lead.id and c.direction = 'in'
                     and c.occurred_at between now() - interval '120 days' and now() - interval '30 days') >= 3
              and (select count(*) from contact_events c where c.person_id = lead.id and c.direction = 'in'
                     and c.occurred_at > now() - interval '30 days') * 2
                  < (select count(*) from contact_events c where c.person_id = lead.id and c.direction = 'in'
                     and c.occurred_at between now() - interval '120 days' and now() - interval '30 days') / 3.0
             then 'Replying less than usual' end], null) as signals,
      (select max(c.occurred_at) from contact_events c where c.person_id = lead.id and c.direction = 'out') as last_out
    from lead
  )
  select lead.id, lead.name, lead.phone_e164, lead.roles, sig.last_out,
         sig.last_out is null or sig.last_out < now() - interval '14 days',
         sig.signals,
         (array['How are you doing with everything? Not the ministry, you.',
                'Been thinking about you. How''s your soul these days?',
                'You carry a lot around here. How are you really doing?'])[1 + abs(hashtext(lead.id::text || current_date::text)) % 3]
  from lead join sig on sig.id = lead.id
  where is_pastoral() and (not p_mine_only or lead.assigned_pastor = auth.uid()
                           or (lead.assigned_pastor is null and is_admin()))
$$;

-- Today card: up to 2 leaders due a check-in (14-day rhythm), the ones carrying the most first.
create or replace function public.leader_checkins(p_limit int default 2)
returns table (person_id uuid, name text, phone text, roles text[], signals text[], opener text)
language sql stable security definer set search_path = public as $$
  select lc.person_id, lc.name, lc.phone, lc.roles, lc.signals, lc.opener from leader_care(true) lc
  where lc.due and not exists (select 1 from snoozes s where s.person_id = lc.person_id and s.pastor_id = auth.uid() and s.until >= current_date)
  order by cardinality(lc.signals) desc, lc.last_contact nulls first
  limit p_limit
$$;

-- ── Board snapshot (monthly, counts only) ───────────────────────────────────
create table public.board_snapshots (
  church_id uuid not null references public.churches(id),
  month date not null,                         -- first day of the month reported
  data jsonb not null,
  created_at timestamptz not null default now(),
  primary key (church_id, month)
);
alter table public.board_snapshots enable row level security;
create policy board_admin_read on public.board_snapshots for select to authenticated
  using (church_id = public.my_church_id() and public.is_admin());

create or replace function public.board_snapshot(p_month date default null)
returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare
  ch uuid := my_church_id();
  m0 date := date_trunc('month', coalesce(p_month, current_date - interval '1 month'))::date;
  m1 date := (date_trunc('month', coalesce(p_month, current_date - interval '1 month')) + interval '1 month')::date;
  net jsonb; prev jsonb; d jsonb; oor int;
begin
  if not is_admin() then raise exception 'the board snapshot is for the admin pastor' using errcode = 'insufficient_privilege'; end if;
  net := network_overview();
  oor := coalesce((net->'out_of_reach'->>'count')::int, 0);
  select data into prev from board_snapshots where church_id = ch and month = (m0 - interval '1 month')::date;
  with pool as (select p.* from people p where p.church_id = ch and in_care_pool(p)),
  cohort as (select p.id from people p where p.church_id = ch and p.first_visit_on >= m0 - 42 and p.first_visit_on < m1 - 42)
  select jsonb_build_object(
    'month', to_char(m0, 'FMMonth YYYY'),
    'people_in_care', (select count(*) from pool),
    'in_a_group_or_team', (select count(*) from pool where exists (select 1 from group_members gm join groups g on g.id = gm.group_id
                                                                   where gm.person_id = pool.id and not g.archived)),
    'people_with_a_paul', (select count(distinct mentee_id) from mentorships where church_id = ch and status = 'active' and kind = 'paul_timothy'),
    'active_mentorships', (select count(*) from mentorships where church_id = ch and status = 'active'),
    'mentoring_generations', coalesce((select max((g->>'depth')::int) from jsonb_array_elements(net->'generations') g), 0),
    'real_conversations', (select count(distinct (c.person_id, c.occurred_at::date)) from contact_events c
                           where c.church_id = ch and c.occurred_at >= m0 and c.occurred_at < m1
                             and c.channel in ('sms','call','in_person','video') and c.source <> 'batch_send'),
    'care_tasks_completed', (select count(*) from care_tasks where church_id = ch and status = 'done' and done_on >= m0 and done_on < m1),
    'meal_trains', (select count(*) from care_tasks where church_id = ch and kind = 'meal_train' and status <> 'cancelled'
                      and exists (select 1 from care_task_slots s where s.task_id = care_tasks.id and s.slot_date >= m0 and s.slot_date < m1)),
    'prayers_answered', (select count(*) from prayer_requests where church_id = ch and answered_on >= m0 and answered_on < m1),
    'testimonies_shared_with_permission', (select count(*) from prayer_requests where church_id = ch and testimony_ok
                                             and answered_on >= m0 and answered_on < m1),
    'new_guests', (select count(*) from people where church_id = ch and first_visit_on >= m0 and first_visit_on < m1),
    'guests_six_weeks_ago', (select count(*) from cohort),
    'of_those_still_connected', (select count(*) from cohort c where
        (select count(*) from attendance a join people p on p.id = c.id
          where a.person_id = c.id and a.service_date between p.first_visit_on and p.first_visit_on + 42) >= 3
        or exists (select 1 from group_members gm where gm.person_id = c.id)),
    'out_of_reach', oor,
    'out_of_reach_change', case when prev ? 'out_of_reach' then oor - (prev->>'out_of_reach')::int end
  ) into d;
  insert into board_snapshots (church_id, month, data) values (ch, m0, d)
  on conflict (church_id, month) do update set data = excluded.data, created_at = now();
  return d;
end $$;

revoke execute on function public.leader_roles(uuid), public.leader_care(bool), public.leader_checkins(int), public.board_snapshot(date) from public, anon;
grant execute on function public.leader_roles(uuid), public.leader_care(bool), public.leader_checkins(int), public.board_snapshot(date) to authenticated;
