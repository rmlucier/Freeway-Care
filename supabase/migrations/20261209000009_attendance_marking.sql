-- Attendance: only kids check in through PCO. Staff mark adults.
--  * A checked-in kid counts as attendance for the kid AND the adults in their household (source 'kid_checkin').
--  * Staff can mark who was here (insert + read attendance). They can't edit or delete it.
alter table public.churches
  add column timezone text not null default 'America/Detroit',
  add column pco_checkins_synced_to timestamptz;

alter table public.attendance
  add column marked_by uuid references public.pastors(id),
  add column created_at timestamptz not null default now();
alter table public.attendance
  add constraint attendance_source_ok check (source in ('pco','pco_checkin','kid_checkin','staff','pastor'));

create policy attendance_staff_read on public.attendance for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy attendance_staff_mark on public.attendance for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastor_or_staff()
              and source in ('staff','pastor') and marked_by = auth.uid());

-- A pastor can put someone in the care pool directly (e.g. a member who comes but has no recorded
-- attendance yet). Status is left alone: a member stays a member.
alter table public.people add column care_confirmed_at timestamptz;

create or replace function public.in_care_pool(p public.people) returns boolean
language sql stable as $$
  select not p.exclude_from_care
     and p.status not in ('moved','left','deceased')
     and (p.needs_care
          or p.care_confirmed_at is not null                     -- a pastor confirmed they belong here
          or p.status in ('regular','edges')
          or p.pco_id is null
          or p.first_visit_on >= current_date - 60
          or exists (select 1 from public.attendance a
                      where a.person_id = p.id and a.service_date >= current_date - 56)
          or exists (select 1 from public.contact_events c
                      where c.person_id = p.id and c.occurred_at >= now() - interval '90 days'))
$$;
