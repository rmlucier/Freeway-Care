-- Freeway Care · the whole list, all week (Roy, 2026-12-23).
-- 1. Nobody counts adults on Sundays, so nothing guesses who was or wasn't there. A dad's row in `attendance` only means
--    his kid was checked in. Lists, reasons, Care Level and rings use contact history and "Comes:" (attend_pattern).
-- 2. Monday's full list carries through the week until each person is reached, skipped or snoozed.
-- 3. A pastor puts people on his own list and takes them off; one swipe each, with exact undo.

-- ── My list ────────────────────────────────────────────────────────────────
alter table public.people
  add column list_decided_at timestamptz,   -- the pastor swiped on this person; the PCO sync never re-assigns them
  add column list_undo jsonb;               -- how the row looked before the last swipe

-- on: assigned to me and in the care pool for good. off: assigned to no one, still in the directory.
-- archive: out of everything. kid: under 16. woman: gender filled in, off a man's list.
-- p_decided = false puts someone on the list but still shows them in the swipe deck.
create or replace function public.sort_my_list(p_person uuid, p_choice text, p_decided bool default true) returns void
language plpgsql security definer set search_path = public as $$
declare me pastors%rowtype; p people%rowtype;
begin
  select * into me from pastors where id = auth.uid() and active;
  if me.id is null or not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  if p_choice is null or p_choice not in ('on','off','archive','kid','woman','undo') then
    raise exception 'on, off, archive, kid, woman or undo' using errcode = 'check_violation';
  end if;
  select * into p from people where id = p_person and church_id = me.church_id for update;
  if not found then raise exception 'no such person' using errcode = 'no_data_found'; end if;
  if p.assigned_pastor is distinct from me.id and p.assigned_pastor is not null and not is_admin() then
    raise exception 'on another pastor''s list' using errcode = 'insufficient_privilege';
  end if;
  if p_choice = 'archive' and not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;

  if p_choice = 'undo' then
    if p.list_undo is null then raise exception 'nothing to undo' using errcode = 'check_violation'; end if;
    update people set
      assigned_pastor = (p.list_undo->>'assigned_pastor')::uuid, gender = p.list_undo->>'gender',
      triage = p.list_undo->>'triage', triaged_at = (p.list_undo->>'triaged_at')::timestamptz,
      triaged_by = (p.list_undo->>'triaged_by')::uuid, archived_at = (p.list_undo->>'archived_at')::timestamptz,
      care_confirmed_at = (p.list_undo->>'care_confirmed_at')::timestamptz,
      list_decided_at = (p.list_undo->>'list_decided_at')::timestamptz,
      birthdate = (p.list_undo->>'birthdate')::date, estimated_birthdate = (p.list_undo->>'estimated_birthdate')::date,
      kid_age_unknown = (p.list_undo->>'kid_age_unknown')::bool, list_undo = null
    where id = p.id;
    return;
  end if;

  update people set list_undo = jsonb_build_object('assigned_pastor', p.assigned_pastor, 'gender', p.gender,
      'triage', p.triage, 'triaged_at', p.triaged_at, 'triaged_by', p.triaged_by, 'archived_at', p.archived_at,
      'care_confirmed_at', p.care_confirmed_at, 'list_decided_at', p.list_decided_at, 'birthdate', p.birthdate,
      'estimated_birthdate', p.estimated_birthdate, 'kid_age_unknown', p.kid_age_unknown),
    list_decided_at = case when p_decided then now() else p.list_decided_at end
  where id = p.id;

  if p_choice = 'on' then
    if p.archived_at is not null or p.exclude_from_care then
      raise exception 'archived or kept off care lists; bring them back first' using errcode = 'check_violation';
    end if;
    update people set assigned_pastor = me.id, gender = coalesce(p.gender, me.gender),
      care_confirmed_at = coalesce(p.care_confirmed_at, now()), triage = coalesce(p.triage, 'keep'),
      triaged_at = coalesce(p.triaged_at, now()), triaged_by = coalesce(p.triaged_by, me.id) where id = p.id;
  elsif p_choice = 'off' then
    update people set assigned_pastor = null where id = p.id;
  elsif p_choice = 'archive' then
    update people set archived_at = now(), triage = 'archive', triaged_at = now(), triaged_by = me.id,
      care_confirmed_at = null where id = p.id;
  elsif p_choice = 'kid' then
    perform set_under_16(p.id);
  else   -- woman: goes to the pastor who cares for women, as the PCO import does
    update people set gender = 'f', assigned_pastor = (select x.id from pastors x where x.church_id = me.church_id and x.active
      and x.role in ('admin','pastor') and x.gender = 'f' order by x.created_at limit 1) where id = p.id;
  end if;
end $$;
revoke execute on function public.sort_my_list(uuid, text, bool) from public, anon;
grant execute on function public.sort_my_list(uuid, text, bool) to authenticated;

-- The swipe deck: everyone who could be one of my guys and I haven't decided on. Unknown gender is included, because
-- the PCO import assigns by gender and so skipped them. On my list first, then likeliest to be around.
create or replace function public.my_list_deck(p_limit int default 30)
returns table (id uuid, name text, photo_url text, household text, reasons text[], on_my_list bool, remaining int, my_count int)
language plpgsql stable security definer set search_path = public as $$
declare me pastors%rowtype;
begin
  select * into me from pastors where pastors.id = auth.uid() and active;
  if me.id is null or not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  return query
  with d as (
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as name, p.photo_url, l.score, l.last_seen,
           (select string_agg(coalesce(o.nickname, o.first_name), ', ') from people o
             where o.household_id = p.household_id and o.id <> p.id) as household,
           case when p.birthdate is not null then array['age ' || age_years(p.birthdate)] else array['no birthday on file'] end || l.reasons as reasons,
           coalesce(p.assigned_pastor = me.id and in_care_pool(p), false) as mine
    from people p, lateral person_life_signs(p) l
    where p.church_id = me.church_id and p.list_decided_at is null and p.archived_at is null and not p.exclude_from_care
      and p.status not in ('moved','left','deceased')
      and coalesce(p.gender, me.gender) is not distinct from me.gender
      and (p.assigned_pastor is null or p.assigned_pastor = me.id)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
  )
  select d.id, d.name, d.photo_url, d.household, d.reasons, d.mine, (count(*) over ())::int,
         (select count(*)::int from people p where p.assigned_pastor = me.id and in_care_pool(p)
            and (p.birthdate is null or age_years(p.birthdate) >= 16))
  from d order by d.mine desc, d.score desc, d.last_seen desc nulls last, d.name
  limit least(greatest(p_limit, 1), 100);
end $$;
revoke execute on function public.my_list_deck(int) from public, anon;
grant execute on function public.my_list_deck(int) to authenticated;

-- People already on a list stay on it. Before this, a dad whose only signal was a kid's check-in fell off after 8 weeks.
update public.people p set care_confirmed_at = now()
 where p.assigned_pastor is not null and p.care_confirmed_at is null and in_care_pool(p)
   and (p.birthdate is null or age_years(p.birthdate) >= 16);

-- ── Who needs contact ──────────────────────────────────────────────────────
-- care_queue: unchanged except that "missed Sundays" is gone.
CREATE OR REPLACE FUNCTION public.care_queue(p_pastor uuid DEFAULT auth.uid())
 RETURNS TABLE(person_id uuid, name text, priority integer, reason text, suggest text, overdue_by integer, unanswered_streak integer, do_not_text boolean)
 LANGUAGE sql
 STABLE
AS $function$
  with base as (
    select p.*,
      (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'out') as last_out,
      (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'in')  as last_in,
      (select max(c.occurred_at) from contact_events c where c.person_id = p.id) as last_any,
      (select count(*) from contact_events c
        where c.person_id = p.id and c.direction = 'out' and c.channel = 'sms'
          and c.occurred_at > coalesce((select max(i.occurred_at) from contact_events i
                                         where i.person_id = p.id and i.direction = 'in'), '-infinity'))::int as streak
    from people p
    where p.assigned_pastor = p_pastor and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
      and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = p_pastor and s.until >= current_date)
  ),
  scored as (
    select b.*,
      coalesce(b.rhythm_days,
               case when b.first_visit_on >= current_date - 42 then 7
                    when b.status = 'edges' then 30 else 14 end) as rhythm,
      (b.last_in is not null and (b.last_out is null or b.last_in > b.last_out)) as waiting,
      exists (select 1 from promises pr where pr.person_id = b.id and pr.status = 'open' and pr.due_on <= current_date) as promise_due,
      exists (select 1 from prayer_requests r where r.person_id = b.id and r.status in ('open','ongoing')
                and r.check_back_on <= current_date) as prayer_due,
      (next_occurrence(nullif(b.birthdate, b.estimated_birthdate)) - current_date between 0 and 1) as birthday,
      exists (select 1 from relationships rl where rl.person_id = b.id
                and (next_occurrence(rl.birthdate) - current_date between 0 and 1
                  or next_occurrence(rl.anniversary) - current_date between 0 and 1
                  or next_occurrence(rl.deceased_on) - current_date between 0 and 1)) as family_date,
      (select le.event_type from life_events le where le.person_id = b.id and le.event_date >= current_date - 14
          and le.event_date <= current_date and (b.last_any is null or b.last_any::date < le.event_date)
        order by le.event_date desc limit 1) as recent_event
    from base b
  )
  select s.id, concat_ws(' ', coalesce(s.nickname, s.first_name), s.last_name),
    case when s.needs_care then 1 when s.waiting then 2 when s.promise_due then 3 when s.prayer_due then 4
         when s.birthday or s.family_date then 5 when s.recent_event is not null then 6 else 8 end,
    case when s.needs_care then 'Needs care. Call first.'
         when s.waiting then 'Replied and is waiting on you'
         when s.promise_due then 'You promised something that''s due'
         when s.prayer_due then 'Prayer check-back is due'
         when s.birthday then 'Birthday today or tomorrow'
         when s.family_date then 'Family date today or tomorrow'
         when s.recent_event is not null then 'Recent ' || replace(s.recent_event, '_', ' ') || ', no contact since'
         when s.streak >= 3 then 'Three texts, no reply. Try calling or catch them Sunday.'
         when s.streak >= 1 then 'No reply to your last text. Try a different angle.'
         when s.last_any is null then 'No contact logged yet'
         else 'Been a while' end,
    case when s.needs_care or s.streak >= 3 or s.do_not_text or s.preferred_channel = 'call' then 'call'
         when s.preferred_channel = 'in_person' then 'in_person' else 'text' end,
    greatest(0, coalesce(current_date - s.last_any::date, 999) - case when s.streak between 1 and 2 then least(7, s.rhythm) else s.rhythm end),
    s.streak, s.do_not_text
  from scored s
  where s.needs_care or s.waiting or s.promise_due or s.prayer_due or s.birthday or s.family_date
     or s.recent_event is not null
     or coalesce(current_date - s.last_any::date, 999) >= case when s.streak between 1 and 2 then least(7, s.rhythm) else s.rhythm end
  order by 3, 6 desc, 2
$function$;

-- ── Today: the week's list ─────────────────────────────────────────────────
-- Monday lists everyone in the pastor's care pool (16+). Each later day lists whoever is left. Done for the week =
-- texted, called, skipped, snoozed, or contacted any other way since Monday. Something newly due (a promise, a prayer
-- check-back, a birthday, a life event) brings a done person back, but never the day after.
-- p_limit caps the day's new rows; null = everyone.
create or replace function public.get_today(p_limit int default null)
returns table (person_id uuid, name text, section text, reason text, suggest text, opener text, pick_status text)
language plpgsql volatile as $$
declare me uuid := auth.uid();
        today date := church_today();
        monday date := today - (extract(isodow from today)::int - 1);
begin
  if me is null then raise exception 'not signed in'; end if;
  if not pastor_resting(me, today) then
    insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason, opener)
    select my_church_id(), me, today, p.id,
           coalesce(q.reason, 'Last contact ' || to_char(c.last_at at time zone ch.timezone, 'Mon FMDD'), 'No contact logged yet'),
           -- an opener written earlier in the week still stands
           (select o.opener from daily_picks o where o.pastor_id = me and o.person_id = p.id and o.opener is not null
              and o.pick_date between monday and today - 1 order by o.pick_date desc limit 1)
    from people p
    join churches ch on ch.id = p.church_id
    left join care_queue(me) q on q.person_id = p.id
    left join lateral (select max(e.occurred_at) as last_at,
                              (max(e.occurred_at) filter (where e.direction = 'out') at time zone ch.timezone)::date as out_on
                         from contact_events e where e.person_id = p.id) c on true
    left join lateral (select max(d.pick_date) as on_day from daily_picks d
                        where d.pastor_id = me and d.person_id = p.id and d.status <> 'shown') w on true
    where p.assigned_pastor = me and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
      and coalesce(q.priority, 9) > 2
      and (greatest(c.out_on, w.on_day) is null or greatest(c.out_on, w.on_day) < monday
           or (q.priority between 3 and 6 and greatest(c.out_on, w.on_day) < today - 1))
      and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = me and s.until > today)
    order by coalesce(q.priority, 9), coalesce(q.overdue_by, 0) desc
    limit p_limit
    on conflict do nothing;
  end if;
  return query
    with q as materialized (select * from care_queue(me))
    select t.person_id, t.name, t.section, t.reason, t.suggest, t.opener, t.status from (
      select q.person_id, q.name, 'pinned'::text as section, q.reason, q.suggest, null::text as opener, null::text as status,
             q.priority, q.overdue_by
        from q where q.priority <= 2
      union all
      select d.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'today', d.reason,
             coalesce(q.suggest, case when p.do_not_text or p.preferred_channel = 'call' then 'call'
                                      when p.preferred_channel = 'in_person' then 'in_person' else 'text' end),
             d.opener, d.status, coalesce(q.priority, 9), coalesce(q.overdue_by, 0)
        from daily_picks d join people p on p.id = d.person_id
        left join q on q.person_id = d.person_id
       where d.pastor_id = me and d.pick_date = today and d.status = 'shown'
         and coalesce(q.priority, 9) > 2
         -- Changed since the list was made (taken off my list, marked a kid, Not ours): drops off at once.
         and p.assigned_pastor = me and p.archived_at is null and not p.exclude_from_care
         and (p.birthdate is null or age_years(p.birthdate) >= 16)
         -- Reached some other way today (Replied ✓, a logged call, talked in person): done.
         and not exists (select 1 from contact_events e join churches ch on ch.id = e.church_id
                          where e.person_id = p.id and e.direction = 'out'
                            and (e.occurred_at at time zone ch.timezone)::date >= today)
    ) t
    order by (t.section = 'pinned') desc, t.priority, t.overdue_by desc, t.name;
end $$;

-- ── No more guessing about Sundays ─────────────────────────────────────────
-- Sunday check-in: my people, plus parents whose kids were checked in today. It used to hide everyone else.
create or replace function public.sunday_checkin_list(p_day date default current_date)
returns table (person_id uuid, name text, mine bool, talked bool, from_checkins bool)
language sql stable as $$
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
         coalesce(p.assigned_pastor = auth.uid(), false),
         exists (select 1 from contact_events c where c.person_id = p.id and c.pastor_id = auth.uid()
                   and c.channel = 'in_person' and c.occurred_at::date = p_day),
         h.here
  from people p
  cross join lateral (select exists (select 1 from attendance a where a.person_id = p.id and a.service_date = p_day) as here) h
  where p.church_id = my_church_id() and p.status not in ('moved','left','deceased') and p.archived_at is null
    and (p.birthdate is null or age_years(p.birthdate) >= 16)
    and (h.here or (p.assigned_pastor = auth.uid() and in_care_pool(p)))
  order by 3 desc, 2
$$;

-- Guests 6–12 weeks in with no group or team. No Sunday count.
drop function public.guests_unconnected(uuid);
create function public.guests_unconnected(p_church uuid)
returns table (person_id uuid, pco_id text, name text, first_visit_on date)
language sql stable security definer set search_path = public as $$
  select p.id, p.pco_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), p.first_visit_on
  from people p
  where p.church_id = p_church and p.pco_id is not null and p.status not in ('moved','left','deceased') and p.archived_at is null
    and p.first_visit_on between current_date - 84 and current_date - 42
    and not exists (select 1 from group_members gm where gm.person_id = p.id)
$$;
revoke execute on function public.guests_unconnected(uuid) from public, anon, authenticated;

-- The functions below are unchanged except that Sunday counts and their reasons are gone.
CREATE OR REPLACE FUNCTION public.refresh_care_levels()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ch uuid := my_church_id(); n int;
begin
  if ch is null or not is_pastor_or_staff() then return 0; end if;
  with base as (
    select p.*,
      coalesce(p.rhythm_days, case when p.first_visit_on >= current_date - 42 then 7 when p.status = 'edges' then 30 else 14 end) as rhythm,
      (select max(c.occurred_at)::date from contact_events c where c.person_id = p.id
         and (c.direction = 'in' or c.channel in ('call','in_person','video'))) as last_real,
      (select count(*) from contact_events c where c.person_id = p.id
         and (c.direction = 'in' or c.channel in ('call','in_person','video'))) as real_count,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind <> 'serve_team') as in_group,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind = 'serve_team') as serving,
      exists (select 1 from mentorships m where m.mentee_id = p.id and m.status = 'active' and m.kind = 'paul_timothy') as has_paul,
      exists (select 1 from mentorships m where m.mentor_id = p.id and m.status = 'active' and m.kind = 'paul_timothy') as is_paul,
      exists (select 1 from path_stage_changes s where s.person_id = p.id and s.changed_at > now() - interval '6 months'
                and array_position(array['guest','connect','cultivate','contribute','lead'], s.to_stage)
                  > coalesce(array_position(array['guest','connect','cultivate','contribute','lead'], s.from_stage), 0)) as moved_forward,
      (select count(*) from contact_events c where c.person_id = p.id and c.direction = 'out' and c.channel = 'sms'
         and c.occurred_at > coalesce((select max(i.occurred_at) from contact_events i where i.person_id = p.id and i.direction = 'in'), '-infinity')) as streak,
      (select le.event_type from life_events le where le.person_id = p.id
         and le.event_type in ('hospital','surgery','death_in_family','job_loss') and le.event_date >= current_date - 30
       order by le.event_date desc limit 1) as hard_event,
      (select min(le.event_date) from life_events le where le.person_id = p.id
         and le.event_type in ('hospital','surgery','death_in_family','job_loss') and le.event_date >= current_date - 30) as hard_event_on,
      (select pa.name from pressure_points pp join pastors pa on pa.id = pp.author_pastor
        where pp.person_id = p.id and pp.resolved_on is null and pp.created_at >= now() - interval '30 days'
        order by pp.created_at desc limit 1) as pressure_known_by,
      (select min(pp.created_at)::date from pressure_points pp where pp.person_id = p.id and pp.resolved_on is null
         and pp.created_at >= now() - interval '30 days') as pressure_on
    from people p
    where p.church_id = ch and p.status not in ('moved','left','deceased') and not p.exclude_from_care
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
  ), f as (
    select b.id,
      b.needs_care, b.first_visit_on >= current_date - 42 and b.real_count < 2 as is_new,
      case when b.last_real is not null and current_date - b.last_real <= b.rhythm then 1
           when b.last_real is null or current_date - b.last_real > 2 * b.rhythm then -2 else 0 end as f_conv,
      b.in_group, b.serving, b.has_paul, b.is_paul, b.moved_forward, b.streak >= 3 as stopped,
      (b.hard_event is not null and (b.last_real is null or b.last_real < b.hard_event_on))
        or (b.pressure_known_by is not null and (b.last_real is null or b.last_real < b.pressure_on)) as hard,
      b.hard_event, b.pressure_known_by, b.last_real, b.rhythm
    from base b
  ), scored as (
    select f.*,
      case when f.needs_care then 1
           when f.is_new then null
           else greatest(1, least(10, 6 + f.f_conv + f.in_group::int + f.serving::int + f.has_paul::int
                                    + f.is_paul::int + f.moved_forward::int - f.stopped::int - 2 * f.hard::int)) end as lvl,
      array_remove(array[
        case when f.needs_care then 'flagged: needs care' end,
        case when f.is_new then 'new: first 6 weeks' end,
        case when f.f_conv = 1 then 'talked recently'
             when f.last_real is null then 'no real conversation yet'
             when f.f_conv = -2 then 'no real conversation in ' || ((current_date - f.last_real) / 7) || ' weeks' end,
        case when f.in_group then 'in a group' else 'not in a group' end,
        case when f.serving then 'serving' end,
        case when f.has_paul then 'has a Paul' end,
        case when f.is_paul then 'mentoring someone' end,
        case when f.moved_forward then 'took a step forward lately' end,
        case when f.stopped then 'replies stopped' end,
        case when f.hard and f.hard_event is not null then 'recent ' || replace(f.hard_event, '_', ' ') || ', no conversation since'
             when f.hard then 'going through something; ' || f.pressure_known_by || ' knows' end
      ], null) as why
    from f
  ), up as (
    insert into care_levels (person_id, church_id, level, band, reasons, computed_at)
    select s.id, ch, s.lvl, care_band(s.lvl), s.why, now() from scored s
    on conflict (person_id) do update set level = excluded.level, band = excluded.band,
      reasons = excluded.reasons, computed_at = excluded.computed_at
    returning person_id, level, band
  ), hist as (
    insert into care_level_history (person_id, church_id, level, band, at)
    select u.person_id, ch, u.level, u.band, current_date from up u
    on conflict (person_id, at) do update set level = excluded.level, band = excluded.band
  )
  select count(*) into n from up;
  return n;
end $function$;

CREATE OR REPLACE FUNCTION public.refresh_connectedness()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare ch uuid := my_church_id(); n int; has_events bool;
begin
  if ch is null or not is_pastor_or_staff() then return 0; end if;
  has_events := exists (select 1 from attendance where source not in ('pco_checkin', 'kid_checkin') and church_id = ch and extract(dow from service_date) <> 0
                          and service_date > current_date - 90);
  with base as (
    select p.id, p.first_visit_on, p.attend_pattern,
      (select count(*) from attendance a where a.person_id = p.id and extract(dow from a.service_date) <> 0
         and a.source not in ('pco_checkin', 'kid_checkin')
         and a.service_date > current_date - 90)::int as events,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind <> 'serve_team') as in_group,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind = 'serve_team') as serving,
      exists (select 1 from groups g where g.leader_person_id = p.id and not g.archived)
        or exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and gm.role ilike '%lead%') as leads,
      (select percentile_disc(0.5) within group (order by ring_num(v.ring)) from (
          select distinct on (v.staff_id) v.ring from vibe_checks v
          where v.person_id = p.id and v.checked_on > current_date - 90 order by v.staff_id, v.checked_on desc) v
        where v.ring <> 'unknown') as vibe,
      (select count(distinct v.staff_id) from vibe_checks v where v.person_id = p.id and v.ring <> 'unknown'
         and v.checked_on > current_date - 90)::int as vibe_n
    from people p
    where p.church_id = ch and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
  ), f as (
    select b.*,
      case when b.attend_pattern is not null then case b.attend_pattern when 'weekly' then 2 when 'often' then 2 when 'monthly' then 1 else 0 end end as i_att,
      case when b.leads or (b.in_group and b.serving) then 2 when b.in_group or b.serving then 1 else 0 end as i_ties,
      case when has_events then least(b.events, 2) end as i_ev
    from base b
  ), s as (
    select f.*,
      coalesce(f.i_att, 0) + f.i_ties + coalesce(f.i_ev, 0) as d_sum,
      2 * (1 + (f.i_att is not null)::int + (f.i_ev is not null)::int) as d_max
    from f
  ), r as (
    select s.*,
      ring_of_score(round(s.d_sum * 8.0 / s.d_max)::int) as d_ring,
      round((s.d_sum + coalesce(s.vibe, 0)) * 8.0 / (s.d_max + case when s.vibe is null then 0 else 2 end))::int as t8
    from s
  ), fin as (
    select r.*,
      r.first_visit_on is not null and r.first_visit_on >= current_date - 42 as is_new,
      case when r.serving then 2   -- on a Services team = core team (Roy)
           else greatest(r.d_ring - 1, least(r.d_ring + 1, ring_of_score(r.t8))) end as ring_n
    from r
  ), up as (
    insert into connectedness (person_id, church_id, ring, score, reasons, data_ring, vibe_ring, vibe_count, computed_at)
    select fin.id, ch,
      case when fin.is_new then 'new' else ring_name(fin.ring_n) end,
      case when fin.is_new then null else fin.t8 end,
      array_remove(array[
        case when fin.is_new then 'new: first 6 weeks' end,
        case when fin.attend_pattern is not null then 'comes ' || attend_pattern_label(fin.attend_pattern) || ' (staff know)'
             else 'how often they come: not set' end,
        case when fin.leads then 'leads a group or team' end,
        case when fin.in_group then 'in a group' end,
        case when fin.serving then 'serving: ' || coalesce((select string_agg(g.name || coalesce(' (' || nullif(gm.role, '') || ')', ''), ', ')
            from group_members gm join groups g on g.id = gm.group_id where gm.person_id = fin.id and not g.archived and g.kind = 'serve_team'), 'a team') || ' → core team' end,
        case when not (fin.in_group or fin.serving or fin.leads) then 'no group or team' end,
        case when fin.i_ev is null then null when fin.events = 0 then 'no events lately'
             else fin.events || ' event' || case when fin.events > 1 then 's' else '' end || ' in 90 days' end,
        case when fin.vibe is not null then fin.vibe_n || ' staff say ' || initcap(ring_name(fin.vibe::int)) end,
        case when fin.vibe is not null and fin.vibe::int <> fin.d_ring
             then 'data says ' || initcap(ring_name(fin.d_ring)) || ' · staff vibe says ' || initcap(ring_name(fin.vibe::int)) end
      ], null),
      ring_name(fin.d_ring), ring_name(fin.vibe::int), fin.vibe_n, now()
    from fin
    on conflict (person_id) do update set ring = excluded.ring, score = excluded.score, reasons = excluded.reasons,
      data_ring = excluded.data_ring, vibe_ring = excluded.vibe_ring, vibe_count = excluded.vibe_count, computed_at = excluded.computed_at
    returning person_id, ring
  ), hist as (
    insert into connectedness_history (person_id, church_id, ring, at)
    select u.person_id, ch, u.ring, current_date from up u
    on conflict (person_id, at) do update set ring = excluded.ring
  )
  select count(*) into n from up;
  return n;
end $function$;

CREATE OR REPLACE FUNCTION public.leader_care(p_mine_only boolean DEFAULT false)
 RETURNS TABLE(person_id uuid, name text, phone text, roles text[], last_contact timestamp with time zone, due boolean, signals text[], opener text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.weekly_summary_data(p_pastor uuid DEFAULT auth.uid())
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$   -- volatile: the prayer read writes audit rows
declare j jsonb;
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  with mine as (
    select p.* from people p where p.assigned_pastor = p_pastor and p.status not in ('moved','left','deceased')
  ), io as (
    select m.id, concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name) as name,
      (select max(c.occurred_at) from contact_events c where c.person_id = m.id and c.direction = 'in') as last_in,
      (select max(c.occurred_at) from contact_events c where c.person_id = m.id and c.direction = 'out') as last_out
    from mine m
  ), dates as (
    select concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name) as name, 'birthday' as kind, next_occurrence(nullif(m.birthdate, m.estimated_birthdate)) as on_date
      from mine m where nullif(m.birthdate, m.estimated_birthdate) is not null and age_years(m.birthdate) >= 16
    union all
    select concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name),
           case when x.k = 'b' then coalesce(rl.relation, 'family') || ' ' || coalesce(rl.name, '') || ' birthday'
                when x.k = 'a' then 'anniversary' else 'anniversary of ' || coalesce(rl.name, 'a loss') end,
           next_occurrence(case x.k when 'b' then rl.birthdate when 'a' then rl.anniversary else rl.deceased_on end)
      from mine m join relationships rl on rl.person_id = m.id cross join (values ('b'),('a'),('d')) x(k)
  )
  select jsonb_build_object(
    'pastor', (select name from pastors where id = p_pastor),
    'week_of', date_trunc('week', current_date)::date,
    'waiting_over_24h', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'since', last_in) order by last_in)
        from io where last_in is not null and (last_out is null or last_in > last_out) and last_in < now() - interval '24 hours'), '[]'),
    'past_rhythm', coalesce((select jsonb_agg(q.name order by q.overdue_by desc) from care_queue(p_pastor) q where q.priority = 8 and q.overdue_by > 0), '[]'),
    'overdue_promises', coalesce((select jsonb_agg(jsonb_build_object('name', concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'promise', pr.promise, 'due_on', pr.due_on) order by pr.due_on)
        from promises pr join people p on p.id = pr.person_id where pr.author_pastor = p_pastor and pr.status = 'open' and pr.due_on < current_date), '[]'),
    'answered_prayers', case when p_pastor = auth.uid() then coalesce((select jsonb_agg(jsonb_build_object(
          'name', concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'how_god_provided', r.how_god_provided, 'testimony_ok', r.testimony_ok))
        from read_prayer_requests(null, null) r join people p on p.id = r.person_id
        where r.status = 'answered' and r.answered_on >= current_date - 7), '[]') else '[]'::jsonb end,
    'dates_next_14_days', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'what', kind, 'on', on_date) order by on_date)
        from dates where on_date between current_date and current_date + 14), '[]'),
    'guests', coalesce((select jsonb_agg(jsonb_build_object(
          'name', concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name),
          'first_visit', m.first_visit_on, 'week', (current_date - m.first_visit_on) / 7 + 1,
          'comes', attend_pattern_label(m.attend_pattern),
          'in_a_group', exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = m.id and not g.archived),
          'contacts', (select count(*) from contact_events c where c.person_id = m.id)) order by m.first_visit_on)
        from mine m where m.first_visit_on >= current_date - 42), '[]'),
    'path_changes', coalesce((select jsonb_agg(jsonb_build_object('name', concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name), 'from', c.from_stage, 'to', c.to_stage))
        from path_stage_changes c join mine m on m.id = c.person_id where c.changed_at >= now() - interval '7 days'), '[]'),
    'introductions', '[]'::jsonb,
    'prayer_themes_30_days', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'requests', requests)) from prayer_themes(30)), '[]')
  ) into j;
  return j;
end $function$;

CREATE OR REPLACE FUNCTION public.board_snapshot(p_month date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
        exists (select 1 from people p where p.id = c.id and p.attend_pattern in ('weekly','often','monthly'))
        or exists (select 1 from group_members gm where gm.person_id = c.id)),
    'out_of_reach', oor,
    'out_of_reach_change', case when prev ? 'out_of_reach' then oor - (prev->>'out_of_reach')::int end
  ) into d;
  insert into board_snapshots (church_id, month, data) values (ch, m0, d)
  on conflict (church_id, month) do update set data = excluded.data, created_at = now();
  return d;
end $function$;

-- Old levels and reasons were built on Sunday guesses: recompute on next open.
update public.care_levels set computed_at = '2000-01-01';
update public.connectedness set computed_at = '2000-01-01';
