-- Freeway Care · "I don't even know who he is" (Roy, 2026-12-23).
-- Some cards ignored the clean-up: a milestone showed for anyone the PCO import had assigned, in the care pool or not,
-- and an archived person could still come up. Milestones now need the care pool; the rest skip archived people.
-- Otherwise these functions are unchanged.

CREATE OR REPLACE FUNCTION public.milestones_upcoming(p_days integer DEFAULT 14, p_all boolean DEFAULT false)
 RETURNS TABLE(person_id uuid, name text, milestone text, on_date date, years integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with p as (
    select * from people
    where church_id = my_church_id() and is_pastoral() and status not in ('moved','left','deceased')
      and in_care_pool(people)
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
$function$
;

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
    where p.church_id = my_church_id() and not p.exclude_from_care and p.archived_at is null and p.status not in ('moved','left','deceased')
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
$function$
;

CREATE OR REPLACE FUNCTION public.my_nudges()
 RETURNS TABLE(kind text, person_id uuid, name text, ref_id uuid, since timestamp with time zone)
 LANGUAGE sql
 STABLE
AS $function$
  with me as (select auth.uid() as id)
  select 'waiting', p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), null::uuid, x.last_in
  from people p cross join me
  cross join lateral (
    select (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'in') as last_in,
           (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'out') as last_out) x
  where p.assigned_pastor = me.id and p.archived_at is null and not pastor_resting(me.id)
    and x.last_in is not null and (x.last_out is null or x.last_in > x.last_out)
    and x.last_in < now() - interval '20 hours' and x.last_in > now() - interval '7 days'
    and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = me.id and s.until >= current_date)
  union all
  select 'promise', p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), pr.id, pr.created_at
  from promises pr join people p on p.id = pr.person_id cross join me
  where pr.author_pastor = me.id and p.archived_at is null and pr.status = 'open' and pr.due_on = current_date and not pastor_resting(me.id)
$function$
;

CREATE OR REPLACE FUNCTION public.event_followups()
 RETURNS TABLE(person_id uuid, name text, event_id uuid, event_title text, kind text, event_day date)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), e.id, e.title,
         case when r.status = 'attended' then 'how_was_it' else 'missed_you' end,
         (e.starts_at at time zone ch.timezone)::date
  from event_registrations r
  join church_events e on e.id = r.event_id
  join churches ch on ch.id = e.church_id
  join people p on p.id = r.person_id
  where is_pastoral() and e.church_id = my_church_id() and p.assigned_pastor = auth.uid() and p.archived_at is null and not e.cancelled
    and (p.birthdate is null or age_years(p.birthdate) >= 16)
    and ((r.status = 'attended' and coalesce(e.ends_at, e.starts_at) between now() - interval '3 days' and now() - interval '12 hours')
      or (r.status = 'no_show' and e.starts_at between now() - interval '6 days' and now() - interval '2 days'))
    and not exists (select 1 from contact_events c where c.person_id = p.id and c.occurred_at > coalesce(e.ends_at, e.starts_at))
  order by 6, 2
$function$
;

CREATE OR REPLACE FUNCTION public.vibe_queue(p_limit integer DEFAULT 10)
 RETURNS TABLE(person_id uuid, name text)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select c.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)
  from connectedness c join people p on p.id = c.person_id
  where is_pastor_or_staff() and c.church_id = my_church_id() and c.ring <> 'new' and p.archived_at is null
    and not exists (select 1 from vibe_checks v where v.person_id = c.person_id and v.staff_id = auth.uid()
                      and v.checked_on > current_date - 90)
  order by (c.vibe_ring is not null and c.vibe_ring <> c.data_ring) desc,
           (select assigned_pastor from people where id = c.person_id) is not distinct from auth.uid() desc,
           (select max(checked_on) from vibe_checks v where v.person_id = c.person_id) nulls first,
           md5(c.person_id::text || current_date::text)
  limit least(greatest(p_limit, 1), 25)
$function$
;

CREATE OR REPLACE FUNCTION public.weekly_summary_data(p_pastor uuid DEFAULT auth.uid())
 RETURNS jsonb
 LANGUAGE plpgsql
AS $function$   -- volatile: the prayer read writes audit rows
declare j jsonb;
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  with mine as (
    select p.* from people p where p.assigned_pastor = p_pastor and p.status not in ('moved','left','deceased')
      and p.archived_at is null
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
end $function$
;
