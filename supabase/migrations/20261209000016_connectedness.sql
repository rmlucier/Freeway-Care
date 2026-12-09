-- Freeway Care · step 16a: Connectedness rings (§8c), the SECOND and last rating.
-- Pastors/staff only, always with reasons, never shown to the person, never in texts, drafts,
-- batches, pushes or exports. Never shown to leaders or care volunteers.

create table public.vibe_checks (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  staff_id uuid not null references public.pastors(id) on delete cascade default auth.uid(),
  ring text not null check (ring in ('core','connected','fringe','unknown')),
  checked_on date not null default current_date
);
create index vibe_checks_person on public.vibe_checks (person_id, checked_on desc);
alter table public.vibe_checks enable row level security;
-- A vibe is a human tap: own rows only; Claude never writes one.
create policy vibe_checks_own_read on public.vibe_checks for select to authenticated
  using (staff_id = auth.uid());
create policy vibe_checks_insert on public.vibe_checks for insert to authenticated
  with check (staff_id = auth.uid() and church_id = public.my_church_id() and public.is_pastor_or_staff()
              and coalesce(current_setting('app.via', true), '') <> 'claude');
create or replace function public.vibe_church() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if coalesce(current_setting('app.via', true), '') = 'claude' then
    raise exception 'a vibe check is a human tap; Claude never writes one' using errcode = 'insufficient_privilege';
  end if;
  new.church_id := (select church_id from people where id = new.person_id);
  return new;
end $$;
create trigger vibe_checks_church before insert on public.vibe_checks for each row execute function public.vibe_church();

create table public.connectedness (
  person_id uuid primary key references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  ring text not null check (ring in ('core','connected','fringe','new')),
  score int check (score between 0 and 8),            -- internal only, never displayed
  reasons text[] not null default '{}',
  data_ring text, vibe_ring text, vibe_count int not null default 0,
  computed_at timestamptz not null default now(),
  override_ring text check (override_ring in ('core','connected','fringe')),
  override_reason text, override_by uuid references public.pastors(id), override_until date
);
create table public.connectedness_history (
  person_id uuid not null references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  ring text not null, at date not null default current_date,
  primary key (person_id, at)
);
alter table public.connectedness enable row level security;
alter table public.connectedness_history enable row level security;
create policy connectedness_read on public.connectedness for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy connectedness_history_read on public.connectedness_history for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
revoke insert, update, delete, truncate on public.connectedness, public.connectedness_history from anon, authenticated;

create or replace function public.ring_name(n int) returns text language sql immutable as $$
  select case n when 0 then 'fringe' when 1 then 'connected' when 2 then 'core' end
$$;
create or replace function public.ring_num(r text) returns int language sql immutable as $$
  select case r when 'fringe' then 0 when 'connected' then 1 when 'core' then 2 end
$$;
create or replace function public.ring_of_score(s8 int) returns int language sql immutable as $$
  select case when s8 <= 2 then 0 when s8 <= 5 then 1 else 2 end
$$;

create or replace function public.refresh_connectedness()
returns int
language plpgsql security definer set search_path = public as $$
declare ch uuid := my_church_id(); n int; has_events bool;
begin
  if ch is null or not is_pastor_or_staff() then return 0; end if;
  has_events := exists (select 1 from attendance where church_id = ch and extract(dow from service_date) <> 0
                          and service_date > current_date - 90);
  with base as (
    select p.id, p.first_visit_on,
      exists (select 1 from attendance a where a.person_id = p.id) as tracked,
      (select count(*) from attendance a where a.person_id = p.id and extract(dow from a.service_date) = 0
         and a.service_date > current_date - 84)::int as sundays,
      (select count(*) from attendance a where a.person_id = p.id and extract(dow from a.service_date) <> 0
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
      case when b.tracked then case when b.sundays >= 8 then 2 when b.sundays >= 4 then 1 else 0 end end as i_att,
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
      greatest(r.d_ring - 1, least(r.d_ring + 1, ring_of_score(r.t8))) as ring_n
    from r
  ), up as (
    insert into connectedness (person_id, church_id, ring, score, reasons, data_ring, vibe_ring, vibe_count, computed_at)
    select fin.id, ch,
      case when fin.is_new then 'new' else ring_name(fin.ring_n) end,
      case when fin.is_new then null else fin.t8 end,
      array_remove(array[
        case when fin.is_new then 'new: first 6 weeks' end,
        case when fin.i_att is null then 'Sundays not tracked'
             else 'here ' || fin.sundays || ' of the last 12 Sundays' end,
        case when fin.leads then 'leads a group or team' end,
        case when fin.in_group then 'in a group' end,
        case when fin.serving then 'serving' end,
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
end $$;

-- Ring with override applied, plus Care Level band so both ratings read at once. Lazy refresh (> 20h).
create or replace function public.connectedness_list(p_ring text default null)
returns table (person_id uuid, name text, ring text, reasons text[], data_ring text, vibe_ring text,
               disagree bool, overridden bool, override_reason text, care_band text, assigned_pastor text, gender text)
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then return; end if;
  if not exists (select 1 from connectedness c where c.church_id = my_church_id() and c.computed_at > now() - interval '20 hours') then
    perform refresh_connectedness();
  end if;
  if not exists (select 1 from care_levels l where l.church_id = my_church_id() and l.computed_at > now() - interval '20 hours') then
    perform refresh_care_levels();
  end if;
  return query
  select c.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
         case when c.override_until >= current_date then c.override_ring else c.ring end,
         c.reasons, c.data_ring, c.vibe_ring,
         coalesce(abs(ring_num(c.data_ring) - ring_num(c.vibe_ring)) > 1, false),
         coalesce(c.override_until >= current_date, false),
         case when c.override_until >= current_date then c.override_reason end,
         (select case when l.override_until >= current_date then care_band(l.override_level) else l.band end
            from care_levels l where l.person_id = c.person_id),
         pa.name, p.gender
  from connectedness c join people p on p.id = c.person_id left join pastors pa on pa.id = p.assigned_pastor
  where c.church_id = my_church_id() and in_care_pool(p)
    and (p_ring is null or (case when c.override_until >= current_date then c.override_ring else c.ring end) = p_ring)
  order by array_position(array['core','connected','fringe','new'], case when c.override_until >= current_date then c.override_ring else c.ring end), 2;
end $$;

-- Who moved rings in the last p_days (by history). Out = dropped a ring; in = moved inward.
create or replace function public.ring_movement(p_days int default 30)
returns table (person_id uuid, name text, from_ring text, to_ring text, direction text, reasons text[])
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then return; end if;
  perform 1 from connectedness_list() limit 1;   -- refresh if stale
  return query
  with past as (
    select distinct on (h.person_id) h.person_id, h.ring from connectedness_history h
    where h.church_id = my_church_id() and h.at <= current_date - p_days and h.ring <> 'new'
    order by h.person_id, h.at desc
  )
  select c.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), past.ring, c.ring,
         case when ring_num(c.ring) < ring_num(past.ring) then 'out' else 'in' end, c.reasons
  from connectedness c join past on past.person_id = c.person_id join people p on p.id = c.person_id
  where c.ring <> 'new' and c.ring <> past.ring
  order by 5 desc, 2;
end $$;

-- Pastors only, one-line reason, expiry default 90 days. ring null clears.
create or replace function public.override_ring(p_person uuid, p_ring text, p_reason text, p_until date default current_date + 90)
returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  if coalesce(trim(p_reason), '') = '' then raise exception 'a reason is required' using errcode = 'check_violation'; end if;
  if p_ring is not null and p_ring not in ('core','connected','fringe') then raise exception 'ring must be core, connected or fringe' using errcode = 'check_violation'; end if;
  perform refresh_connectedness() where not exists (select 1 from connectedness where person_id = p_person);
  update connectedness set override_ring = p_ring, override_reason = p_reason, override_by = auth.uid(),
         override_until = case when p_ring is null then null else p_until end
  where person_id = p_person and church_id = my_church_id();
  if not found then raise exception 'no ring for that person' using errcode = 'no_data_found'; end if;
end $$;

-- This month's 10 for the signed-in pastor/staff: people they haven't rated in 90 days,
-- disagreements first, then their own assigned people, then the longest unrated.
create or replace function public.vibe_queue(p_limit int default 10)
returns table (person_id uuid, name text)
language sql volatile security definer set search_path = public as $$
  select c.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)
  from connectedness c join people p on p.id = c.person_id
  where is_pastor_or_staff() and c.church_id = my_church_id() and c.ring <> 'new'
    and not exists (select 1 from vibe_checks v where v.person_id = c.person_id and v.staff_id = auth.uid()
                      and v.checked_on > current_date - 90)
  order by (c.vibe_ring is not null and c.vibe_ring <> c.data_ring) desc,
           (select assigned_pastor from people where id = c.person_id) is not distinct from auth.uid() desc,
           (select max(checked_on) from vibe_checks v where v.person_id = c.person_id) nulls first,
           md5(c.person_id::text || current_date::text)
  limit least(greatest(p_limit, 1), 25)
$$;

revoke execute on function public.refresh_connectedness(), public.connectedness_list(text), public.ring_movement(int),
  public.override_ring(uuid, text, text, date), public.vibe_queue(int) from public, anon;
grant execute on function public.refresh_connectedness(), public.connectedness_list(text), public.ring_movement(int),
  public.override_ring(uuid, text, text, date), public.vibe_queue(int), public.ring_name(int), public.ring_num(text),
  public.ring_of_score(int) to authenticated;

-- Fix for step 16: Care Level lists only the care pool (§ in_care_pool), not every PCO record.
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
  where c.church_id = my_church_id() and in_care_pool(p)
    and (p_band is null or (case when c.override_until >= current_date then care_band(c.override_level) else c.band end) = p_band)
  order by 3 nulls last, 2;
end $$;
