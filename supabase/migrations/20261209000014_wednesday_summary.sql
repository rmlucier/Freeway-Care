-- Freeway Care · step 15: Wednesday summary (SPEC §12 "Wednesday summary", §8 learning: prayer themes by category)

create table public.weekly_summaries (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid references public.pastors(id) on delete cascade,   -- null = combined (admin)
  week_of date not null,
  body_md text not null,
  created_at timestamptz not null default now(),
  unique nulls not distinct (church_id, pastor_id, week_of)
);
alter table public.weekly_summaries enable row level security;
create policy weekly_summaries_read on public.weekly_summaries for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral() and (pastor_id = auth.uid() or pastor_id is null));
create policy weekly_summaries_write_own on public.weekly_summaries for all to authenticated
  using (church_id = public.my_church_id() and (pastor_id = auth.uid() or (pastor_id is null and public.is_admin())))
  with check (church_id = public.my_church_id() and (pastor_id = auth.uid() or (pastor_id is null and public.is_admin())));

-- Path stage changes, so the summary can say who moved (from now on).
create table public.path_stage_changes (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  from_stage text, to_stage text,
  changed_at timestamptz not null default now()
);
alter table public.path_stage_changes enable row level security;
create policy path_stage_changes_read on public.path_stage_changes for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create or replace function public.log_path_stage() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.path_stage is distinct from old.path_stage then
    insert into path_stage_changes (church_id, person_id, from_stage, to_stage) values (new.church_id, new.id, old.path_stage, new.path_stage);
  end if;
  return new;
end $$;
create trigger people_path_stage after update of path_stage on public.people
  for each row execute function public.log_path_stage();

-- Prayer themes (§8): category only, used only in aggregate.
create table public.prayer_categories (
  prayer_request_id uuid primary key references public.prayer_requests(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  category text not null check (category in ('health','work','family','finances','faith','relationships','grief','other'))
);
alter table public.prayer_categories enable row level security;
create policy prayer_categories_write on public.prayer_categories for insert to authenticated
  with check (church_id = public.my_church_id() and exists (
    select 1 from prayer_requests r where r.id = prayer_request_id and r.author_pastor = auth.uid()));
-- no select policy: read only through prayer_themes() as counts

create or replace function public.prayer_themes(p_days int default 30)
returns table (category text, requests int)
language sql stable security definer set search_path = public as $$
  select c.category, count(*)::int from prayer_categories c join prayer_requests r on r.id = c.prayer_request_id
  where c.church_id = my_church_id() and is_pastoral() and r.asked_on >= current_date - p_days
  group by 1 order by 2 desc
$$;

-- Everything the summary needs for one pastor, as JSON. Claude writes the prose.
-- Answered prayers are the caller's own (audited read). Names only for past-rhythm people.
create or replace function public.weekly_summary_data(p_pastor uuid default auth.uid())
returns jsonb
language plpgsql volatile as $$   -- volatile: the prayer read writes audit rows
declare j jsonb;
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  with mine as (
    select p.* from people p where p.assigned_pastor = p_pastor and p.status not in ('moved','left','deceased')
  ), io as (
    select m.id, concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name) as name,
      (select max(c.occurred_at) from contact_events c where c.person_id = m.id and c.direction = 'in') as last_in,
      (select max(c.occurred_at) from contact_events c where c.person_id = m.id and c.direction = 'out') as last_out
    from mine m
  ), dates as (
    select concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name) as name, 'birthday' as kind, next_occurrence(m.birthdate) as on_date
      from mine m where m.birthdate is not null and age_years(m.birthdate) >= 16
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
    'waiting_over_24h', coalesce((select jsonb_agg(jsonb_build_object('name', name, 'since', last_in) order by last_in)
        from io where last_in is not null and (last_out is null or last_in > last_out) and last_in < now() - interval '24 hours'), '[]'),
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
          'sundays_since', (select count(*) from attendance a where a.person_id = m.id and a.service_date >= m.first_visit_on),
          'in_a_group', exists (select 1 from group_members gm join groups g on g.id = gm.group_id where gm.person_id = m.id and not g.archived),
          'contacts', (select count(*) from contact_events c where c.person_id = m.id)) order by m.first_visit_on)
        from mine m where m.first_visit_on >= current_date - 42), '[]'),
    'path_changes', coalesce((select jsonb_agg(jsonb_build_object('name', concat_ws(' ', coalesce(m.nickname, m.first_name), m.last_name), 'from', c.from_stage, 'to', c.to_stage))
        from path_stage_changes c join mine m on m.id = c.person_id where c.changed_at >= now() - interval '7 days'), '[]'),
    'introductions', '[]'::jsonb,
    'prayer_themes_30_days', coalesce((select jsonb_agg(jsonb_build_object('category', category, 'requests', requests)) from prayer_themes(30)), '[]')
  ) into j;
  return j;
end $$;
grant execute on function public.weekly_summary_data(uuid), public.prayer_themes(int) to authenticated;
revoke execute on function public.weekly_summary_data(uuid), public.prayer_themes(int) from anon;
