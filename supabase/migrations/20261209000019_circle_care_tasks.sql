-- Freeway Care · step 18a: care for the pastor ("My circle") and the church caring (care tasks, meal trains, volunteers). §10d.1–2

-- ── My circle: private to each pastor. Not congregants; never in any shared list. ──
create table public.my_circle (
  id uuid primary key default gen_random_uuid(),
  pastor_id uuid not null default auth.uid() references public.pastors(id) on delete cascade,
  name text not null,
  phone_e164 text,
  relation text not null default 'friend' check (relation in ('accountability','mentor','pastor_friend','counselor','friend','other')),
  rhythm_days int not null default 30 check (rhythm_days between 3 and 180),
  last_contact_at timestamptz,
  created_at timestamptz not null default now()
);
create table public.my_rhythms (
  id uuid primary key default gen_random_uuid(),
  pastor_id uuid not null default auth.uid() references public.pastors(id) on delete cascade,
  label text not null,                       -- "date night", "retreat day", "day off kept"
  every_days int not null default 7 check (every_days between 1 and 365),
  last_done_on date,
  created_at timestamptz not null default now()
);
-- "Someone asked how I'm doing" (from My circle or anyone). Drives the 30-day prompt.
create table public.asked_about_me (
  id uuid primary key default gen_random_uuid(),
  pastor_id uuid not null default auth.uid() references public.pastors(id) on delete cascade,
  circle_id uuid references public.my_circle(id) on delete set null,
  at timestamptz not null default now()
);
alter table public.my_circle enable row level security;
alter table public.my_rhythms enable row level security;
alter table public.asked_about_me enable row level security;
create policy my_circle_own on public.my_circle for all to authenticated using (pastor_id = auth.uid()) with check (pastor_id = auth.uid());
create policy my_rhythms_own on public.my_rhythms for all to authenticated using (pastor_id = auth.uid()) with check (pastor_id = auth.uid());
create policy asked_about_me_own on public.asked_about_me for all to authenticated using (pastor_id = auth.uid()) with check (pastor_id = auth.uid());

-- Gentle cards, never streaks: circle people past their rhythm, my rhythms due, and the 30-day "who asked about you?" prompt.
create or replace function public.my_circle_today()
returns table (kind text, ref_id uuid, label text, detail text)
language sql stable security invoker set search_path = public as $$
  with last_asked as (select max(at) as at from asked_about_me where pastor_id = auth.uid())
  select 'nobody_asked', null::uuid, 'When did someone last ask how you''re doing?',
         case when (select at from last_asked) is null then 'Reach out to someone in your circle.'
              else 'It''s been ' || (current_date - (select at from last_asked)::date) || ' days.' end
  where coalesce((select at from last_asked), '-infinity') < now() - interval '30 days'
    and exists (select 1 from my_circle where pastor_id = auth.uid())
  union all
  select 'circle', c.id, c.name,
         case when c.last_contact_at is null then 'no contact logged yet'
              else ((current_date - c.last_contact_at::date) / 7) || ' weeks since you talked' end
  from my_circle c
  where c.pastor_id = auth.uid() and coalesce(c.last_contact_at, '-infinity') < now() - make_interval(days => c.rhythm_days)
  union all
  select 'rhythm', r.id, r.label, case when r.last_done_on is null then 'not logged yet'
                                       else 'last ' || to_char(r.last_done_on, 'Mon DD') end
  from my_rhythms r
  where r.pastor_id = auth.uid() and coalesce(r.last_done_on, '-infinity'::date) <= current_date - r.every_days
$$;
grant execute on function public.my_circle_today() to authenticated;

-- ── Care volunteers ──
alter table public.people add column care_volunteer bool not null default false,
                          add column volunteer_skills text[] not null default '{}'
                            check (volunteer_skills <@ array['meals','visits','rides','moving','yard','cards','calls','childcare','repairs']);

-- ── Care tasks: a need turned into help from the church. Volunteers only ever see the task text. ──
create table public.care_tasks (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,     -- who's being cared for
  kind text not null check (kind in ('meal_train','hospital_visit','ride','moving','yard','card','call','other')),
  title text not null,                       -- "Meals for the Hendersons after surgery"
  details text,                              -- what the family chose to share (dietary notes, drop-off time). Volunteers see this.
  address text,                              -- only if the family OK'd sharing it
  status text not null default 'open' check (status in ('open','filled','done','cancelled')),
  created_by uuid not null default auth.uid() references public.pastors(id),
  created_at timestamptz not null default now(),
  done_on date
);
create table public.care_task_slots (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  task_id uuid not null references public.care_tasks(id) on delete cascade,
  slot_date date not null,
  volunteer_id uuid references public.people(id) on delete set null,
  status text not null default 'open' check (status in ('open','asked','yes','no','done')),
  asked_at timestamptz, replied_at timestamptz, reminded_on date
);
create index care_task_slots_task on public.care_task_slots (task_id, slot_date);
create or replace function public.set_care_task_church() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'care_tasks' then
    new.church_id := (select church_id from people where id = new.person_id);
  else
    new.church_id := (select church_id from care_tasks where id = new.task_id);
    if new.volunteer_id is not null and (select church_id from people where id = new.volunteer_id) is distinct from new.church_id then
      raise exception 'volunteer from another church' using errcode = 'check_violation';
    end if;
    if new.volunteer_id is not null and is_minor(new.volunteer_id) then
      raise exception 'care volunteers are adults' using errcode = 'check_violation';
    end if;
    if tg_op = 'UPDATE' and new.status is distinct from old.status then
      if new.status = 'asked' then new.asked_at := now(); end if;
      if new.status in ('yes','no') then new.replied_at := now(); end if;
    end if;
  end if;
  return new;
end $$;
create trigger care_tasks_church before insert or update of person_id on public.care_tasks for each row execute function public.set_care_task_church();
create trigger care_task_slots_church before insert or update on public.care_task_slots for each row execute function public.set_care_task_church();

-- Task filled when every slot has a yes; done when every slot is done (and logged on the timeline as care).
create or replace function public.roll_care_task() returns trigger
language plpgsql security definer set search_path = public as $$
declare t uuid := coalesce(new.task_id, old.task_id);
begin
  update care_tasks set
    status = case when status in ('cancelled') then status
                  when not exists (select 1 from care_task_slots s where s.task_id = t and s.status <> 'done') then 'done'
                  when not exists (select 1 from care_task_slots s where s.task_id = t and s.status not in ('yes','done')) then 'filled'
                  else 'open' end,
    done_on = case when not exists (select 1 from care_task_slots s where s.task_id = t and s.status <> 'done') then coalesce(done_on, current_date) end
  where id = t;
  return null;
end $$;
create trigger care_task_slots_roll after insert or update of status or delete on public.care_task_slots
  for each row execute function public.roll_care_task();

alter table public.care_tasks enable row level security;
alter table public.care_task_slots enable row level security;
create policy care_tasks_rw on public.care_tasks for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());
create policy care_task_slots_rw on public.care_task_slots for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());

-- Who could help with a task on a date: willing adults with the matching skill, not the family itself,
-- not already serving in this task, fewest recent asks first (don't wear out the same five people).
create or replace function public.suggest_volunteers(p_task uuid, p_limit int default 8)
returns table (person_id uuid, name text, phone_e164 text, reasons text[])
language sql stable security definer set search_path = public as $$
  with t as (select * from care_tasks where id = p_task and church_id = my_church_id() and is_pastoral()),
  need as (select case t.kind when 'meal_train' then 'meals' when 'hospital_visit' then 'visits' when 'ride' then 'rides'
                             when 'moving' then 'moving' when 'yard' then 'yard' when 'card' then 'cards' when 'call' then 'calls' end as skill
           from t)
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), p.phone_e164,
         array_remove(array[
           case when (select skill from need) = any(p.volunteer_skills) then 'signed up for ' || (select skill from need) end,
           case when exists (select 1 from care_task_slots s where s.volunteer_id = p.id and s.status = 'done') then 'has helped before' end,
           case when not exists (select 1 from care_task_slots s where s.volunteer_id = p.id and s.asked_at > now() - interval '30 days') then 'not asked lately' end
         ], null)
  from people p cross join t
  where p.church_id = t.church_id and p.care_volunteer and p.status not in ('moved','left','deceased')
    and p.phone_e164 is not null and not p.do_not_text and not p.needs_care
    and (p.birthdate is null or age_years(p.birthdate) >= 18)
    and p.id <> t.person_id
    and (p.household_id is null or p.household_id is distinct from (select household_id from people where id = t.person_id))
    and not exists (select 1 from care_task_slots s where s.task_id = t.id and s.volunteer_id = p.id and s.status in ('asked','yes'))
  order by ((select skill from need) = any(p.volunteer_skills)) desc,
           (select count(*) from care_task_slots s where s.volunteer_id = p.id and s.asked_at > now() - interval '30 days'),
           2
  limit least(greatest(p_limit, 1), 30)
$$;
grant execute on function public.suggest_volunteers(uuid, int) to authenticated;

-- Volunteers to remind today (their slot is tomorrow and they said yes). The pastor sends the reminder.
create or replace function public.care_task_reminders()
returns table (slot_id uuid, task_title text, volunteer_id uuid, volunteer text, phone_e164 text, slot_date date, details text)
language sql stable security invoker set search_path = public as $$
  select s.id, t.title, p.id, coalesce(p.nickname, p.first_name), p.phone_e164, s.slot_date, t.details
  from care_task_slots s join care_tasks t on t.id = s.task_id join people p on p.id = s.volunteer_id
  where t.created_by = auth.uid() and s.status = 'yes' and s.slot_date = current_date + 1
    and (s.reminded_on is null or s.reminded_on < current_date) and t.status <> 'cancelled'
  order by s.slot_date
$$;
grant execute on function public.care_task_reminders() to authenticated;
