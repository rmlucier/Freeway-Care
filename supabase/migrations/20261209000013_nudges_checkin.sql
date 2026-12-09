-- Freeway Care · step 13: notifications (few, on purpose), rest days, Sunday check-in (SPEC §9, §13a)

-- What the phone may nudge about right now. Empty on rest days.
--   waiting: replied 20h+ ago (within the last week) and still waiting on me
--   promise: my promise due today
create or replace function public.my_nudges()
returns table (kind text, person_id uuid, name text, ref_id uuid, since timestamptz)
language sql stable as $$
  with me as (select auth.uid() as id)
  select 'waiting', p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), null::uuid, x.last_in
  from people p cross join me
  cross join lateral (
    select (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'in') as last_in,
           (select max(c.occurred_at) from contact_events c where c.person_id = p.id and c.direction = 'out') as last_out) x
  where p.assigned_pastor = me.id and not pastor_resting(me.id)
    and x.last_in is not null and (x.last_out is null or x.last_in > x.last_out)
    and x.last_in < now() - interval '20 hours' and x.last_in > now() - interval '7 days'
    and not exists (select 1 from snoozes s where s.person_id = p.id and s.pastor_id = me.id and s.until >= current_date)
  union all
  select 'promise', p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), pr.id, pr.created_at
  from promises pr join people p on p.id = pr.person_id cross join me
  where pr.author_pastor = me.id and pr.status = 'open' and pr.due_on = current_date and not pastor_resting(me.id)
$$;

-- Sunday check-in (§13a.1): who was here today (any attendance source), else everyone assigned to me.
-- Adults and 16+ only. talked = I already logged an in-person contact today.
create or replace function public.sunday_checkin_list(p_day date default current_date)
returns table (person_id uuid, name text, mine bool, talked bool, from_checkins bool)
language plpgsql stable as $$
declare any_here bool;
begin
  select exists (select 1 from attendance a where a.service_date = p_day and a.church_id = my_church_id()) into any_here;
  return query
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
         p.assigned_pastor = auth.uid(),
         exists (select 1 from contact_events c where c.person_id = p.id and c.pastor_id = auth.uid()
                   and c.channel = 'in_person' and c.occurred_at::date = p_day),
         any_here
  from people p
  where p.church_id = my_church_id() and p.status not in ('moved','left','deceased')
    and (p.birthdate is null or age_years(p.birthdate) >= 16)
    and case when any_here then exists (select 1 from attendance a where a.person_id = p.id and a.service_date = p_day)
             else p.assigned_pastor = auth.uid() and in_care_pool(p) end
  order by 3 desc, 2;
end $$;

grant execute on function public.my_nudges(), public.sunday_checkin_list(date) to authenticated;
revoke execute on function public.my_nudges(), public.sunday_checkin_list(date) from anon;
