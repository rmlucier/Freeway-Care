-- Freeway Care · step 18c: family ministry mode (SPEC §10d.6)
-- Kids/youth pastors disciple children by helping parents lead them. They never get people/RLS access to
-- the church: everything goes through family-scoped security definer functions that check role + age range.
-- Kids never get a Care Level. Parents' Care Level shows as color + label only, never reasons.

alter table public.people add column if not exists grade int check (grade between -1 and 12);  -- -1 = pre-K, 0 = K

create or replace function public.is_family_pastor() returns bool
language sql stable security definer set search_path = public as $$
  select coalesce(public.my_role() in ('children_pastor','youth_pastor'), false)
$$;
grant execute on function public.is_family_pastor() to authenticated;

-- ── Settings, chosen at setup (orientation): rhythm and age range ──────────────
create table public.family_ministry (
  pastor_id uuid primary key references public.pastors(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  age_min int not null check (age_min between 0 and 17),
  age_max int not null check (age_max between 0 and 18),
  rhythm_days int not null default 14 check (rhythm_days in (7, 14, 30)),
  youth_age int not null default 12 check (youth_age between 10 and 14),     -- children → youth handoff age
  updated_at timestamptz not null default now(),
  check (age_min <= age_max)
);
alter table public.family_ministry enable row level security;
create policy fm_own on public.family_ministry for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());
create policy fm_pastoral_read on public.family_ministry for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());

-- My settings, with role defaults until set: children 0–11, youth youth_age–18.
create or replace function public.fam_settings()
returns table (age_min int, age_max int, rhythm_days int, youth_age int, chosen bool)
language sql stable security definer set search_path = public as $$
  select coalesce(f.age_min, case when my_role() = 'youth_pastor' then 12 else 0 end),
         coalesce(f.age_max, case when my_role() = 'youth_pastor' then 18 else 11 end),
         coalesce(f.rhythm_days, 14), coalesce(f.youth_age, 12), f.pastor_id is not null
  from (select 1) x left join family_ministry f on f.pastor_id = auth.uid()
  where is_family_pastor()
$$;

create or replace function public.set_family_settings(p_rhythm_days int, p_age_min int default null,
                                                     p_age_max int default null, p_youth_age int default null)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  if not is_family_pastor() then raise exception 'for kids and youth pastors' using errcode = 'insufficient_privilege'; end if;
  select * into s from fam_settings();
  insert into family_ministry (pastor_id, church_id, age_min, age_max, rhythm_days, youth_age)
  values (auth.uid(), my_church_id(), coalesce(p_age_min, s.age_min), coalesce(p_age_max, s.age_max),
          p_rhythm_days, coalesce(p_youth_age, s.youth_age))
  on conflict (pastor_id) do update set age_min = excluded.age_min, age_max = excluded.age_max,
    rhythm_days = excluded.rhythm_days, youth_age = excluded.youth_age, updated_at = now();
end $$;

-- ── Scope: which kids, households and parents this pastor can see ─────────────
create or replace function public.fam_kids()
returns table (person_id uuid, household_id uuid, age int)
language sql stable security definer set search_path = public as $$
  select p.id, p.household_id, age_years(p.birthdate)
  from people p, fam_settings() s
  where p.church_id = my_church_id() and p.household_id is not null and p.birthdate is not null
    and p.status not in ('moved','left','deceased')
    and age_years(p.birthdate) between s.age_min and s.age_max
$$;

-- Parents = the other members of a family household who are adults (or have no birthdate).
create or replace function public.fam_parents()
returns table (person_id uuid, household_id uuid)
language sql stable security definer set search_path = public as $$
  select p.id, p.household_id from people p
  where p.household_id in (select household_id from fam_kids())
    and p.status not in ('moved','left','deceased')
    and (p.birthdate is null or age_years(p.birthdate) >= 18)
$$;

create or replace function public.fam_can_see_child(p uuid) returns bool
language sql stable security definer set search_path = public as $$
  select exists (select 1 from fam_kids() k where k.person_id = p)
$$;
create or replace function public.fam_is_my_parent(p uuid) returns bool
language sql stable security definer set search_path = public as $$
  select exists (select 1 from fam_parents() x where x.person_id = p)
$$;

-- Parent's effective band, color/label only. Kids are never rated, so only adults are looked up.
create or replace function public.fam_parent_band(p uuid) returns text
language sql stable security definer set search_path = public as $$
  select case when c.override_until >= current_date then care_band(c.override_level) else c.band end
  from care_levels c join people x on x.id = c.person_id
  where c.person_id = p and (x.birthdate is null or age_years(x.birthdate) >= 18)
$$;

create or replace function public.fam_band_label(b text) returns text language sql immutable as $$
  select case b when 'care_now' then 'Needs care now' when 'outreach' then 'Needs outreach'
    when 'connection' then 'Needs connection' when 'next_step' then 'Needs a next step'
    when 'thriving' then 'Thriving' when 'new' then 'New, first 6 weeks' end
$$;

-- ── Per-family rhythm, contacts, notes, milestones, handoffs, flags, cues ─────
create table public.family_rhythms (
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  household_id uuid not null references public.households(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  rhythm_days int not null check (rhythm_days between 3 and 90),
  primary key (pastor_id, household_id)
);
alter table public.family_rhythms enable row level security;
create policy fr_own on public.family_rhythms for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());

-- Private to the kids/youth pastor; shareable with Roy/Elissa through shared_with. Audited reads only.
create table public.child_notes (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid not null references public.pastors(id) on delete cascade,
  kind text not null default 'note' check (kind in ('note','working_on')),
  body text not null check (length(body) between 1 and 2000),
  shared_with uuid[] not null default '{}',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on public.child_notes (person_id);
create trigger child_notes_church before insert or update of person_id on public.child_notes
  for each row execute function public.set_church_from_person();
create trigger child_notes_author before insert or update on public.child_notes
  for each row execute function public.set_author();
create trigger child_notes_audit after insert or update or delete on public.child_notes
  for each row execute function public.audit_row();
create trigger child_notes_touch before update on public.child_notes for each row execute function public.touch_updated_at();
alter table public.child_notes enable row level security;
alter table public.child_notes force row level security;
create policy child_notes_read on public.child_notes for select to authenticated
  using (church_id = public.my_church_id() and public.can_read_sensitive(author_pastor, shared_with));
create policy child_notes_insert on public.child_notes for insert to authenticated
  with check (church_id = public.my_church_id() and author_pastor = auth.uid() and public.fam_can_see_child(person_id));
create policy child_notes_update on public.child_notes for update to authenticated
  using (church_id = public.my_church_id() and author_pastor = auth.uid()) with check (author_pastor = auth.uid());
create policy child_notes_delete on public.child_notes for delete to authenticated
  using (church_id = public.my_church_id() and author_pastor = auth.uid());
revoke select on public.child_notes from authenticated, anon;
grant select (id, church_id, person_id, author_pastor, shared_with, created_at, updated_at) on public.child_notes to authenticated;

create or replace function public.read_child_notes(p_person uuid default null)
returns setof public.child_notes
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return; end if;
  return query
  with rows as (
    select r.* from child_notes r
    where r.church_id = my_church_id() and can_read_sensitive(r.author_pastor, r.shared_with)
      and (p_person is null or r.person_id = p_person)
  ), logged as (
    insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
    select church_id, auth.uid(), current_via(), 'read', 'child_notes', id, person_id from rows
  )
  select * from rows order by created_at desc;
end $$;

create table public.child_milestones (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  kind text not null check (kind in ('first_visit','salvation','baptism','first_serve','moved_up','to_youth','other')),
  on_date date not null default current_date,
  note text check (length(note) <= 300),
  added_by uuid not null default auth.uid() references public.pastors(id),
  created_at timestamptz not null default now()
);
create index on public.child_milestones (person_id);
create trigger child_milestones_church before insert on public.child_milestones
  for each row execute function public.set_church_from_person();
alter table public.child_milestones enable row level security;
create policy cm_read on public.child_milestones for select to authenticated
  using (church_id = public.my_church_id() and (public.is_pastoral() or public.fam_can_see_child(person_id)));
create policy cm_insert on public.child_milestones for insert to authenticated
  with check (church_id = public.my_church_id() and added_by = auth.uid()
              and (public.is_pastoral() or public.fam_can_see_child(person_id)));
create policy cm_delete on public.child_milestones for delete to authenticated
  using (church_id = public.my_church_id() and added_by = auth.uid());

-- Salvation / baptism / first serve also fill the person's date (spiritual milestones, §10d.5) if empty.
create or replace function public.child_milestone_dates() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update people set
    salvation_on    = case when new.kind = 'salvation'   then coalesce(salvation_on, new.on_date) else salvation_on end,
    baptized_on     = case when new.kind = 'baptism'     then coalesce(baptized_on, new.on_date) else baptized_on end,
    first_served_on = case when new.kind = 'first_serve' then coalesce(first_served_on, new.on_date) else first_served_on end,
    first_visit_on  = case when new.kind = 'first_visit' then coalesce(first_visit_on, new.on_date) else first_visit_on end
  where id = new.person_id and new.kind in ('salvation','baptism','first_serve','first_visit');
  return new;
end $$;
create trigger child_milestones_dates after insert on public.child_milestones
  for each row execute function public.child_milestone_dates();

-- Children's pastor → youth pastor (or across to Roy/Elissa). Note visible to sender, receiver and pastors.
create table public.family_handoffs (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  kind text not null check (kind in ('to_youth','to_pastor')),
  person_id uuid references public.people(id) on delete cascade,        -- child (to_youth)
  household_id uuid references public.households(id) on delete cascade, -- family (to_pastor)
  from_pastor uuid not null default auth.uid() references public.pastors(id) on delete cascade,
  to_pastor uuid references public.pastors(id) on delete set null,
  note text not null check (length(note) between 1 and 1000),
  created_at timestamptz not null default now(),
  seen_at timestamptz,
  check (num_nonnulls(person_id, household_id) >= 1)
);
alter table public.family_handoffs enable row level security;
create policy fh_read on public.family_handoffs for select to authenticated
  using (church_id = public.my_church_id()
         and (from_pastor = auth.uid() or to_pastor = auth.uid() or public.is_pastoral()));
create policy fh_mark_seen on public.family_handoffs for update to authenticated
  using (church_id = public.my_church_id() and (to_pastor = auth.uid() or (kind = 'to_pastor' and public.is_pastoral())))
  with check (church_id = public.my_church_id());

create table public.parent_cues (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid not null default auth.uid() references public.pastors(id) on delete cascade,
  week_of date not null,
  story text not null, big_idea text not null, question text not null,
  batch_id uuid references public.batches(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (pastor_id, week_of)
);
alter table public.parent_cues enable row level security;
create policy pc_own on public.parent_cues for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());
create policy pc_pastoral_read on public.parent_cues for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());

-- ── Batches: a kids/youth pastor runs their own parent-cue batches, to their parents only ──
create policy batches_family on public.batches for all to authenticated
  using (church_id = public.my_church_id() and public.is_family_pastor() and created_by = auth.uid())
  with check (church_id = public.my_church_id() and public.is_family_pastor() and created_by = auth.uid());
create policy drafts_family on public.drafts for all to authenticated
  using (church_id = public.my_church_id() and public.is_family_pastor()
         and exists (select 1 from public.batches b where b.id = batch_id and b.created_by = auth.uid()))
  with check (public.is_family_pastor()
         and exists (select 1 from public.batches b where b.id = batch_id and b.created_by = auth.uid())
         and person_id is not null and public.fam_is_my_parent(person_id));
create policy banned_family_read on public.banned_phrases for select to authenticated
  using (public.is_family_pastor());

-- ── Contacts: logged as contact_events (so Roy/Elissa see the family was reached) ──
create or replace function public.log_family_contact(p_person uuid, p_channel text default 'sms',
                                                     p_direction text default 'out', p_source text default 'manual')
returns void language plpgsql security definer set search_path = public as $$
begin
  if not fam_is_my_parent(p_person) then
    raise exception 'not one of your families' using errcode = 'insufficient_privilege';
  end if;
  insert into contact_events (church_id, person_id, pastor_id, channel, direction, source)
  values (my_church_id(), p_person, auth.uid(), p_channel, p_direction,
          case when current_via() = 'claude' then 'claude' else p_source end);
end $$;

-- ── Families list ────────────────────────────────────────────────────────────
create or replace function public.my_families()
returns table (household_id uuid, family text, parents jsonb, kids jsonb, band text, band_label text,
               aware_pastor text, last_contact timestamptz, rhythm_days int, days_since int, due bool)
language sql stable security definer set search_path = public as $$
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
    (select jsonb_agg(jsonb_build_object('id', k.id, 'name', coalesce(k.nickname, k.first_name), 'age', age_years(k.birthdate),
              'grade', k.grade, 'birthdate', k.birthdate) order by k.birthdate)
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
$$;

create or replace function public.set_family_rhythm(p_household uuid, p_days int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from fam_kids() where household_id = p_household) then
    raise exception 'not one of your families' using errcode = 'insufficient_privilege';
  end if;
  if p_days is null then delete from family_rhythms where pastor_id = auth.uid() and household_id = p_household; return; end if;
  insert into family_rhythms (pastor_id, household_id, church_id, rhythm_days)
  values (auth.uid(), p_household, my_church_id(), p_days)
  on conflict (pastor_id, household_id) do update set rhythm_days = excluded.rhythm_days;
end $$;

-- ── Today for families: up to 3, sized to the rhythm (40 families / 14 days ≈ 3 a day) ──
create or replace function public.today_families(p_limit int default 3)
returns table (household_id uuid, family text, parents jsonb, kids jsonb, band text, band_label text,
               aware_pastor text, reason text, opener text, gentle bool)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare n int; per_day int; s record; cue record;
begin
  if not is_family_pastor() then return; end if;
  select * into s from fam_settings();
  select count(*) into n from my_families();
  per_day := least(coalesce(p_limit, 3), greatest(1, ceil(n::numeric / s.rhythm_days)::int));
  select * into cue from parent_cues where pastor_id = auth.uid() and week_of > current_date - 7 order by week_of desc limit 1;
  return query
  with f as (select * from my_families()),
  sig as (
    select f.household_id,
      (select format('%s %s %s year%s ago today', k->>'name',
                case m.kind when 'salvation' then 'gave their life to Jesus' when 'baptism' then 'got baptized'
                  when 'first_serve' then 'first served' else 'first visited' end,
                date_part('year', age(current_date, m.on_date))::int,
                case when date_part('year', age(current_date, m.on_date)) = 1 then '' else 's' end)
         from jsonb_array_elements(f.kids) k join child_milestones m on m.person_id = (k->>'id')::uuid
         where m.kind in ('salvation','baptism','first_serve','first_visit') and m.on_date < current_date
           and to_char(m.on_date, 'MM-DD') = to_char(current_date, 'MM-DD') limit 1) as anniv,
      (select format('%s turns %s %s', k->>'name', (k->>'age')::int + case when next_occurrence((k->>'birthdate')::date) = current_date then 0 else 1 end,
                case when next_occurrence((k->>'birthdate')::date) = current_date then 'today'
                     else 'on ' || to_char(next_occurrence((k->>'birthdate')::date), 'Dy Mon FMDD') end)
         from jsonb_array_elements(f.kids) k
         where next_occurrence((k->>'birthdate')::date) between current_date and current_date + 7 limit 1) as bday,
      (select format('%s is new (first visit %s)', coalesce(p.nickname, p.first_name), to_char(p.first_visit_on, 'Mon FMDD'))
         from jsonb_array_elements(f.kids) k join people p on p.id = (k->>'id')::uuid
         where p.first_visit_on > current_date - 30 limit 1) as newkid,
      (select format('%s is moving up to youth soon', k->>'name')
         from jsonb_array_elements(f.kids) k
         where my_role() = 'children_pastor' and (k->>'age')::int = s.youth_age - 1
           and next_occurrence((k->>'birthdate')::date) <= current_date + 30 limit 1) as moving
    from f
  )
  select f.household_id, f.family, f.parents, f.kids, f.band, f.band_label, f.aware_pastor,
    coalesce(sg.anniv, sg.bday, sg.newkid, sg.moving,
             case when f.last_contact is null then 'You haven''t connected with this family yet'
                  else format('%s days since you last connected', f.days_since) end),
    case
      when f.band is not null then format('Thinking of your family this week. Anything I can be praying for?')
      when sg.anniv is not null then format('%s. Want an idea to celebrate it at home?', sg.anniv)
      when sg.bday is not null then format('%s! Anything they''re excited about this year?', sg.bday)
      when cue.id is not null then format('How did %s do with "%s" this week?',
             (select string_agg(k->>'name', ' and ') from jsonb_array_elements(f.kids) k), cue.question)
      else format('How''s %s doing these days?', (select string_agg(k->>'name', ' and ') from jsonb_array_elements(f.kids) k))
    end,
    f.band is not null
  from f join sig sg on sg.household_id = f.household_id
  where f.due or sg.anniv is not null
  order by (sg.anniv is not null) desc, (f.last_contact is null) desc,
           coalesce(f.days_since::numeric / nullif(f.rhythm_days, 0), 99) desc
  limit per_day;
end $$;

-- ── One family: parents, kids + milestones + my notes (audited) ─────────────
create or replace function public.get_family(p_household uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare f record; out jsonb;
begin
  select * into f from my_families() where household_id = p_household;
  if f.household_id is null then raise exception 'not one of your families' using errcode = 'insufficient_privilege'; end if;
  select jsonb_build_object(
    'household_id', f.household_id, 'family', f.family, 'parents', f.parents,
    'banner', case when f.band is not null then
       format('%s is caring for this family right now. Check with them before reaching out.', coalesce(f.aware_pastor, 'Pastor Roy/Elissa')) end,
    'last_contact', f.last_contact, 'rhythm_days', f.rhythm_days,
    'kids', (select jsonb_agg(k || jsonb_build_object(
        'milestones', (select coalesce(jsonb_agg(jsonb_build_object('kind', m.kind, 'on', m.on_date, 'note', m.note) order by m.on_date), '[]')
                       from child_milestones m where m.person_id = (k->>'id')::uuid),
        'notes', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'at', n.created_at, 'shared', cardinality(n.shared_with) > 0)), '[]')
                  from read_child_notes((k->>'id')::uuid) n)))
      from jsonb_array_elements(f.kids) k),
    'handoffs', (select coalesce(jsonb_agg(jsonb_build_object('kind', h.kind, 'note', h.note, 'at', h.created_at)), '[]')
                 from family_handoffs h where h.household_id = p_household
                   or h.person_id in (select (k->>'id')::uuid from jsonb_array_elements(f.kids) k))
  ) into out;
  return out;
end $$;

create or replace function public.add_child_milestone(p_child uuid, p_kind text, p_on date default current_date, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare id uuid;
begin
  if not (fam_can_see_child(p_child) or is_pastoral()) then
    raise exception 'not one of your kids' using errcode = 'insufficient_privilege';
  end if;
  insert into child_milestones (person_id, kind, on_date, note, added_by)
  values (p_child, p_kind, coalesce(p_on, current_date), p_note, auth.uid()) returning child_milestones.id into id;
  return id;
end $$;

create or replace function public.handoff_to_youth(p_child uuid, p_note text)
returns uuid language plpgsql security definer set search_path = public as $$
declare id uuid; yp uuid;
begin
  if my_role() <> 'children_pastor' or not fam_can_see_child(p_child) then
    raise exception 'children''s pastor, own kids only' using errcode = 'insufficient_privilege';
  end if;
  select p.id into yp from pastors p where p.church_id = my_church_id() and p.role = 'youth_pastor' and p.active order by p.created_at limit 1;
  insert into family_handoffs (church_id, kind, person_id, household_id, to_pastor, note)
  select my_church_id(), 'to_youth', p_child, household_id, yp, p_note from people where people.id = p_child
  returning family_handoffs.id into id;
  insert into child_milestones (person_id, kind, note, added_by) values (p_child, 'to_youth', null, auth.uid());
  return id;
end $$;

create or replace function public.flag_for_pastor(p_household uuid, p_reason text)
returns uuid language plpgsql security definer set search_path = public as $$
declare id uuid; ap uuid;
begin
  if not exists (select 1 from fam_kids() where household_id = p_household) then
    raise exception 'not one of your families' using errcode = 'insufficient_privilege';
  end if;
  select p.assigned_pastor into ap from fam_parents() x join people p on p.id = x.person_id
   where x.household_id = p_household and p.assigned_pastor is not null limit 1;
  insert into family_handoffs (church_id, kind, household_id, to_pastor, note)
  values (my_church_id(), 'to_pastor', p_household, ap, p_reason) returning family_handoffs.id into id;
  return id;
end $$;

-- Kids within 30 days of the youth age (children's pastor's handoff list).
create or replace function public.moving_to_youth(p_days int default 30)
returns table (person_id uuid, name text, family text, birthday date, handed_off bool)
language sql stable security definer set search_path = public as $$
  select p.id, coalesce(p.nickname, p.first_name), h.name, next_occurrence(p.birthdate),
         exists (select 1 from family_handoffs fh where fh.person_id = p.id and fh.kind = 'to_youth')
  from fam_kids() k join people p on p.id = k.person_id join households h on h.id = k.household_id, fam_settings() s
  where my_role() = 'children_pastor' and k.age = s.youth_age - 1
    and next_occurrence(p.birthdate) <= current_date + p_days
$$;

-- ── Parent cue: save the lesson, open a batch, return who to write for ──────
create or replace function public.create_parent_cue(p_week date, p_story text, p_big_idea text, p_question text)
returns table (cue_id uuid, batch_id uuid, household_id uuid, family text, parent_id uuid, parent_name text, kids text)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare c uuid; b uuid; wk date := date_trunc('week', coalesce(p_week, current_date))::date;
begin
  if not is_family_pastor() then raise exception 'for kids and youth pastors' using errcode = 'insufficient_privilege'; end if;
  insert into parent_cues (church_id, pastor_id, week_of, story, big_idea, question)
  values (my_church_id(), auth.uid(), wk, p_story, p_big_idea, p_question)
  on conflict (pastor_id, week_of) do update set story = excluded.story, big_idea = excluded.big_idea, question = excluded.question
  returning parent_cues.id, parent_cues.batch_id into c, b;
  if b is null or not exists (select 1 from batches where id = b and status in ('draft','review')) then
    insert into batches (church_id, name, occasion, created_by)
    values (my_church_id(), format('Parent cue, week of %s', to_char(wk, 'Mon FMDD')), 'parent_cue:' || c, auth.uid())
    returning batches.id into b;
    update parent_cues set batch_id = b where id = c;
  end if;
  return query
  select c, b, f.household_id, f.family, pp.id, pp.name,
         (select string_agg(k->>'name', ' and ') from jsonb_array_elements(f.kids) k)
  from my_families() f
  cross join lateral (
    -- the parent who usually answers: most recent inbound contact, else first textable parent
    select (pr->>'id')::uuid as id, pr->>'name' as name from jsonb_array_elements(f.parents) pr
    where pr->>'phone' is not null and not (pr->>'do_not_text')::bool
    order by (select max(occurred_at) from contact_events ce where ce.person_id = (pr->>'id')::uuid and ce.direction = 'in') desc nulls last,
             pr->>'name'
    limit 1) pp
  where f.band is null   -- families in a hard season get a personal note, not a curriculum text
  order by f.family;
end $$;

-- ── Sending: kids/youth pastors send their own batches from the app (same throttle, quiet hours) ──
create or replace function public.claim_next_draft(p_batch uuid)
returns table (state text, draft_id uuid, body text, phones text[], names text[], wait_seconds int)
language plpgsql security definer set search_path = public as $$
declare
  b record; tz text; local_t time; last_sent timestamptz; d public.drafts; blocked uuid[];
begin
  if current_via() = 'claude' then raise exception 'only the app sends' using errcode = 'insufficient_privilege'; end if;
  select * into b from batches where id = p_batch and church_id = my_church_id() for update;
  if b.id is null or not (is_admin() or is_family_pastor()) or b.created_by <> auth.uid() or b.status <> 'sending' then
    return query select 'stopped', null::uuid, null::text, null::text[], null::text[], 0; return;
  end if;
  perform set_config('app.sending', 'on', true);

  -- a claim that never reported back (app killed mid-send): never re-send, flag for a look
  update drafts set status = 'unknown', error = 'app stopped mid-send; check Messages'
   where batch_id = p_batch and status = 'sending' and claimed_at < now() - interval '5 minutes';

  select timezone into tz from churches where id = b.church_id;
  local_t := (now() at time zone tz)::time;
  if local_t < time '08:00' or local_t >= time '21:00' then
    update batches set status = 'paused' where id = p_batch;
    return query select 'quiet', null::uuid, null::text, null::text[], null::text[], 0; return;
  end if;

  if exists (select 1 from drafts where batch_id = p_batch and status = 'sending') then
    return query select 'wait', null::uuid, null::text, null::text[], null::text[], 30; return;
  end if;

  select max(sent_at) into last_sent from drafts where batch_id = p_batch and status in ('sent','failed','manual');
  if last_sent is not null and last_sent > now() - interval '25 seconds' then
    return query select 'wait', null::uuid, null::text, null::text[], null::text[],
      greatest(5, 30 - extract(epoch from now() - last_sent)::int); return;
  end if;

  -- households that got a batch text in the last hour (§12a.5)
  select coalesce(array_agg(distinct r.household_id), '{}') into blocked
    from drafts x cross join lateral draft_recipients(x) r
   where x.batch_id = p_batch and x.status = 'sent' and x.sent_at > now() - interval '1 hour' and r.household_id is not null;

  select x.* into d from drafts x
   where x.batch_id = p_batch and x.status = 'approved'
     and not exists (select 1 from draft_recipients(x) r where r.household_id = any(blocked))
   order by x.sort_order, x.created_at
   limit 1 for update skip locked;

  if d.id is null then
    if exists (select 1 from drafts where batch_id = p_batch and status = 'approved') then
      return query select 'wait', null::uuid, null::text, null::text[], null::text[], 300; return;
    end if;
    update batches set status = 'done' where id = p_batch;
    return query select 'done', null::uuid, null::text, null::text[], null::text[], 0; return;
  end if;

  update drafts set status = 'sending', claimed_at = now() where id = d.id;
  return query
    select 'send', d.id, d.body,
           array(select r.phone from draft_recipients(d) r),
           array(select concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)
                   from draft_recipients(d) r join people p on p.id = r.person_id),
           0;
end $$;

revoke execute on function public.fam_settings(), public.set_family_settings(int,int,int,int), public.fam_kids(), public.fam_parents(),
  public.fam_can_see_child(uuid), public.fam_is_my_parent(uuid), public.fam_parent_band(uuid), public.read_child_notes(uuid),
  public.log_family_contact(uuid,text,text,text), public.my_families(), public.set_family_rhythm(uuid,int), public.today_families(int),
  public.get_family(uuid), public.add_child_milestone(uuid,text,date,text), public.handoff_to_youth(uuid,text),
  public.flag_for_pastor(uuid,text), public.moving_to_youth(int), public.create_parent_cue(date,text,text,text) from public, anon;
grant execute on function public.fam_settings(), public.set_family_settings(int,int,int,int), public.fam_kids(), public.fam_parents(),
  public.fam_can_see_child(uuid), public.fam_is_my_parent(uuid), public.fam_parent_band(uuid), public.read_child_notes(uuid),
  public.log_family_contact(uuid,text,text,text), public.my_families(), public.set_family_rhythm(uuid,int), public.today_families(int),
  public.get_family(uuid), public.add_child_milestone(uuid,text,date,text), public.handoff_to_youth(uuid,text),
  public.flag_for_pastor(uuid,text), public.moving_to_youth(int), public.create_parent_cue(date,text,text,text) to authenticated;
