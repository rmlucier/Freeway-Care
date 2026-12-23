-- Freeway Care · "Under 16", no age needed (Roy, 2026-12-23: "I have no idea his age").
-- Stored like a rough age, so every age rule applies, but the number is a placeholder and is never shown.
-- Holds only while birthdate = estimated_birthdate: a real birthday from PCO or the profile takes over.
alter table public.people add column kid_age_unknown bool not null default false;

create or replace function public.set_under_16(p_person uuid) returns void
language plpgsql volatile set search_path = public as $$
declare est date := (church_today() - interval '8 years 6 months')::date;   -- placeholder: years from 16 either way
begin
  update people set birthdate = est, estimated_birthdate = est, kid_age_unknown = true
   where id = p_person and (birthdate is null or birthdate = estimated_birthdate);
  if not found then
    raise exception 'has a real birthday on file, or you can''t change this person' using errcode = 'check_violation';
  end if;
end $$;
revoke execute on function public.set_under_16(uuid) from public, anon;
grant execute on function public.set_under_16(uuid) to authenticated;

-- set_rough_age: a guessed number (or clearing it) replaces "age unknown".
create or replace function public.set_rough_age(p_person uuid, p_age int) returns void
language plpgsql volatile set search_path = public as $$
declare est date;
begin
  if p_age is not null and p_age not between 0 and 17 then
    raise exception 'rough age is 0 to 17' using errcode = 'check_violation';
  end if;
  -- Middle of the possible range: turns p_age + 1 in about six months.
  est := (church_today() - make_interval(years => p_age, months => 6))::date;
  update people set birthdate = est, estimated_birthdate = est, kid_age_unknown = false
   where id = p_person and (birthdate is null or birthdate = estimated_birthdate);
  if not found then
    raise exception 'has a real birthday on file, or you can''t change this person' using errcode = 'check_violation';
  end if;
end $$;

-- my_families: unchanged except that a placeholder age isn't shown.
CREATE OR REPLACE FUNCTION public.my_families()
 RETURNS TABLE(household_id uuid, family text, parents jsonb, kids jsonb, band text, band_label text, aware_pastor text, last_contact timestamp with time zone, rhythm_days integer, days_since integer, due boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with s as (select * from fam_settings()),
  hh as (select distinct household_id from fam_kids()),
  par as (
    select x.household_id, p.id, p.first_name, p.last_name, p.nickname, p.phone_e164, p.do_not_text,
           fam_parent_band(p.id) as band, ap.name as assigned
    from fam_parents() x join people p on p.id = x.person_id left join pastors ap on ap.id = p.assigned_pastor
  ),
  worst as (
    select distinct on (household_id) household_id, band, assigned from par
    where band in ('care_now','outreach')
    order by household_id, case band when 'care_now' then 0 else 1 end
  ),
  last as (
    select pr.household_id, max(ce.occurred_at) as at from par pr
    join contact_events ce on ce.person_id = pr.id and ce.pastor_id = auth.uid()
    group by pr.household_id
  )
  select h.id, h.name,
    coalesce((select jsonb_agg(jsonb_build_object('id', pr.id, 'name', concat_ws(' ', coalesce(pr.nickname, pr.first_name), pr.last_name),
              'phone', pr.phone_e164, 'do_not_text', pr.do_not_text, 'band', pr.band, 'band_label', fam_band_label(pr.band)) order by pr.first_name)
              from par pr where pr.household_id = h.id), '[]'),
    (select jsonb_agg(jsonb_build_object('id', k.id, 'name', coalesce(k.nickname, k.first_name), 'age', case when k.kid_age_unknown and k.birthdate = k.estimated_birthdate then null else age_years(k.birthdate) end,
              'grade', k.grade, 'birthdate', nullif(k.birthdate, k.estimated_birthdate)) order by k.birthdate)
       from fam_kids() fk join people k on k.id = fk.person_id where fk.household_id = h.id),
    w.band, fam_band_label(w.band), w.assigned,
    l.at, coalesce(fr.rhythm_days, s.rhythm_days),
    (current_date - l.at::date),
    l.at is null or l.at < now() - make_interval(days => coalesce(fr.rhythm_days, s.rhythm_days))
  from hh join households h on h.id = hh.household_id
  cross join s
  left join worst w on w.household_id = h.id
  left join last l on l.household_id = h.id
  left join family_rhythms fr on fr.pastor_id = auth.uid() and fr.household_id = h.id
  where exists (select 1 from par pr where pr.household_id = h.id)
$function$;
