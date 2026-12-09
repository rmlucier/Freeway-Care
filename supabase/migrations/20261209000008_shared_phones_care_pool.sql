-- 1) Families share phone numbers. Drop the one-phone-per-person rule; inbound texts from a
--    shared number match the household, not one person.
alter table public.people drop constraint if exists people_church_id_phone_e164_key;
create index if not exists people_church_phone on public.people (church_id, phone_e164);

-- Settle the "another person already has this phone" conflicts the old rule created:
-- give each person the PCO number they were missing, mark the conflict resolved.
update public.people p set phone_e164 = c.pco_value
  from public.pco_conflicts c
 where c.person_id = p.id and c.field = 'phone_e164' and c.resolved_at is null
   and c.note like 'Another person already has this phone number%' and p.phone_e164 is null;
update public.pco_conflicts set resolved_at = now(), resolution = 'take_pco'
 where field = 'phone_e164' and resolved_at is null and note like 'Another person already has this phone number%';

-- 2) The care pool. PCO holds everyone who ever filled out a card (~690); about 120 actually come.
--    Daily picks, candidates, rhythm and rings work only from people with a real recent signal.
--    Runs as the caller, so RLS still applies.
create or replace function public.in_care_pool(p public.people) returns boolean
language sql stable as $$
  select not p.exclude_from_care
     and p.status not in ('moved','left','deceased')
     and (p.needs_care
          or p.status in ('regular','edges')                     -- a pastor put them there
          or p.pco_id is null                                    -- entered by hand in the app
          or p.first_visit_on >= current_date - 60               -- new guest
          or exists (select 1 from public.attendance a
                      where a.person_id = p.id and a.service_date >= current_date - 56)
          or exists (select 1 from public.contact_events c
                      where c.person_id = p.id and c.occurred_at >= now() - interval '90 days'))
$$;
grant execute on function public.in_care_pool(public.people) to authenticated;
