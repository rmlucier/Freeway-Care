-- Groups (PCO Groups) and serve teams (PCO Services) come from PCO. Being in an active group or on a
-- serve team is a care-pool signal: it catches the regular adults who have no kids checking in.
alter table public.groups add column archived bool not null default false;
alter table public.group_members
  add column source text not null default 'app' check (source in ('app','pco')),
  add column pco_seen_at timestamptz;

create or replace function public.in_care_pool(p public.people) returns boolean
language sql stable as $$
  select not p.exclude_from_care
     and p.status not in ('moved','left','deceased')
     and (p.needs_care
          or p.care_confirmed_at is not null
          or p.status in ('regular','edges')
          or p.pco_id is null
          or p.first_visit_on >= current_date - 60
          or exists (select 1 from public.attendance a
                      where a.person_id = p.id and a.service_date >= current_date - 56)
          or exists (select 1 from public.contact_events c
                      where c.person_id = p.id and c.occurred_at >= now() - interval '90 days')
          or exists (select 1 from public.group_members gm join public.groups g on g.id = gm.group_id
                      where gm.person_id = p.id and not g.archived))   -- in a group or on a serve team
$$;
