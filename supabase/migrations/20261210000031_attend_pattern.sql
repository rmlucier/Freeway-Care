-- Freeway Care · attendance pattern (Roy, 2026-12-10). No more marking who was here each Sunday.
-- Staff set how often someone comes, from what they already know, on the person's profile.
-- It feeds the ring and the care pool. PCO kid check-ins still count when no pattern is set.

alter table public.people
  add column attend_pattern text check (attend_pattern in ('weekly','often','monthly','few_months','holidays','rarely')),
  add column attend_set_at timestamptz,
  add column attend_set_by uuid references public.pastors(id);

create or replace function public.attend_pattern_label(p text) returns text language sql immutable as $$
  select case p when 'weekly' then 'weekly' when 'often' then '2–3× a month' when 'monthly' then 'monthly'
    when 'few_months' then 'every few months' when 'holidays' then 'holidays only' when 'rarely' then 'not in a year+' end
$$;

-- Pastors and staff set it (null clears). Refreshes the ring right away.
create or replace function public.set_attend_pattern(p_person uuid, p_pattern text) returns text
language plpgsql security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then raise exception 'pastors and staff only' using errcode = 'insufficient_privilege'; end if;
  if p_pattern is not null and p_pattern not in ('weekly','often','monthly','few_months','holidays','rarely') then
    raise exception 'pattern must be weekly, often, monthly, few_months, holidays or rarely' using errcode = 'check_violation';
  end if;
  update people set attend_pattern = p_pattern, attend_set_at = now(), attend_set_by = auth.uid()
  where id = p_person and church_id = my_church_id();
  if not found then raise exception 'no such person' using errcode = 'no_data_found'; end if;
  perform refresh_connectedness();
  return attend_pattern_label(p_pattern);
end $$;
revoke execute on function public.set_attend_pattern(uuid, text) from public, anon;
grant execute on function public.set_attend_pattern(uuid, text) to authenticated;

-- Care pool: anyone staff say comes at all (not "not in a year+") is in it.
create or replace function public.in_care_pool(p public.people) returns boolean
language sql stable as $$
  select not p.exclude_from_care
     and p.status not in ('moved','left','deceased')
     and (p.needs_care
          or p.care_confirmed_at is not null
          or p.status in ('regular','edges')
          or p.pco_id is null
          or p.first_visit_on >= current_date - 60
          or coalesce(p.attend_pattern in ('weekly','often','monthly','few_months','holidays'), false)
          or exists (select 1 from public.attendance a
                      where a.person_id = p.id and a.service_date >= current_date - 56)
          or exists (select 1 from public.contact_events c
                      where c.person_id = p.id and c.occurred_at >= now() - interval '90 days')
          or exists (select 1 from public.group_members gm join public.groups g on g.id = gm.group_id
                      where gm.person_id = p.id and not g.archived))
$$;

-- Ring: a set pattern replaces the Sundays count (weekly/2–3× = strong, monthly = some, less = none).
create or replace function public.refresh_connectedness()
returns int
language plpgsql security definer set search_path = public as $$
declare ch uuid := my_church_id(); n int; has_events bool;
begin
  if ch is null or not is_pastor_or_staff() then return 0; end if;
  has_events := exists (select 1 from attendance where church_id = ch and extract(dow from service_date) <> 0
                          and service_date > current_date - 90);
  with base as (
    select p.id, p.first_visit_on, p.attend_pattern,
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
      case when b.attend_pattern is not null then case b.attend_pattern when 'weekly' then 2 when 'often' then 2 when 'monthly' then 1 else 0 end
           when b.tracked then case when b.sundays >= 8 then 2 when b.sundays >= 4 then 1 else 0 end end as i_att,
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
        case when fin.attend_pattern is not null then 'comes ' || attend_pattern_label(fin.attend_pattern) || ' (staff know)'
             when fin.i_att is null then 'how often they come: not set'
             else 'checked in ' || fin.sundays || ' of the last 12 Sundays' end,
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

