-- Freeway Care · step 17: church calendar → personal invitations (§10a).
-- Invitations, not announcements: Claude suggests who, the pastor invites. Max one event mention per person per week.

alter table public.churches add column calendar_ical_url text;

create table public.church_events (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  source text not null default 'ical' check (source in ('ical','pco','manual')),
  source_id text not null,
  title text not null,
  starts_at timestamptz not null, ends_at timestamptz, all_day bool not null default false,
  location text,
  audience text[] not null default '{}' check (audience <@ array['men','women','couples','parents_kids_under_12','youth','everyone','guests','serving']),
  kind text check (kind in ('gathering','group','class','serve','outreach','special_service','social')),
  signup_url text,
  invite_priority int not null default 0 check (invite_priority between 0 and 3),
  cancelled bool not null default false,
  updated_at timestamptz not null default now(),
  unique (church_id, source, source_id)
);
create index church_events_when on public.church_events (church_id, starts_at);

create table public.event_registrations (
  church_id uuid not null references public.churches(id),
  event_id uuid not null references public.church_events(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  status text not null check (status in ('registered','attended','no_show')),
  updated_at timestamptz not null default now(),
  primary key (event_id, person_id)
);
create table public.event_invites (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  event_id uuid not null references public.church_events(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  pastor_id uuid not null default auth.uid() references public.pastors(id),
  invited_at timestamptz not null default now(),
  via text not null check (via in ('pick','batch','manual'))
);
create index event_invites_person on public.event_invites (person_id, invited_at desc);

create or replace function public.set_event_church() returns trigger
language plpgsql as $$
begin
  new.church_id := coalesce(new.church_id, public.my_church_id());
  return new;
end $$;
create trigger church_events_church before insert on public.church_events for each row execute function public.set_event_church();
create trigger event_registrations_church before insert on public.event_registrations for each row execute function public.set_event_church();
create trigger event_invites_church before insert on public.event_invites for each row execute function public.set_event_church();
create trigger church_events_touch before update on public.church_events for each row execute function public.touch_updated_at();
create trigger event_registrations_touch before update on public.event_registrations for each row execute function public.touch_updated_at();

alter table public.church_events enable row level security;
alter table public.event_registrations enable row level security;
alter table public.event_invites enable row level security;
create policy church_events_read on public.church_events for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy church_events_admin on public.church_events for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());
create policy event_registrations_rw on public.event_registrations for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff())
  with check (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy event_invites_read on public.event_invites for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy event_invites_insert on public.event_invites for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastoral() and pastor_id = auth.uid());

-- Does this person fit the event's audience? Returns the plain reason, or null.
create or replace function public.event_audience_reason(e public.church_events, p public.people)
returns text
language sql stable security definer set search_path = public as $$
  select case
    when e.audience = '{}' or 'everyone' = any(e.audience) then 'everyone'
    when 'men' = any(e.audience) and p.gender = 'm' then 'men'
    when 'women' = any(e.audience) and p.gender = 'f' then 'women'
    when 'couples' = any(e.audience) and exists (select 1 from people s where s.household_id = p.household_id and s.id <> p.id
           and p.household_id is not null and s.gender is distinct from p.gender and (s.birthdate is null or age_years(s.birthdate) >= 18)
           and s.status not in ('moved','left','deceased')) then 'married'
    when 'parents_kids_under_12' = any(e.audience) and p.household_id is not null and exists (select 1 from people k
           where k.household_id = p.household_id and k.birthdate > current_date - interval '12 years') then 'kids under 12'
    when 'youth' = any(e.audience) and p.household_id is not null and exists (select 1 from people k
           where k.household_id = p.household_id and k.birthdate between current_date - interval '18 years' and current_date - interval '12 years') then 'parent of a teen'
    when 'guests' = any(e.audience) and (p.status = 'guest' or p.first_visit_on >= current_date - 180) then 'newer here'
    when 'serving' = any(e.audience) and exists (select 1 from group_members gm join groups g on g.id = gm.group_id
           where gm.person_id = p.id and not g.archived and g.kind = 'serve_team') then 'serves'
  end
$$;

-- Best-fit adults in the care pool for one event, not registered, not mentioned an event this week, never needs_care,
-- new guests only for low-barrier events. Next-step matches first, then my own people.
create or replace function public.who_should_i_invite(p_event uuid, p_limit int default 15, p_mine_only bool default false)
returns table (person_id uuid, name text, reasons text[], assigned_to_me bool)
language plpgsql volatile security definer set search_path = public as $$
declare e church_events;
begin
  if not is_pastoral() then return; end if;
  select * into e from church_events where id = p_event and church_id = my_church_id();
  if e.id is null then raise exception 'no such event' using errcode = 'no_data_found'; end if;
  return query
  with c as (
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as nm, p.assigned_pastor = auth.uid() as mine,
      event_audience_reason(e, p) as fit,
      p.next_step is not null and (position(lower(split_part(e.title, ' ', 1)) in lower(p.next_step)) > 0
        or (e.kind is not null and position(e.kind in lower(p.next_step)) > 0)) as step_match,
      p.next_step,
      not exists (select 1 from event_registrations r join church_events x on x.id = r.event_id
                  where r.person_id = p.id and r.status = 'attended' and lower(x.title) = lower(e.title)) as never_been,
      coalesce(p.first_visit_on >= current_date - 42, false) as is_new
    from people p
    where p.church_id = e.church_id and in_care_pool(p) and not p.needs_care and not coalesce(p.do_not_text, false)
      and (p.birthdate is null or age_years(p.birthdate) >= 18)
      and not exists (select 1 from event_registrations r where r.event_id = e.id and r.person_id = p.id)
      and not exists (select 1 from event_invites i where i.person_id = p.id and i.invited_at > now() - interval '7 days')
  )
  select c.id, c.nm,
    array_remove(array[
      case when c.fit <> 'everyone' then 'fits: ' || c.fit end,
      case when c.step_match then 'next step: ' || c.next_step end,
      case when c.never_been then 'hasn''t been to one' end,
      case when c.is_new then 'new: low-barrier invite' end], null),
    coalesce(c.mine, false)
  from c
  where c.fit is not null
    and (not c.is_new or coalesce(e.kind, 'gathering') in ('gathering','social','special_service'))
    and (not p_mine_only or c.mine)
  order by c.step_match desc, c.mine desc nulls last, c.never_been desc, c.nm
  limit least(greatest(p_limit, 1), 80);
end $$;

-- Follow-ups after events for my people: attended → "how'd you like it?" next day;
-- registered but no-show → "missed you, everything ok?" 2–5 days later. Skipped once we've talked since.
create or replace function public.event_followups()
returns table (person_id uuid, name text, event_id uuid, event_title text, kind text, event_day date)
language sql volatile security definer set search_path = public as $$
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), e.id, e.title,
         case when r.status = 'attended' then 'how_was_it' else 'missed_you' end,
         (e.starts_at at time zone ch.timezone)::date
  from event_registrations r
  join church_events e on e.id = r.event_id
  join churches ch on ch.id = e.church_id
  join people p on p.id = r.person_id
  where is_pastoral() and e.church_id = my_church_id() and p.assigned_pastor = auth.uid() and not e.cancelled
    and (p.birthdate is null or age_years(p.birthdate) >= 16)
    and ((r.status = 'attended' and coalesce(e.ends_at, e.starts_at) between now() - interval '3 days' and now() - interval '12 hours')
      or (r.status = 'no_show' and e.starts_at between now() - interval '6 days' and now() - interval '2 days'))
    and not exists (select 1 from contact_events c where c.person_id = p.id and c.occurred_at > coalesce(e.ends_at, e.starts_at))
  order by 6, 2
$$;

-- Event angle for a person: the best upcoming event (3–14 days) that fits them, if they haven't had an event mention this week.
create or replace function public.event_angle(p_person uuid)
returns table (event_id uuid, title text, starts_at timestamptz, why text)
language plpgsql volatile security definer set search_path = public as $$
declare p people;
begin
  if not is_pastoral() then return; end if;
  select * into p from people where id = p_person and church_id = my_church_id();
  if p.id is null or p.needs_care or exists (select 1 from event_invites i where i.person_id = p.id and i.invited_at > now() - interval '7 days') then return; end if;
  return query
  select e.id, e.title, e.starts_at,
         case when p.next_step is not null and position(lower(split_part(e.title, ' ', 1)) in lower(p.next_step)) > 0 then 'matches their next step'
              when not exists (select 1 from event_registrations r join church_events x on x.id = r.event_id
                               where r.person_id = p.id and r.status = 'attended' and lower(x.title) = lower(e.title)) then 'hasn''t been to one'
              else 'fits them' end
  from church_events e
  where e.church_id = p.church_id and not e.cancelled and e.starts_at between now() + interval '3 days' and now() + interval '14 days'
    and event_audience_reason(e, p) is not null
    and not exists (select 1 from event_registrations r where r.event_id = e.id and r.person_id = p.id)
    and (p.first_visit_on is null or p.first_visit_on < current_date - 42 or coalesce(e.kind, 'gathering') in ('gathering','social','special_service'))
    and (e.audience <> '{}' or e.invite_priority > 0)   -- untagged everyday events don't make an angle unless boosted
  order by (p.next_step is not null and position(lower(split_part(e.title, ' ', 1)) in lower(p.next_step)) > 0) desc,
           e.invite_priority desc, (event_audience_reason(e, p) <> 'everyone') desc, e.starts_at
  limit 1;
end $$;

revoke execute on function public.who_should_i_invite(uuid, int, bool), public.event_followups(), public.event_angle(uuid),
  public.event_audience_reason(public.church_events, public.people) from public, anon;
grant execute on function public.who_should_i_invite(uuid, int, bool), public.event_followups(), public.event_angle(uuid),
  public.event_audience_reason(public.church_events, public.people) to authenticated;

-- Event batches: a batch whose occasion is 'event:<id>' records an invite for each person once their draft is sent.
create or replace function public.log_event_invite_from_draft() returns trigger
language plpgsql security definer set search_path = public as $$
declare b batches; ev uuid;
begin
  if new.status not in ('sent','manual') or old.status = new.status then return new; end if;
  select * into b from batches where id = new.batch_id;
  if b.occasion is null or b.occasion not like 'event:%' then return new; end if;
  begin ev := substr(b.occasion, 7)::uuid; exception when others then return new; end;
  insert into event_invites (church_id, event_id, person_id, pastor_id, via)
  select new.church_id, ev, x.person_id, b.created_by, 'batch'
  from (select new.person_id as person_id where new.person_id is not null
        union select tm.person_id from thread_members tm where tm.thread_id = new.thread_id) x
  where exists (select 1 from church_events e where e.id = ev);
  return new;
end $$;
create trigger drafts_event_invite after update of status on public.drafts
  for each row execute function public.log_event_invite_from_draft();
