-- Freeway Care · Monday shows everyone + rough ages (Roy, 2026-12-22).
-- 1. Every Monday, Today lists every person in the pastor's care pool, not just the daily picks.
-- 2. "He's like 4": a rough age for people PCO has no birthday for, so kids leave the pastor's lists.

-- The church's calendar day. The database clock is UTC, so current_date flips to tomorrow at 7 or 8 pm in Michigan,
-- while the phone marks picks texted/skipped by its own local date.
create or replace function public.church_today() returns date
language sql stable security definer set search_path = public as $$
  select coalesce((select (now() at time zone c.timezone)::date from churches c where c.id = my_church_id()), current_date)
$$;
revoke execute on function public.church_today() from public, anon;
grant execute on function public.church_today() to authenticated;

create or replace function public.pastor_resting(p_pastor uuid default auth.uid(), p_day date default public.church_today())
returns bool language sql stable as $$
  select exists (select 1 from pastor_rest r where r.pastor_id = p_pastor
    and (r.weekday = extract(dow from p_day)::int or p_day between r.starts_on and r.ends_on))
$$;

create or replace function public.set_daily_pick(p_person uuid, p_reason text, p_opener text)
returns void language sql volatile as $$
  insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason, opener)
  values (my_church_id(), auth.uid(), church_today(), p_person, p_reason, p_opener)
  on conflict (pastor_id, pick_date, person_id) do update set reason = excluded.reason, opener = excluded.opener
$$;

-- ── Rough age ──────────────────────────────────────────────────────────────
-- Stored as a birthdate so every age rule (texting, threads, batches, care pool) applies at once. It counts as an
-- estimate for as long as the two columns match; a real birthday from the profile or PCO replaces it.
-- An estimate is never shown or used as a birthday.
alter table public.people add column estimated_birthdate date;

create or replace function public.set_rough_age(p_person uuid, p_age int) returns void
language plpgsql volatile set search_path = public as $$
declare est date;
begin
  if p_age is not null and p_age not between 0 and 17 then
    raise exception 'rough age is 0 to 17' using errcode = 'check_violation';
  end if;
  -- Middle of the possible range: turns p_age + 1 in about six months.
  est := (church_today() - make_interval(years => p_age, months => 6))::date;
  update people set birthdate = est, estimated_birthdate = est
   where id = p_person and (birthdate is null or birthdate = estimated_birthdate);
  if not found then
    raise exception 'has a real birthday on file, or you can''t change this person' using errcode = 'check_violation';
  end if;
end $$;
revoke execute on function public.set_rough_age(uuid, int) from public, anon;
grant execute on function public.set_rough_age(uuid, int) to authenticated;

-- ── Today ──────────────────────────────────────────────────────────────────
-- Monday: everyone in the pastor's care pool (16+), due or not, so nobody is missed. Added to whatever the 6:00 job
-- picked, and topped up on each load. Left out: snoozed past today, or already contacted today.
-- Other days: up to daily_count picks, never the same person two days running (Monday's untouched cards may return).
create or replace function public.get_today(p_limit int default null)
returns table (person_id uuid, name text, section text, reason text, suggest text, opener text, pick_status text)
language plpgsql volatile as $$
declare me uuid := auth.uid();
        today date := church_today();
        n int;
begin
  if me is null then raise exception 'not signed in'; end if;
  n := greatest(0, least(coalesce(p_limit, (select daily_count from pastors where id = me), 3), 5));
  if pastor_resting(me, today) then
    null;
  elsif extract(isodow from today) = 1 and p_limit is null then
    insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason)
    select my_church_id(), me, today, p.id,
           coalesce(q.reason, 'Last contact ' || to_char(c.last_at at time zone ch.timezone, 'Mon FMDD'), 'No contact logged yet')
    from people p
    join churches ch on ch.id = p.church_id
    left join care_queue(me) q on q.person_id = p.id
    left join lateral (select max(e.occurred_at) as last_at,
                              max(e.occurred_at) filter (where e.direction = 'out') as last_out
                         from contact_events e where e.person_id = p.id) c on true
    where p.assigned_pastor = me and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
      and coalesce(q.priority, 9) > 2
      and (c.last_out is null or (c.last_out at time zone ch.timezone)::date < today)
      and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = me and s.until > today)
    on conflict do nothing;
  elsif not exists (select 1 from daily_picks d where d.pastor_id = me and d.pick_date = today) then
    insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason)
    select my_church_id(), me, today, q.person_id, q.reason
    from care_queue(me) q
    where q.priority > 2
      and not exists (select 1 from daily_picks y where y.pastor_id = me and y.pick_date = today - 1 and y.person_id = q.person_id
                        and (extract(isodow from today) <> 2 or y.status <> 'shown'))
    order by q.priority, q.overdue_by desc, q.name
    limit n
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
         -- Changed since the list was made (marked a kid, Not ours): drops off at once.
         and p.archived_at is null and not p.exclude_from_care
         and (p.birthdate is null or age_years(p.birthdate) >= 16)
         -- Reached some other way today (Replied ✓, a logged call, talked in person): done.
         and not exists (select 1 from contact_events e join churches ch on ch.id = e.church_id
                          where e.person_id = p.id and e.direction = 'out'
                            and (e.occurred_at at time zone ch.timezone)::date >= today)
    ) t
    order by (t.section = 'pinned') desc, t.priority, t.overdue_by desc, t.name;
end $$;


-- care_queue: unchanged except that an estimated age is not a birthday.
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
        order by le.event_date desc limit 1) as recent_event,
      (exists (select 1 from attendance a where a.person_id = b.id and a.service_date between current_date - 84 and current_date - 22)
        and not exists (select 1 from attendance a where a.person_id = b.id and a.service_date > current_date - 22)) as missed_sundays
    from base b
  )
  select s.id, concat_ws(' ', coalesce(s.nickname, s.first_name), s.last_name),
    case when s.needs_care then 1 when s.waiting then 2 when s.promise_due then 3 when s.prayer_due then 4
         when s.birthday or s.family_date then 5 when s.recent_event is not null then 6 when s.missed_sundays then 7 else 8 end,
    case when s.needs_care then 'Needs care. Call first.'
         when s.waiting then 'Replied and is waiting on you'
         when s.promise_due then 'You promised something that''s due'
         when s.prayer_due then 'Prayer check-back is due'
         when s.birthday then 'Birthday today or tomorrow'
         when s.family_date then 'Family date today or tomorrow'
         when s.recent_event is not null then 'Recent ' || replace(s.recent_event, '_', ' ') || ', no contact since'
         when s.missed_sundays then 'Hasn''t been here the last few Sundays'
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
     or s.recent_event is not null or s.missed_sundays
     or coalesce(current_date - s.last_any::date, 999) >= case when s.streak between 1 and 2 then least(7, s.rhythm) else s.rhythm end
  order by 3, 6 desc, 2
$function$;

-- weekly_summary_data: unchanged except that an estimated age is not a birthday.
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
          'sundays_since', (select count(*) from attendance a where a.person_id = m.id and a.service_date >= m.first_visit_on),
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

-- my_families: unchanged except that an estimated age is not a birthday.
CREATE OR REPLACE FUNCTION public.my_families()
 RETURNS TABLE(household_id uuid, family text, parents jsonb, kids jsonb, band text, band_label text, aware_pastor text, last_contact timestamp with time zone, rhythm_days integer, days_since integer, due boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with s as (select * from fam_settings()),
  hh as (select distinct household_id from fam_kids()),
  par as (
    select x.household_id, p.id, p.first_name, p.last_name, p.nickname, p.phone_e164, p.do_not_text,
           fam_parent_band(p.id) as band, ap.name as assigned
    from fam_parents() x join people p on p.id = x.person_id left join pastors ap on ap.id = p.assigned_pastor
  ),
  worst as (
    select distinct on (household_id) household_id, band, assigned from par
    where band in ('care_now','outreach')
    order by household_id, case band when 'care_now' then 0 else 1 end
  ),
  last as (
    select pr.household_id, max(ce.occurred_at) as at from par pr
    join contact_events ce on ce.person_id = pr.id and ce.pastor_id = auth.uid()
    group by pr.household_id
  )
  select h.id, h.name,
    coalesce((select jsonb_agg(jsonb_build_object('id', pr.id, 'name', concat_ws(' ', coalesce(pr.nickname, pr.first_name), pr.last_name),
              'phone', pr.phone_e164, 'do_not_text', pr.do_not_text, 'band', pr.band, 'band_label', fam_band_label(pr.band)) order by pr.first_name)
              from par pr where pr.household_id = h.id), '[]'),
    (select jsonb_agg(jsonb_build_object('id', k.id, 'name', coalesce(k.nickname, k.first_name), 'age', age_years(k.birthdate),
              'grade', k.grade, 'birthdate', nullif(k.birthdate, k.estimated_birthdate)) order by k.birthdate)
       from fam_kids() fk join people k on k.id = fk.person_id where fk.household_id = h.id),
    w.band, fam_band_label(w.band), w.assigned,
    l.at, coalesce(fr.rhythm_days, s.rhythm_days),
    (current_date - l.at::date),
    l.at is null or l.at < now() - make_interval(days => coalesce(fr.rhythm_days, s.rhythm_days))
  from hh join households h on h.id = hh.household_id
  cross join s
  left join worst w on w.household_id = h.id
  left join last l on l.household_id = h.id
  left join family_rhythms fr on fr.pastor_id = auth.uid() and fr.household_id = h.id
  where exists (select 1 from par pr where pr.household_id = h.id)
$function$;

-- moving_to_youth: unchanged except that an estimated age is not a birthday.
CREATE OR REPLACE FUNCTION public.moving_to_youth(p_days integer DEFAULT 30)
 RETURNS TABLE(person_id uuid, name text, family text, birthday date, handed_off boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p.id, coalesce(p.nickname, p.first_name), h.name, next_occurrence(nullif(p.birthdate, p.estimated_birthdate)),
         exists (select 1 from family_handoffs fh where fh.person_id = p.id and fh.kind = 'to_youth')
  from fam_kids() k join people p on p.id = k.person_id join households h on h.id = k.household_id, fam_settings() s
  where my_role() = 'children_pastor' and k.age = s.youth_age - 1
    and next_occurrence(nullif(p.birthdate, p.estimated_birthdate)) <= current_date + p_days
$function$;

-- leader_person: unchanged except that an estimated age is not a birthday.
CREATE OR REPLACE FUNCTION public.leader_person(p uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare x people;
begin
  if not leader_has(p) then raise exception 'not one of your people' using errcode = 'insufficient_privilege'; end if;
  select * into x from people where id = p;
  return jsonb_build_object(
    'id', x.id, 'name', concat_ws(' ', coalesce(x.nickname, x.first_name), x.last_name),
    'phone', x.phone_e164, 'email', x.email, 'do_not_text', x.do_not_text,
    'birthday', to_char(nullif(x.birthdate, x.estimated_birthdate), 'Mon DD'),
    'household', (select h.name from households h where h.id = x.household_id),
    'family', (select coalesce(jsonb_agg(jsonb_build_object('name', coalesce(f.nickname, f.first_name),
                 'birthday', to_char(f.birthdate, 'Mon DD')) order by f.birthdate), '[]'::jsonb)
               from people f where f.household_id = x.household_id and f.id <> x.id and x.household_id is not null),
    'path_stage', x.path_stage, 'next_step', x.next_step,
    'band', leader_band(p), 'band_label', fam_band_label(leader_band(p)),
    'reasons', (select to_jsonb(c.reasons) from care_levels c where c.person_id = p),
    'my_contacts', (select coalesce(jsonb_agg(jsonb_build_object('at', e.occurred_at, 'channel', e.channel,
                      'direction', e.direction) order by e.occurred_at desc), '[]'::jsonb)
                    from (select * from contact_events e where e.person_id = p and e.pastor_id = auth.uid()
                          order by occurred_at desc limit 10) e),
    'my_promises', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'promise', r.promise,
                      'due_on', r.due_on, 'status', r.status) order by r.created_at desc), '[]'::jsonb)
                    from promises r where r.person_id = p and r.author_pastor = auth.uid() and r.status = 'open'));
end $function$;

-- data_request_summary: unchanged except that an estimated age is not a birthday.
CREATE OR REPLACE FUNCTION public.data_request_summary(p_request uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d data_requests; x people;
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  select * into d from data_requests where id = p_request and church_id = my_church_id();
  select * into x from people where id = d.person_id;
  if x.id is null then raise exception 'person not found'; end if;
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (x.church_id, auth.uid(), current_via(), 'read', 'data_request_summary', d.id, x.id);
  return jsonb_build_object(
    'basics', jsonb_strip_nulls(jsonb_build_object('name', concat_ws(' ', x.first_name, x.last_name), 'nickname', x.nickname,
       'phone', x.phone_e164, 'email', x.email, 'birthdate', nullif(x.birthdate, x.estimated_birthdate), 'first_visit_on', x.first_visit_on,
       'household', (select name from households where id = x.household_id),
       'baptized_on', x.baptized_on, 'salvation_on', x.salvation_on, 'joined_on', x.joined_on,
       'path_stage', x.path_stage, 'next_step', x.next_step, 'notes_consent', x.notes_consent,
       'notes_consent_at', x.notes_consent_at, 'do_not_text', x.do_not_text)),
    'counts', jsonb_build_object(
       'conversations_logged', (select count(*) from contact_events where person_id = x.id),
       'last_conversation', (select max(occurred_at)::date from contact_events where person_id = x.id),
       'attendance_records', (select count(*) from attendance where person_id = x.id),
       'groups', (select count(*) from group_members where person_id = x.id),
       'promises', (select count(*) from promises where person_id = x.id),
       'life_events', (select count(*) from life_events where person_id = x.id),
       'prayer_requests', (select count(*) from prayer_requests where person_id = x.id),
       'pressure_points', (select count(*) from pressure_points where person_id = x.id),
       'private_notes', (select count(*) from private_notes where person_id = x.id),
       'quick_notes', (select count(*) from quick_notes where person_id = x.id),
       'about_entries', (select count(*) from work where person_id = x.id) + (select count(*) from life_goals where person_id = x.id)
          + (select count(*) from dreams where person_id = x.id) + (select count(*) from bible_reading where person_id = x.id)
          + (select count(*) from relationships where person_id = x.id) + (select count(*) from gifts_skills where person_id = x.id)
          + (select count(*) from interests where person_id = x.id)),
    'never_kept', jsonb_build_array('the words of any text message', 'giving or donation records'),
    'explain', 'Prayer requests and private notes are only readable by the pastor who wrote them. Ask that pastor to go over them with the person.');
end $function$;
