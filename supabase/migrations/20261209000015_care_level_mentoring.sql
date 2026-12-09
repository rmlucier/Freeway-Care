-- Freeway Care · step 16: Care Level (§8b, the first of exactly two ratings) + Paul/Timothy mentoring.
-- Care Level: pastors/staff only, always with reasons, never shown to the person, never in texts,
-- drafts, batches or exports. Reasons use shared-tier facts only.

create table public.mentorships (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  mentor_id uuid not null references public.people(id) on delete cascade,    -- Paul
  mentee_id uuid not null references public.people(id) on delete cascade,    -- Timothy
  kind text not null default 'paul_timothy' check (kind in ('paul_timothy','barnabas')),
  started_on date default current_date,
  focus text, rhythm_days int not null default 14 check (rhythm_days between 1 and 90),
  status text not null default 'active' check (status in ('proposed','active','paused','completed')),
  last_met_on date, ended_on date, notes text,
  parent_approved bool not null default false,   -- required when the Timothy is under 18
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check (mentor_id <> mentee_id)
);
create unique index mentorships_one_live on public.mentorships (mentor_id, mentee_id, kind) where status in ('proposed','active','paused');

-- same church; minors only as a Timothy, never as a Paul; (same gender is the default the tools enforce)
create or replace function public.check_mentorship() returns trigger
language plpgsql security definer set search_path = public as $$
declare a record; b record;
begin
  select church_id, birthdate into a from people where id = new.mentor_id;
  select church_id, birthdate into b from people where id = new.mentee_id;
  if a.church_id is distinct from b.church_id then
    raise exception 'mentorship across churches' using errcode = 'check_violation';
  end if;
  if a.birthdate is not null and age_years(a.birthdate) < 18 then
    raise exception 'a Paul must be an adult' using errcode = 'check_violation';
  end if;
  if b.birthdate is not null and age_years(b.birthdate) < 18 and not new.parent_approved then
    raise exception 'a minor needs a parent-approved mentor' using errcode = 'check_violation';
  end if;
  new.church_id := a.church_id;
  return new;
end $$;
create trigger mentorships_check before insert or update of mentor_id, mentee_id, parent_approved on public.mentorships
  for each row execute function public.check_mentorship();
create trigger mentorships_touch before update on public.mentorships for each row execute function public.touch_updated_at();
alter table public.mentorships enable row level security;
create policy mentorships_read on public.mentorships for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy mentorships_write on public.mentorships for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());

-- ── Care Level ─────────────────────────────────────────────────────────────
create table public.care_levels (
  person_id uuid primary key references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  level int check (level between 1 and 10),                 -- null while "New"
  band text not null check (band in ('care_now','outreach','connection','next_step','thriving','new')),
  reasons text[] not null default '{}',
  computed_at timestamptz not null default now(),
  override_level int check (override_level between 1 and 10),
  override_reason text, override_by uuid references public.pastors(id), override_until date
);
create table public.care_level_history (
  person_id uuid not null references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  level int, band text not null, at date not null default current_date,
  primary key (person_id, at)
);
alter table public.care_levels enable row level security;
alter table public.care_level_history enable row level security;
create policy care_levels_read on public.care_levels for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy care_level_history_read on public.care_level_history for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
-- writes only through refresh_care_levels() / override_care_level()
revoke insert, update, delete, truncate on public.care_levels, public.care_level_history from anon, authenticated;

create or replace function public.care_band(l int) returns text language sql immutable as $$
  select case when l is null then 'new' when l <= 2 then 'care_now' when l <= 4 then 'outreach'
              when l <= 6 then 'connection' when l <= 8 then 'next_step' else 'thriving' end
$$;

-- Recompute for my church. Cheap enough to run on demand (≈ a few hundred people).
create or replace function public.refresh_care_levels()
returns int
language plpgsql security definer set search_path = public as $$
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
      (select count(*) from attendance a where a.person_id = p.id and a.service_date > current_date - 56) as att_recent,
      (select count(*) from attendance a where a.person_id = p.id and a.service_date between current_date - 168 and current_date - 57) / 2.0 as att_normal,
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
      case when b.att_normal >= 2 and b.att_recent < b.att_normal * 0.5 then -2
           when b.att_recent > 0 and b.att_recent >= b.att_normal * 0.8 then 1 else 0 end as f_att,
      b.in_group, b.serving, b.has_paul, b.is_paul, b.moved_forward, b.streak >= 3 as stopped,
      (b.hard_event is not null and (b.last_real is null or b.last_real < b.hard_event_on))
        or (b.pressure_known_by is not null and (b.last_real is null or b.last_real < b.pressure_on)) as hard,
      b.hard_event, b.pressure_known_by, b.last_real, b.rhythm, b.att_recent, b.att_normal
    from base b
  ), scored as (
    select f.*,
      case when f.needs_care then 1
           when f.is_new then null
           else greatest(1, least(10, 6 + f.f_conv + f.f_att + f.in_group::int + f.serving::int + f.has_paul::int
                                    + f.is_paul::int + f.moved_forward::int - f.stopped::int - 2 * f.hard::int)) end as lvl,
      array_remove(array[
        case when f.needs_care then 'flagged: needs care' end,
        case when f.is_new then 'new: first 6 weeks' end,
        case when f.f_conv = 1 then 'talked recently'
             when f.last_real is null then 'no real conversation yet'
             when f.f_conv = -2 then 'no real conversation in ' || ((current_date - f.last_real) / 7) || ' weeks' end,
        case when f.f_att = 1 then 'here on their usual Sundays' when f.f_att = -2 then 'missing their usual Sundays' end,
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
end $$;

-- Read with override applied; refreshes if stale (> 20h) so no cron is needed.
create or replace function public.care_level_list(p_band text default null)
returns table (person_id uuid, name text, level int, band text, reasons text[], overridden bool,
               override_reason text, assigned_pastor text, computed_at timestamptz)
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then return; end if;
  if not exists (select 1 from care_levels c where c.church_id = my_church_id() and c.computed_at > now() - interval '20 hours') then
    perform refresh_care_levels();
  end if;
  return query
  select c.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
         case when c.override_until >= current_date then c.override_level else c.level end,
         case when c.override_until >= current_date then care_band(c.override_level) else c.band end,
         c.reasons, coalesce(c.override_until >= current_date, false),
         case when c.override_until >= current_date then c.override_reason end,
         pa.name, c.computed_at
  from care_levels c join people p on p.id = c.person_id left join pastors pa on pa.id = p.assigned_pastor
  where c.church_id = my_church_id()
    and (p_band is null or (case when c.override_until >= current_date then care_band(c.override_level) else c.band end) = p_band)
  order by 3 nulls last, 2;
end $$;

-- Pastors (not staff) override with a reason and an expiry (default 30 days).
create or replace function public.override_care_level(p_person uuid, p_level int, p_reason text, p_until date default current_date + 30)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = 'check_violation'; end if;
  if p_level is not null and (p_level < 1 or p_level > 10) then raise exception 'level 1-10' using errcode = 'check_violation'; end if;
  perform refresh_care_levels() where not exists (select 1 from care_levels where person_id = p_person);
  update care_levels set override_level = p_level, override_reason = p_reason, override_by = auth.uid(),
         override_until = case when p_level is null then null else p_until end
  where person_id = p_person and church_id = my_church_id();
  if not found then raise exception 'no care level for that person' using errcode = 'no_data_found'; end if;
end $$;

revoke execute on function public.refresh_care_levels(), public.care_level_list(text),
  public.override_care_level(uuid, int, text, date) from public, anon;
grant execute on function public.refresh_care_levels(), public.care_level_list(text),
  public.override_care_level(uuid, int, text, date), public.care_band(int) to authenticated;
