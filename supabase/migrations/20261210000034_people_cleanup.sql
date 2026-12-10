-- Freeway Care · people clean-up (Roy, 2026-12-10): PCO holds ~10 years of names; ~120 attend.
-- Archive = out of the care pool, lists and picks; nothing deleted; PCO sync leaves it alone; reversible.
alter table public.people
  add column archived_at timestamptz,
  add column triage text check (triage in ('keep','fringe','archive')),
  add column triaged_at timestamptz,
  add column triaged_by uuid references public.pastors(id);

create or replace function public.in_care_pool(p public.people) returns boolean
language sql stable as $$
  select not p.exclude_from_care
     and p.archived_at is null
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

-- Last sign of life we can see, and why someone is probably still around (for sorting and the card).
create or replace function public.person_life_signs(p public.people)
returns table (last_seen date, score int, reasons text[])
language sql stable security definer set search_path = public as $$
  with s as (
    select
      (select max(a.service_date) from attendance a where a.person_id = p.id) as att,
      (select max(c.occurred_at)::date from contact_events c where c.person_id = p.id) as con,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind <> 'serve_team') as grp,
      exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived and g.kind = 'serve_team') as srv,
      exists (select 1 from people o where o.household_id = p.household_id and o.id <> p.id and p.household_id is not null
                and (o.care_confirmed_at is not null or o.triage = 'keep'
                     or exists (select 1 from attendance a where a.person_id = o.id and a.service_date > current_date - 365))) as fam,
      (select count(*) from people d where d.church_id = p.church_id and d.id <> p.id and d.archived_at is null
         and lower(d.first_name) = lower(p.first_name) and lower(coalesce(d.last_name,'')) = lower(coalesce(p.last_name,''))) as dups
  )
  select
    greatest(s.att, s.con, p.first_visit_on, p.care_confirmed_at::date) as last_seen,
    (case when s.grp then 3 else 0 end + case when s.srv then 3 else 0 end + case when s.fam then 2 else 0 end
     + case when s.att > current_date - 365 then 3 when s.att > current_date - 730 then 1 else 0 end
     + case when s.con > current_date - 365 then 2 else 0 end
     + case when p.status in ('regular','member','edges') then 1 else 0 end
     + case when p.first_visit_on > current_date - 365 then 2 else 0 end)::int as score,
    array_remove(array[
      case when s.grp then 'in a group' end,
      case when s.srv then 'serving' end,
      case when s.att is not null then 'last checked in ' || to_char(s.att, 'Mon YYYY') end,
      case when s.con is not null then 'last contact ' || to_char(s.con, 'Mon YYYY') end,
      case when s.fam then 'family is active' end,
      case when p.first_visit_on is not null then 'first visit ' || to_char(p.first_visit_on, 'Mon YYYY') end,
      case when s.dups > 0 then 'possible duplicate (same name)' end,
      case when not (s.grp or s.srv or s.fam) and s.att is null and s.con is null then 'no activity on record' end
    ], null)
  from s
$$;
revoke execute on function public.person_life_signs(public.people) from public, anon;
grant execute on function public.person_life_signs(public.people) to authenticated;

-- Untriaged, not archived, adults and kids alike; most likely regulars first so "Keep" goes fast.
create or replace function public.triage_queue(p_limit int default 25)
returns table (id uuid, name text, photo_url text, household text, last_seen date, score int, reasons text[], remaining int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
  with q as (
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) as name, p.photo_url,
           (select string_agg(coalesce(o.nickname, o.first_name), ', ') from people o where o.household_id = p.household_id and o.id <> p.id and p.household_id is not null) as household,
           l.last_seen, l.score, l.reasons
    from people p, lateral person_life_signs(p) l
    where p.church_id = my_church_id() and p.archived_at is null and p.triage is null
      and p.status not in ('moved','left','deceased')
  )
  select q.id, q.name, q.photo_url, q.household, q.last_seen, q.score, q.reasons, (count(*) over ())::int
  from q order by q.score desc, q.last_seen desc nulls last, q.name limit least(greatest(p_limit, 1), 100);
end $$;

-- Keep = in the care pool. Fringe = in the pool, comes rarely. Archive = out of everything, reversible.
create or replace function public.triage_person(p_person uuid, p_choice text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_choice not in ('keep','fringe','archive','undo') then raise exception 'keep, fringe, archive or undo' using errcode = 'check_violation'; end if;
  update people set
    triage = nullif(p_choice, 'undo'), triaged_at = now(), triaged_by = auth.uid(),
    archived_at = case when p_choice = 'archive' then now() else null end,
    care_confirmed_at = case when p_choice in ('keep','fringe') then coalesce(care_confirmed_at, now())
                             when p_choice = 'archive' then null else care_confirmed_at end,
    attend_pattern = case when p_choice = 'fringe' and attend_pattern is null then 'few_months' else attend_pattern end
  where id = p_person and church_id = my_church_id();
  if not found then raise exception 'no such person' using errcode = 'no_data_found'; end if;
end $$;

-- Bulk: archive untriaged people with no sign of life for p_years (no check-in, contact, group, serving,
-- recent first visit, active family). p_commit=false only counts and shows a sample.
create or replace function public.archive_inactive(p_years int default 3, p_commit bool default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ids uuid[]; sample text[];
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_years < 1 or p_years > 20 then raise exception 'years: 1 to 20' using errcode = 'check_violation'; end if;
  select array_agg(p.id order by p.last_name, p.first_name),
         (array_agg(concat_ws(' ', p.first_name, p.last_name) order by random()))[1:12]
    into ids, sample
  from people p, lateral person_life_signs(p) l
  where p.church_id = my_church_id() and p.archived_at is null and p.triage is null and p.pco_id is not null
    and not p.needs_care and p.care_confirmed_at is null and p.attend_pattern is null
    and p.status not in ('regular','edges')
    and (l.last_seen is null or l.last_seen < current_date - make_interval(years => p_years))
    and not exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = p.id and not g.archived)
    and not ('family is active' = any(l.reasons));
  if p_commit and ids is not null then
    update people set archived_at = now(), triage = 'archive', triaged_at = now(), triaged_by = auth.uid()
    where id = any(ids);
  end if;
  return jsonb_build_object('count', coalesce(array_length(ids, 1), 0), 'sample', coalesce(to_jsonb(sample), '[]'::jsonb), 'archived', p_commit);
end $$;

create or replace function public.cleanup_progress() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'total', count(*), 'archived', count(*) filter (where archived_at is not null),
    'kept', count(*) filter (where triage = 'keep'), 'fringe', count(*) filter (where triage = 'fringe'),
    'left_to_sort', count(*) filter (where archived_at is null and triage is null))
  from people where church_id = my_church_id() and status not in ('moved','left','deceased') and is_admin()
$$;
revoke execute on function public.triage_queue(int), public.triage_person(uuid, text), public.archive_inactive(int, bool), public.cleanup_progress() from public, anon;
grant execute on function public.triage_queue(int), public.triage_person(uuid, text), public.archive_inactive(int, bool), public.cleanup_progress() to authenticated;
