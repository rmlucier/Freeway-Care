-- Freeway Care · step 16 (rest): Network view, out of reach, introductions (§8b Network view).
-- Pastors/staff only. Care pool only. Plain words, no scores.

-- Edges between people in the care pool: mentoring, connections, and shared groups/teams.
create or replace function public.network_edges()
returns table (from_person uuid, to_person uuid, kind text, status text)
language sql stable security definer set search_path = public as $$
  with pool as (
    select p.id from people p
    where is_pastor_or_staff() and p.church_id = my_church_id() and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 16)
  )
  select m.mentor_id, m.mentee_id, m.kind,
         case when m.status = 'active' and coalesce(m.last_met_on, m.started_on) < current_date - 2 * m.rhythm_days then 'stalled' else m.status end
  from mentorships m
  where m.status in ('proposed','active','paused') and m.mentor_id in (select id from pool) and m.mentee_id in (select id from pool)
  union all
  select c.person_a, c.person_b, c.kind, 'active' from connections c
  where c.person_a in (select id from pool) and c.person_b in (select id from pool)
  union all
  select distinct a.person_id, b.person_id, case when g.kind = 'serve_team' then 'serves_with' else 'same_group' end, 'active'
  from group_members a join group_members b on b.group_id = a.group_id and a.person_id < b.person_id
  join groups g on g.id = a.group_id
  where not g.archived and a.person_id in (select id from pool) and b.person_id in (select id from pool)
    and (select count(*) from group_members x where x.group_id = g.id) <= 40   -- a 200-person team isn't a friendship
$$;

-- Out of reach (§8b): no Paul, no group or team, and ≤1 connection; or only tied to others out of reach;
-- or no real conversation in 2× rhythm. Lowest Care Level first.
create or replace function public.out_of_reach()
returns table (person_id uuid, name text, gender text, reasons text[], care_level int, care_band text)
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then return; end if;
  perform 1 from care_level_list() limit 1;   -- refresh if stale
  return query
  with e as (select * from network_edges()),
  ties as (
    select x.id, count(distinct x.other) filter (where x.kind not in ('same_group','serves_with','paul_timothy','barnabas')) as conns,
           bool_or(x.kind in ('same_group','serves_with')) as grouped,
           bool_or(x.kind = 'paul_timothy' and x.is_mentee) as has_paul,
           array_agg(distinct x.other) as others
    from (select from_person as id, to_person as other, kind, false as is_mentee from e
          union all select to_person, from_person, kind, true from e) x
    group by x.id
  ),
  base as (
    select l.person_id, l.name, p.gender, l.level, l.band,
           coalesce(t.conns, 0) as conns, coalesce(t.grouped, false) as grouped, coalesce(t.has_paul, false) as has_paul,
           coalesce(t.others, '{}') as others,
           exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = l.person_id and not g.archived) as in_any_group,
           coalesce(p.rhythm_days, 14) as rhythm,
           (select max(c.occurred_at)::date from contact_events c where c.person_id = l.person_id
              and (c.direction = 'in' or c.channel in ('call','in_person','video'))) as last_real
    from care_level_list() l join people p on p.id = l.person_id left join ties t on t.id = l.person_id
  ),
  lone as (
    select b.*, (not b.has_paul and not b.in_any_group and b.conns <= 1) as alone from base b
  )
  select l.person_id, l.name, l.gender,
    array_remove(array[
      case when l.alone then 'no Paul, no group or team, ' || case when l.conns = 0 then 'no connections' else 'one connection' end end,
      case when not l.alone and l.others <> '{}' and l.others <@ (select coalesce(array_agg(z.person_id), '{}') from lone z where z.alone)
           then 'only tied to others who are out of reach' end,
      case when l.last_real is null then 'no real conversation yet'
           when l.last_real < current_date - 2 * l.rhythm then 'no real conversation in ' || ((current_date - l.last_real) / 7) || ' weeks' end
    ], null),
    l.level, l.band
  from lone l
  where l.band <> 'new' and (
        l.alone
     or (l.others <> '{}' and l.others <@ (select coalesce(array_agg(z.person_id), '{}') from lone z where z.alone))
     or l.last_real is null or l.last_real < current_date - 2 * l.rhythm)
  order by l.level nulls last, l.name;
end $$;

-- Generations of Paul → Timothy chains, available Pauls, out-of-reach summary.
create or replace function public.network_overview()
returns jsonb
language plpgsql volatile security definer set search_path = public as $$
declare r jsonb;
begin
  if not is_pastor_or_staff() then return null; end if;
  with recursive m as (
    select mentor_id, mentee_id from mentorships
    where church_id = my_church_id() and kind = 'paul_timothy' and status in ('active','completed')
  ), chain as (
    select m.mentor_id as root, array[m.mentor_id, m.mentee_id] as path from m
    where not exists (select 1 from m m2 where m2.mentee_id = m.mentor_id)
    union all
    select c.root, c.path || m.mentee_id from chain c join m on m.mentor_id = c.path[array_length(c.path, 1)]
    where not m.mentee_id = any(c.path) and array_length(c.path, 1) < 12
  ), longest as (
    select distinct on (root) root, path from chain order by root, array_length(path, 1) desc
  ), oor as (select * from out_of_reach())
  select jsonb_build_object(
    'generations', coalesce((select jsonb_agg(jsonb_build_object('depth', array_length(path, 1),
        'chain', (select string_agg(concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), ' → ' order by o)
                  from unnest(path) with ordinality u(id, o) join people p on p.id = u.id))
        order by array_length(path, 1) desc) from longest), '[]'),
    'available_pauls', coalesce((select jsonb_agg(l.name order by l.name) from care_level_list() l
        where l.level >= 9 and (select count(*) from mentorships x where x.mentor_id = l.person_id and x.status = 'active' and x.kind = 'paul_timothy') < 2), '[]'),
    'mentorships', (select jsonb_build_object(
        'active', count(*) filter (where status = 'active'),
        'proposed', count(*) filter (where status = 'proposed'),
        'stalled', count(*) filter (where status = 'active' and coalesce(last_met_on, started_on) < current_date - 2 * rhythm_days),
        'new_last_7_days', count(*) filter (where created_at > now() - interval '7 days'))
      from mentorships where church_id = my_church_id()),
    'out_of_reach', jsonb_build_object(
        'count', (select count(*) from oor),
        'men', (select count(*) from oor where gender = 'm'),
        'women', (select count(*) from oor where gender = 'f'),
        'first_three', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'why', reasons)) from (select * from oor limit 3) t), '[]'))
  ) into r;
  return r;
end $$;

-- Introductions (§8b): someone who needs connection + a well-woven person they'd likely click with.
-- Same gender, life stage within ~12 years, not already connected. Pastor decides and makes the intro.
create or replace function public.suggest_introductions(p_person uuid default null, p_limit int default 3)
returns table (person_id uuid, person text, introduce_to uuid, introduce_name text, reasons text[])
language plpgsql volatile security definer set search_path = public as $$
begin
  if not is_pastor_or_staff() then return; end if;
  return query
  with lv as (select * from care_level_list()),
  rg as (select * from connectedness_list()),
  need as (
    select l.person_id, l.name, p.gender, p.birthdate, p.path_stage
    from lv l join people p on p.id = l.person_id
    where (p_person is null and l.band in ('connection','outreach','new')) or l.person_id = p_person
  ),
  hosts as (
    select r.person_id, r.name, p.gender, p.birthdate,
           (select string_agg(g.name, ', ') from group_members gm join groups g on g.id = gm.group_id
              where gm.person_id = r.person_id and not g.archived) as groups
    from rg r join people p on p.id = r.person_id
    where r.ring = 'core' and coalesce((select l.band from lv l where l.person_id = r.person_id), 'thriving') in ('next_step','thriving')
  ),
  pairs as (
    select n.person_id, n.name as person, h.person_id as introduce_to, h.name as introduce_name,
      array_remove(array[
        case when h.groups is not null then 'in ' || h.groups end,
        case when n.birthdate is not null and h.birthdate is not null
             and abs(extract(year from age(n.birthdate)) - extract(year from age(h.birthdate))) <= 12 then 'similar season of life' end,
        case when exists (select 1 from people a join people b on b.id = h.person_id where a.id = n.person_id
                            and a.household_id is not null and exists (select 1 from people k where k.household_id = a.household_id and k.birthdate > current_date - interval '18 years')
                            and b.household_id is not null and exists (select 1 from people k where k.household_id = b.household_id and k.birthdate > current_date - interval '18 years'))
             then 'both have kids at home' end
      ], null) as reasons,
      row_number() over (partition by n.person_id order by
        (n.birthdate is not null and h.birthdate is not null and abs(extract(year from age(n.birthdate)) - extract(year from age(h.birthdate))) <= 12) desc,
        md5(n.person_id::text || h.person_id::text || date_trunc('week', current_date)::text)) as rn
    from need n join hosts h on h.person_id <> n.person_id and h.gender is not distinct from n.gender
    where not exists (select 1 from connections c where (c.person_a = n.person_id and c.person_b = h.person_id)
                                                     or (c.person_b = n.person_id and c.person_a = h.person_id))
      and not exists (select 1 from group_members a join group_members b on b.group_id = a.group_id
                      where a.person_id = n.person_id and b.person_id = h.person_id)
  )
  select pairs.person_id, pairs.person, pairs.introduce_to, pairs.introduce_name, pairs.reasons
  from pairs where rn = 1
  order by md5(pairs.person_id::text || date_trunc('week', current_date)::text)
  limit least(greatest(p_limit, 1), 20);
end $$;

revoke execute on function public.network_edges(), public.out_of_reach(), public.network_overview(),
  public.suggest_introductions(uuid, int) from public, anon;
grant execute on function public.network_edges(), public.out_of_reach(), public.network_overview(),
  public.suggest_introductions(uuid, int) to authenticated;
