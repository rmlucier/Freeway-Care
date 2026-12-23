-- Freeway Care · start the conversation, notice the hard things (Roy, 2026-12-23).
-- 1. The app helps a pastor make contact. Once someone answers, the pastor runs the thread from Messages: no "waiting on
--    you" cards, nudges or summary line, and someone who answered this week is done for the week.
-- 2. The phone checks incoming texts for words like hospital, hurt or died. The text itself is never stored or sent.
--    Only a topic reaches this table, readable only by the pastor who got the text, and it is deleted after it's handled.

-- ── Extra-care flags ───────────────────────────────────────────────────────
create table public.care_flags (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid not null references public.pastors(id) on delete cascade,   -- whose phone got the text
  topic text not null check (topic in ('danger','death','hospital','hurt','hard_time','prayer')),
  occurred_at timestamptz not null,
  cleared_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index care_flags_one_open on public.care_flags (author_pastor, person_id, topic) where cleared_at is null;
create index on public.care_flags (person_id);
create trigger care_flags_church before insert or update of person_id on public.care_flags
  for each row execute function public.set_church_from_person();
create trigger care_flags_audit after insert or update or delete on public.care_flags
  for each row execute function public.audit_row();
alter table public.care_flags enable row level security;
alter table public.care_flags force row level security;
create policy care_flags_read on public.care_flags for select to authenticated
  using (church_id = public.my_church_id() and author_pastor = auth.uid());
-- Written only through the functions below. The topic is readable only through read_care_flags(), which audits.
revoke all on public.care_flags from authenticated, anon;
grant select (id, church_id, person_id, author_pastor, occurred_at, cleared_at) on public.care_flags to authenticated;

create or replace function public.care_topic_label(p_topic text) returns text
language sql immutable as $$
  select case p_topic when 'death' then 'a death or grief' when 'hospital' then 'the hospital or a health scare'
    when 'hurt' then 'pain, an injury or being sick' when 'hard_time' then 'a hard time' when 'prayer' then 'a prayer request'
    when 'danger' then 'not being safe' end
$$;

-- From the phone's queue. Never raises for a row it can't use, so one bad row can't block the sync.
-- The same topic stays quiet for 3 days after it's handled (the talk goes on in Messages), except danger.
create or replace function public.add_care_flag(p_id uuid, p_person uuid, p_topic text, p_at timestamptz) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null or not is_pastoral() then return; end if;
  if p_topic is null or p_topic not in ('danger','death','hospital','hurt','hard_time','prayer') then return; end if;
  if not exists (select 1 from people p where p.id = p_person and p.church_id = my_church_id()
                   and (p.birthdate is null or age_years(p.birthdate) >= 16)) then return; end if;
  if exists (select 1 from care_flags f where f.author_pastor = auth.uid() and f.person_id = p_person and f.topic = p_topic
               and f.cleared_at is not null
               and p_at <= f.cleared_at + case when p_topic = 'danger' then interval '0' else interval '3 days' end) then return; end if;
  insert into care_flags (id, church_id, person_id, author_pastor, topic, occurred_at)
  values (p_id, my_church_id(), p_person, auth.uid(), p_topic, least(coalesce(p_at, now()), now()))
  on conflict do nothing;
end $$;

-- Handled: off Today. Handled flags are deleted a week later, so no history of hard texts builds up.
create or replace function public.clear_care_flags(p_person uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  update care_flags set cleared_at = now() where author_pastor = auth.uid() and person_id = p_person and cleared_at is null;
  delete from care_flags where author_pastor = auth.uid() and cleared_at < now() - interval '7 days';
end $$;

create or replace function public.read_care_flags() returns table (id uuid, person_id uuid, topic text, occurred_at timestamptz)
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select f.* from care_flags f
    where f.church_id = my_church_id() and f.author_pastor = auth.uid() and f.cleared_at is null
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select r.church_id, auth.uid(), current_via(), 'read', 'care_flags', r.id, r.person_id from rows r
  )
  select r.id, r.person_id, r.topic, r.occurred_at from rows r;
end $$;
revoke execute on function public.add_care_flag(uuid, uuid, text, timestamptz), public.clear_care_flags(uuid),
  public.read_care_flags() from public, anon;
grant execute on function public.add_care_flag(uuid, uuid, text, timestamptz), public.clear_care_flags(uuid),
  public.read_care_flags() to authenticated;

-- ── A reply means the conversation is open ─────────────────────────────────
-- The church day someone last texted back within a week of my contact. Not just any incoming text: a "lol" in a group
-- chat from someone I haven't reached doesn't count.
create or replace function public.last_reply_on(p_person uuid) returns date
language sql stable as $$
  select (max(i.occurred_at) at time zone (select c.timezone from churches c where c.id = my_church_id()))::date
  from contact_events i
  where i.person_id = p_person and i.direction = 'in' and i.channel = 'sms'
    and exists (select 1 from contact_events o where o.person_id = i.person_id and o.direction = 'out'
                  and o.occurred_at < i.occurred_at and o.occurred_at > i.occurred_at - interval '7 days')
$$;
revoke execute on function public.last_reply_on(uuid) from public, anon;
grant execute on function public.last_reply_on(uuid) to authenticated;

-- care_queue: "replied and is waiting" is gone; a flagged text takes its place.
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
      exists (select 1 from care_flags f where f.person_id = b.id and f.author_pastor = p_pastor and f.cleared_at is null) as flagged,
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
    case when s.needs_care then 1 when s.flagged then 2 when s.promise_due then 3 when s.prayer_due then 4
         when s.birthday or s.family_date then 5 when s.recent_event is not null then 6 else 8 end,
    case when s.needs_care then 'Needs care. Call first.'
         when s.flagged then 'A text sounded like it needs extra care. Check on them.'
         when s.promise_due then 'You promised something that''s due'
         when s.prayer_due then 'Prayer check-back is due'
         when s.birthday then 'Birthday today or tomorrow'
         when s.family_date then 'Family date today or tomorrow'
         when s.recent_event is not null then 'Recent ' || replace(s.recent_event, '_', ' ') || ', no contact since'
         when s.streak >= 3 then 'Three texts, no reply. Try calling or catch them Sunday.'
         when s.streak >= 1 then 'No reply to your last text. Try a different angle.'
         when s.last_any is null then 'No contact logged yet'
         else 'Been a while' end,
    case when s.needs_care or s.flagged or s.streak >= 3 or s.do_not_text or s.preferred_channel = 'call' then 'call'
         when s.preferred_channel = 'in_person' then 'in_person' else 'text' end,
    greatest(0, coalesce(current_date - s.last_any::date, 999) - case when s.streak between 1 and 2 then least(7, s.rhythm) else s.rhythm end),
    s.streak, s.do_not_text
  from scored s
  where s.needs_care or s.flagged or s.promise_due or s.prayer_due or s.birthday or s.family_date
     or s.recent_event is not null
     or coalesce(current_date - s.last_any::date, 999) >= case when s.streak between 1 and 2 then least(7, s.rhythm) else s.rhythm end
  order by 3, 6 desc, 2
$function$;

-- get_today: flagged people are pinned with what the text was about; someone who answered is done for the week.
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
      and (greatest(c.out_on, w.on_day, last_reply_on(p.id)) is null or greatest(c.out_on, w.on_day, last_reply_on(p.id)) < monday
           or (q.priority between 3 and 6 and greatest(c.out_on, w.on_day, last_reply_on(p.id)) < today - 1))
      and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = me and s.until > today)
    order by coalesce(q.priority, 9), coalesce(q.overdue_by, 0) desc
    limit p_limit
    on conflict do nothing;
  end if;
  return query
    with q as materialized (select * from care_queue(me)),
    -- Texts to me that sounded like someone needs extra care, whoever they are assigned to. The read is audited.
    f as materialized (
      select r.person_id, bool_or(r.topic = 'danger') as danger,
             string_agg(care_topic_label(r.topic), ' and ' order by r.occurred_at) filter (where r.topic <> 'danger') as about
        from read_care_flags() r group by r.person_id)
    select t.person_id, t.name, t.section, t.reason, t.suggest, t.opener, t.status from (
      select q.person_id, q.name, 'pinned'::text as section, q.reason, q.suggest, null::text as opener, null::text as status,
             q.priority, q.overdue_by
        from q where q.priority <= 2 and not exists (select 1 from f where f.person_id = q.person_id)
      union all
      select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'pinned',
             case when f.danger then 'A text sounded like they may not be safe. Call now.'
                  else 'A text mentioned ' || f.about || '. Check on them.' end,
             'call', null, 'flagged', case when f.danger then 0 else 1 end, 0
        from f join people p on p.id = f.person_id
       where p.archived_at is null and p.status not in ('moved','left','deceased')
      union all
      select d.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'today', d.reason,
             coalesce(q.suggest, case when p.do_not_text or p.preferred_channel = 'call' then 'call'
                                      when p.preferred_channel = 'in_person' then 'in_person' else 'text' end),
             d.opener, d.status, coalesce(q.priority, 9), coalesce(q.overdue_by, 0)
        from daily_picks d join people p on p.id = d.person_id
        left join q on q.person_id = d.person_id
       where d.pastor_id = me and d.pick_date = today and d.status = 'shown'
         and coalesce(q.priority, 9) > 2
         and not exists (select 1 from f where f.person_id = d.person_id)
         -- Changed since the list was made (taken off my list, marked a kid, Not ours): drops off at once.
         and p.assigned_pastor = me and p.archived_at is null and not p.exclude_from_care
         and (p.birthdate is null or age_years(p.birthdate) >= 16)
         -- They answered my text: the conversation is open, and I run it from Messages.
         and coalesce(last_reply_on(p.id) < today, true)
         -- Reached some other way today (Replied ✓, a logged call, talked in person): done.
         and not exists (select 1 from contact_events e join churches ch on ch.id = e.church_id
                          where e.person_id = p.id and e.direction = 'out'
                            and (e.occurred_at at time zone ch.timezone)::date >= today)
    ) t
    order by (t.section = 'pinned') desc, t.priority, t.overdue_by desc, t.name;
end $$;

-- What the phone may nudge about: a promise due today. Empty on rest days.
create or replace function public.my_nudges()
returns table (kind text, person_id uuid, name text, ref_id uuid, since timestamptz)
language sql stable as $$
  select 'promise', p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), pr.id, pr.created_at
  from promises pr join people p on p.id = pr.person_id
  where pr.author_pastor = auth.uid() and p.archived_at is null and pr.status = 'open' and pr.due_on = current_date and not pastor_resting(auth.uid())
$$;

-- weekly_summary_data: unchanged except that "waiting over 24h" is gone.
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

-- data_request_summary: also counts extra-care flags.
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
       'care_reminders', (select count(*) from care_flags where person_id = x.id),
       'quick_notes', (select count(*) from quick_notes where person_id = x.id),
       'about_entries', (select count(*) from work where person_id = x.id) + (select count(*) from life_goals where person_id = x.id)
          + (select count(*) from dreams where person_id = x.id) + (select count(*) from bible_reading where person_id = x.id)
          + (select count(*) from relationships where person_id = x.id) + (select count(*) from gifts_skills where person_id = x.id)
          + (select count(*) from interests where person_id = x.id)),
    'never_kept', jsonb_build_array('the words of any text message', 'giving or donation records'),
    'explain', 'Prayer requests and private notes are only readable by the pastor who wrote them. Ask that pastor to go over them with the person.');
end $function$;

-- audit_feed: extra-care flags count as sensitive.
create or replace function public.audit_feed(p_days int default 7, p_person uuid default null, p_sensitive_only bool default false)
returns table (at timestamptz, actor text, via text, action text, what text, person text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
    select a.at, coalesce(pa.name, case when a.actor is null then 'System' else 'Former user' end), a.via, a.action,
           replace(a.table_name, '_', ' '),
           case when a.person_id is null then null
                else coalesce((select concat_ws(' ', p.first_name, p.last_name) from people p where p.id = a.person_id), 'deleted person') end
    from audit_log a left join pastors pa on pa.id = a.actor
    where a.church_id = my_church_id()
      and a.at > now() - make_interval(days => greatest(1, least(p_days, 365)))
      and (p_person is null or a.person_id = p_person)
      and (not p_sensitive_only or a.table_name in ('prayer_requests','pressure_points','private_notes','care_flags','quick_notes','child_notes','data_request_summary'))
    order by a.at desc
    limit 500;
end $$;
