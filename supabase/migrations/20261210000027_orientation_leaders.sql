-- Freeway Care · step 23: orientation (§13b), pastor invites, leader role (§4 Leaders column).

-- ── Orientation progress ──────────────────────────────────────────────────────
-- Step number only. The admin sees which step someone is on, never anything they typed.
create table public.orientation_progress (
  pastor_id uuid primary key references public.pastors(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  step int not null default 1 check (step between 1 and 17),
  practice_mode bool not null default true,
  completed_at timestamptz,
  day1_tip_seen bool not null default false,
  day7_answer text check (day7_answer in ('too_many','too_few','about_right')),
  updated_at timestamptz not null default now()
);
alter table public.orientation_progress enable row level security;
create policy orientation_own on public.orientation_progress for all to authenticated
  using (pastor_id = auth.uid())
  with check (pastor_id = auth.uid() and church_id = public.my_church_id());
create trigger orientation_touch before update on public.orientation_progress
  for each row execute function public.touch_updated_at();

-- People already using the app as admin have been through it (Roy). Everyone else starts at step 1.
insert into public.orientation_progress (pastor_id, church_id, step, practice_mode, completed_at)
select id, church_id, case when role = 'admin' then 17 else 1 end, role <> 'admin',
       case when role = 'admin' then now() end
from public.pastors where active
on conflict do nothing;

-- How many people a day Today offers (Day 7 check adjusts it). Default 3 per §7.
alter table public.pastors add column daily_count int not null default 3 check (daily_count between 1 and 5);

create or replace function public.my_orientation()
returns public.orientation_progress language plpgsql security definer set search_path = public as $$
declare r orientation_progress;
begin
  if my_church_id() is null then raise exception 'not signed in' using errcode = 'insufficient_privilege'; end if;
  insert into orientation_progress (pastor_id, church_id) values (auth.uid(), my_church_id()) on conflict do nothing;
  select * into r from orientation_progress where pastor_id = auth.uid();
  return r;
end $$;

-- Moves forward one step at a time (the app only calls this once the step is actually done),
-- or back to any earlier step ("Walk me through it again").
create or replace function public.set_orientation_step(p_step int)
returns void language plpgsql security definer set search_path = public as $$
declare cur int;
begin
  select step into cur from my_orientation();
  if p_step < 1 or p_step > 16 or p_step > cur + 1 then
    raise exception 'one step at a time' using errcode = 'check_violation';
  end if;
  update orientation_progress set step = p_step,
    practice_mode = case when completed_at is null then true else practice_mode end
  where pastor_id = auth.uid();
end $$;

create or replace function public.replay_orientation(p_step int default 1)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform my_orientation();
  update orientation_progress set step = greatest(1, least(p_step, 16)), practice_mode = true
  where pastor_id = auth.uid();
end $$;

create or replace function public.finish_orientation()
returns void language plpgsql security definer set search_path = public as $$
begin
  if (select step from my_orientation()) < 16 then
    raise exception 'finish the steps first' using errcode = 'check_violation';
  end if;
  update orientation_progress set step = 17, practice_mode = false,
    completed_at = coalesce(completed_at, now())
  where pastor_id = auth.uid();
end $$;

create or replace function public.orientation_tip_seen()
returns void language sql security definer set search_path = public as $$
  update orientation_progress set day1_tip_seen = true where pastor_id = auth.uid()
$$;

-- Day 7 check: "Too many people, too few, or about right?" adjusts the daily count by one.
create or replace function public.orientation_day7(p_answer text)
returns int language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if p_answer not in ('too_many','too_few','about_right') then raise exception 'bad answer'; end if;
  update orientation_progress set day7_answer = p_answer where pastor_id = auth.uid() and day7_answer is null;
  if not found then return (select daily_count from pastors where id = auth.uid()); end if;
  update pastors set daily_count = greatest(1, least(5, daily_count + case p_answer
      when 'too_many' then -1 when 'too_few' then 1 else 0 end))
  where id = auth.uid() returning daily_count into n;
  return n;
end $$;

-- What the app shows: the step, practice mode, and whether the Day 1 / Day 7 cards are due.
create or replace function public.orientation_state()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r orientation_progress;
begin
  r := my_orientation();
  return jsonb_build_object(
    'step', r.step, 'practice_mode', r.practice_mode, 'done', r.completed_at is not null,
    'role', my_role(),
    'day1_tip', r.completed_at is not null and not r.day1_tip_seen,
    'day7_check', r.completed_at is not null and r.day7_answer is null and r.completed_at < now() - interval '7 days',
    'daily_count', (select daily_count from pastors where id = auth.uid()));
end $$;

-- Admin: who is where. Step only, no content.
create or replace function public.orientation_overview()
returns table (pastor_id uuid, name text, role text, step int, done bool, updated_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
    select p.id, p.name, p.role, coalesce(o.step, 1), o.completed_at is not null, o.updated_at
    from pastors p left join orientation_progress o on o.pastor_id = p.id
    where p.church_id = my_church_id() and p.active
    order by o.completed_at nulls first, p.name;
end $$;

-- Today honors the pastor's daily count (Day 7 check). Pinned items are never capped.
create or replace function public.get_today(p_limit int default null)
returns table (person_id uuid, name text, section text, reason text, suggest text, opener text, pick_status text)
language plpgsql volatile as $$
declare me uuid := auth.uid();
        n int;
begin
  if me is null then raise exception 'not signed in'; end if;
  n := greatest(0, least(coalesce(p_limit, (select daily_count from pastors where id = me), 3), 5));
  if not pastor_resting(me) and not exists (select 1 from daily_picks d where d.pastor_id = me and d.pick_date = current_date) then
    insert into daily_picks (church_id, pastor_id, pick_date, person_id, reason)
    select my_church_id(), me, current_date, q.person_id, q.reason
    from care_queue(me) q
    where q.priority > 2
      and not exists (select 1 from daily_picks y where y.pastor_id = me and y.pick_date = current_date - 1 and y.person_id = q.person_id)
    limit n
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

-- ── Invites (admin: "Invite a pastor") ────────────────────────────────────────
-- The `invite` Edge Function makes the sign-in account; these run as the owner from there only.
alter table public.churches add column app_download_url text;

create table public.pastor_invites (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  email text not null,
  name text not null,
  phone_e164 text,
  gender text check (gender in ('m','f')),
  role text not null check (role in ('pastor','staff','children_pastor','youth_pastor','leader')),
  invited_by uuid not null references public.pastors(id),
  user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  accepted_at timestamptz
);
alter table public.pastor_invites enable row level security;
create policy invites_admin_read on public.pastor_invites for select to authenticated
  using (church_id = public.my_church_id() and public.is_admin());

create or replace function public.begin_invite(p_admin uuid, p_email text, p_name text, p_phone text,
                                               p_gender text, p_role text)
returns uuid language plpgsql security definer set search_path = public as $$
declare ch uuid; v_id uuid;
begin
  select church_id into ch from pastors where id = p_admin and role = 'admin' and active;
  if ch is null then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'bad email' using errcode = 'check_violation'; end if;
  if coalesce(trim(p_name), '') = '' then raise exception 'name needed' using errcode = 'check_violation'; end if;
  insert into pastor_invites (church_id, email, name, phone_e164, gender, role, invited_by)
  values (ch, lower(trim(p_email)), trim(p_name), nullif(trim(p_phone), ''), p_gender, p_role, p_admin)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.finish_invite(p_invite uuid, p_user uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare i pastor_invites;
begin
  update pastor_invites set user_id = p_user, accepted_at = now() where id = p_invite and user_id is null returning * into i;
  if i.id is null then raise exception 'invite not found'; end if;
  insert into pastors (id, church_id, name, phone_e164, role, gender)
  values (p_user, i.church_id, i.name, i.phone_e164, i.role, i.gender);
  insert into orientation_progress (pastor_id, church_id) values (p_user, i.church_id) on conflict do nothing;
  return jsonb_build_object('name', i.name, 'phone', i.phone_e164,
    'download_url', (select app_download_url from churches where id = i.church_id));
end $$;

revoke execute on function public.begin_invite(uuid, text, text, text, text, text),
  public.finish_invite(uuid, uuid) from public, anon, authenticated;

-- ── Leaders (§4): only their assigned people ─────────────────────────────────
create or replace function public.is_leader_user() returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() = 'leader', false)
$$;

create table public.leader_assignments (
  leader_id uuid not null references public.pastors(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  assigned_by uuid references public.pastors(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (leader_id, person_id)
);
alter table public.leader_assignments enable row level security;
create policy leader_assign_admin on public.leader_assignments for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());
create policy leader_assign_own on public.leader_assignments for select to authenticated
  using (leader_id = auth.uid());

create or replace function public.check_leader_assignment() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from pastors where id = new.leader_id and role = 'leader' and church_id = new.church_id) then
    raise exception 'not a leader in this church' using errcode = 'check_violation';
  end if;
  if not exists (select 1 from people where id = new.person_id and church_id = new.church_id) then
    raise exception 'person not in this church' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger leader_assignment_check before insert or update on public.leader_assignments
  for each row execute function public.check_leader_assignment();

create or replace function public.leader_has(p uuid) returns bool
language sql stable security definer set search_path = public as $$
  select is_leader_user() and exists (select 1 from leader_assignments a where a.leader_id = auth.uid() and a.person_id = p)
$$;

-- Admin assigns. Leaders never assign themselves.
create or replace function public.assign_to_leader(p_leader uuid, p_person uuid, p_on bool default true)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_on then
    insert into leader_assignments (leader_id, person_id, church_id, assigned_by)
    values (p_leader, p_person, my_church_id(), auth.uid()) on conflict do nothing;
  else
    delete from leader_assignments where leader_id = p_leader and person_id = p_person and church_id = my_church_id();
  end if;
end $$;

-- Care Level for a leader's own people: color, label, reasons. Never rings.
create or replace function public.leader_band(p uuid) returns text
language sql stable security definer set search_path = public as $$
  select case when c.override_until >= current_date then care_band(c.override_level) else c.band end
  from care_levels c where c.person_id = p
$$;

create or replace function public.leader_my_people()
returns table (person_id uuid, name text, phone text, do_not_text bool, band text, band_label text,
               reasons text[], last_contact timestamptz, days_since int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_leader_user() then raise exception 'leaders only' using errcode = 'insufficient_privilege'; end if;
  return query
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), p.phone_e164, p.do_not_text,
           leader_band(p.id), fam_band_label(leader_band(p.id)),
           (select c.reasons from care_levels c where c.person_id = p.id),
           lc.at, (current_date - lc.at::date)::int
    from leader_assignments a join people p on p.id = a.person_id
    left join lateral (select max(e.occurred_at) as at from contact_events e
                       where e.person_id = p.id and e.pastor_id = auth.uid()) lc on true
    where a.leader_id = auth.uid() and p.status not in ('moved','left','deceased')
    order by lc.at nulls first, p.first_name;
end $$;

-- One person: basics, family dates, Care Level, own contacts, own promises.
create or replace function public.leader_person(p uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare x people;
begin
  if not leader_has(p) then raise exception 'not one of your people' using errcode = 'insufficient_privilege'; end if;
  select * into x from people where id = p;
  return jsonb_build_object(
    'id', x.id, 'name', concat_ws(' ', coalesce(x.nickname, x.first_name), x.last_name),
    'phone', x.phone_e164, 'email', x.email, 'do_not_text', x.do_not_text,
    'birthday', to_char(x.birthdate, 'Mon DD'),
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
end $$;

create or replace function public.leader_log_contact(p_person uuid, p_channel text default 'sms',
                                                     p_direction text default 'out', p_source text default 'manual')
returns void language plpgsql security definer set search_path = public as $$
begin
  if not leader_has(p_person) then raise exception 'not one of your people' using errcode = 'insufficient_privilege'; end if;
  insert into contact_events (church_id, person_id, pastor_id, channel, direction, source)
  values (my_church_id(), p_person, auth.uid(), p_channel, p_direction, p_source);
end $$;

create or replace function public.leader_add_promise(p_person uuid, p_promise text, p_due date default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not leader_has(p_person) then raise exception 'not one of your people' using errcode = 'insufficient_privilege'; end if;
  insert into promises (church_id, person_id, author_pastor, promise, due_on)
  values (my_church_id(), p_person, auth.uid(), p_promise, p_due) returning id into v_id;
  return v_id;
end $$;

create or replace function public.leader_finish_promise(p_id uuid, p_status text default 'done')
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('done','dropped') then raise exception 'bad status'; end if;
  update promises set status = p_status, done_on = case when p_status = 'done' then current_date end
  where id = p_id and author_pastor = auth.uid() and leader_has(person_id);
  if not found then raise exception 'not your promise' using errcode = 'insufficient_privilege'; end if;
end $$;

revoke execute on function public.leader_my_people(), public.leader_person(uuid),
  public.leader_log_contact(uuid, text, text, text), public.leader_add_promise(uuid, text, date),
  public.leader_finish_promise(uuid, text), public.assign_to_leader(uuid, uuid, bool),
  public.orientation_overview(), public.orientation_state(), public.orientation_day7(text),
  public.my_orientation(), public.set_orientation_step(int), public.replay_orientation(int),
  public.finish_orientation(), public.orientation_tip_seen() from public, anon;
grant execute on function public.leader_my_people(), public.leader_person(uuid),
  public.leader_log_contact(uuid, text, text, text), public.leader_add_promise(uuid, text, date),
  public.leader_finish_promise(uuid, text), public.assign_to_leader(uuid, uuid, bool),
  public.orientation_overview(), public.orientation_state(), public.orientation_day7(text),
  public.my_orientation(), public.set_orientation_step(int), public.replay_orientation(int),
  public.finish_orientation(), public.orientation_tip_seen() to authenticated;
