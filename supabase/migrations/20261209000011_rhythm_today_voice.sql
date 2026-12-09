-- Step 8 + 9 backend: voice profile, banned phrases, draft edits, rhythm engine (care_queue), daily picks / Today.

-- ── Voice (§12a) ────────────────────────────────────────────────────────────
create table public.voice_profiles (
  pastor_id uuid primary key references public.pastors(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  profile_md text not null default '',
  samples text[] not null default '{}',
  updated_at timestamptz not null default now()
);
alter table public.voice_profiles enable row level security;
create policy voice_own on public.voice_profiles for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());

create table public.banned_phrases (
  id uuid primary key default gen_random_uuid(),
  church_id uuid references public.churches(id),          -- null = built-in, every church
  phrase text not null,
  is_regex bool not null default false,
  scope text not null default 'all' check (scope in ('all','batch','opener')),
  note text
);
alter table public.banned_phrases enable row level security;
create policy banned_read on public.banned_phrases for select to authenticated
  using (church_id is null or church_id = public.my_church_id());
create policy banned_admin on public.banned_phrases for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());
insert into public.banned_phrases (phrase, is_regex, note) values
  ('just wanted to reach out', false, null), ('hope this finds you well', false, null),
  ('in this season', false, null), ('journey', false, null), ('navigate', false, null),
  ('blessed season', false, null), ('thinking of you during this time', false, null),
  ('don''t hesitate', false, null), ('touch base', false, null), ('circle back', false, null),
  ('—', false, 'em dash'), (';', false, 'semicolon');

create table public.draft_edits (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  original text not null,
  edited text not null,
  context text not null check (context in ('opener','batch')),
  created_at timestamptz not null default now()
);
alter table public.draft_edits enable row level security;
create policy draft_edits_own on public.draft_edits for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());

-- ── Daily picks (§12) ──────────────────────────────────────────────────────
create table public.daily_picks (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  pick_date date not null,
  person_id uuid not null references public.people(id) on delete cascade,
  reason text not null,
  opener text,
  status text not null default 'shown' check (status in ('shown','texted','called','skipped','snoozed')),
  created_at timestamptz not null default now(),
  unique (pastor_id, pick_date, person_id)
);
alter table public.daily_picks enable row level security;
create policy picks_own on public.daily_picks for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());

-- Prayer check-back dates are scheduling metadata, not content: readable (RLS still limits rows).
grant select (check_back_on, status) on public.prayer_requests to authenticated;

-- ── Rhythm engine (§8) ─────────────────────────────────────────────────────
-- One row per person in the pastor's care pool who should be considered today, best first.
-- priority: 1 needs care · 2 waiting · 3 promise due · 4 prayer check-back · 5 birthday/anniversary
--           6 life event · 7 missed Sundays · 8 past rhythm. Runs as the caller: RLS applies.
create or replace function public.care_queue(p_pastor uuid default auth.uid())
returns table (person_id uuid, name text, priority int, reason text, suggest text,
               overdue_by int, unanswered_streak int, do_not_text bool)
language sql stable as $$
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
      (next_occurrence(b.birthdate) - current_date between 0 and 1) as birthday,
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
$$;

-- Resting today? (weekly day off or vacation range)
create or replace function public.pastor_resting(p_pastor uuid default auth.uid(), p_day date default current_date)
returns bool language sql stable as $$
  select exists (select 1 from pastor_rest r where r.pastor_id = p_pastor
    and (r.weekday = extract(dow from p_day)::int or p_day between r.starts_on and r.ends_on))
$$;

-- Today (§9 screen 1): pinned (needs care + waiting) and up to 3 picks. Picks are chosen once per day
-- (Claude's 6:00 job can set them with openers first); never the same person two days running.
create or replace function public.get_today(p_limit int default 3)
returns table (person_id uuid, name text, section text, reason text, suggest text, opener text, pick_status text)
language plpgsql volatile as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not signed in'; end if;
  if not pastor_resting(me) and not exists (select 1 from daily_picks d where d.pastor_id = me and d.pick_date = current_date) then
    insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason)
    select my_church_id(), me, current_date, q.person_id, q.reason
    from care_queue(me) q
    where q.priority > 2
      and not exists (select 1 from daily_picks y where y.pastor_id = me and y.pick_date = current_date - 1 and y.person_id = q.person_id)
    limit greatest(0, least(p_limit, 3))
    on conflict do nothing;
  end if;
  return query
    select q.person_id, q.name, 'pinned'::text, q.reason, q.suggest, null::text, null::text
      from care_queue(me) q where q.priority <= 2
    union all
    select d.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), 'today', d.reason,
           coalesce(q.suggest, 'text'), d.opener, d.status
      from daily_picks d join people p on p.id = d.person_id
      left join care_queue(me) q on q.person_id = d.person_id
     where d.pastor_id = me and d.pick_date = current_date and d.status in ('shown')
       and not exists (select 1 from care_queue(me) q2 where q2.person_id = d.person_id and q2.priority <= 2);
end $$;
grant execute on function public.care_queue(uuid), public.pastor_resting(uuid, date), public.get_today(int) to authenticated;

-- The 6:00 job (or the pastor via Claude) picks today's people with openers.
create or replace function public.set_daily_pick(p_person uuid, p_reason text, p_opener text)
returns void language sql volatile as $$
  insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason, opener)
  values (my_church_id(), auth.uid(), current_date, p_person, p_reason, p_opener)
  on conflict (pastor_id, pick_date, person_id) do update set reason = excluded.reason, opener = excluded.opener
$$;
grant execute on function public.set_daily_pick(uuid, text, text) to authenticated;
