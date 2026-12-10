-- Freeway Care · step 24: data requests (SPEC §7, §9 screen 10, §13) and the audit log screen.

alter table public.data_requests
  add column status text not null default 'open' check (status in ('open','done','cancelled')),
  add column due_on date,
  add column requested_by uuid references public.pastors(id) on delete set null,
  add column note text check (length(note) <= 300);

-- Deleted people never come back from Planning Center. Only a hash of the PCO id is kept.
create table public.deleted_people (
  church_id uuid not null references public.churches(id),
  pco_id_hash text not null,
  deleted_on date not null default current_date,
  primary key (church_id, pco_id_hash)
);
alter table public.deleted_people enable row level security;   -- no policies: owner (PCO sync) only

create or replace function public.pco_hash(p text) returns text language sql immutable as $$
  select encode(sha256(convert_to(p, 'UTF8')), 'hex')
$$;

create or replace function public.initials(p public.people) returns text language sql immutable as $$
  select upper(left(coalesce(p.first_name, ''), 1) || left(coalesce(p.last_name, ''), 1))
$$;

-- Any pastor can log a request a person made to them. The admin handles it.
create or replace function public.request_data(p_person uuid, p_kind text, p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare x people; v_id uuid;
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  if p_kind not in ('view','delete') then raise exception 'view or delete'; end if;
  select * into x from people where id = p_person and church_id = my_church_id();
  if x.id is null then raise exception 'person not found'; end if;
  select id into v_id from data_requests where person_id = p_person and kind = p_kind and status = 'open';
  if v_id is not null then return v_id; end if;
  insert into data_requests (church_id, person_id, person_label, kind, due_on, requested_by, note)
  values (my_church_id(), p_person, initials(x), p_kind,
          case when p_kind = 'delete' then current_date + 7 else current_date + 30 end, auth.uid(), p_note)
  returning id into v_id;
  return v_id;
end $$;

create or replace function public.list_data_requests(p_all bool default false)
returns table (id uuid, person_id uuid, person text, kind text, status text, requested_on date, due_on date,
               overdue bool, requested_by text, completed_on date, note text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
    select d.id, d.person_id,
           case when p.id is null then d.person_label || ' (deleted)' else concat_ws(' ', p.first_name, p.last_name) end,
           d.kind, d.status, d.requested_on, d.due_on, d.status = 'open' and d.due_on < current_date,
           pa.name, d.completed_on, d.note
    from data_requests d left join people p on p.id = d.person_id left join pastors pa on pa.id = d.requested_by
    where d.church_id = my_church_id() and (p_all or d.status = 'open' or d.completed_on > current_date - 90)
    order by d.status = 'open' desc, d.due_on;
end $$;

-- "What do you keep about me?" Facts and counts to read to the person. No ratings (never shown to the person),
-- no sensitive text (author-only), no message bodies or giving (never stored).
create or replace function public.data_request_summary(p_request uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d data_requests; x people;
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  select * into d from data_requests where id = p_request and church_id = my_church_id();
  select * into x from people where id = d.person_id;
  if x.id is null then raise exception 'person not found'; end if;
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (x.church_id, auth.uid(), current_via(), 'read', 'data_request_summary', d.id, x.id);
  return jsonb_build_object(
    'basics', jsonb_strip_nulls(jsonb_build_object('name', concat_ws(' ', x.first_name, x.last_name), 'nickname', x.nickname,
       'phone', x.phone_e164, 'email', x.email, 'birthdate', x.birthdate, 'first_visit_on', x.first_visit_on,
       'household', (select name from households where id = x.household_id),
       'baptized_on', x.baptized_on, 'salvation_on', x.salvation_on, 'joined_on', x.joined_on,
       'path_stage', x.path_stage, 'next_step', x.next_step, 'notes_consent', x.notes_consent,
       'notes_consent_at', x.notes_consent_at, 'do_not_text', x.do_not_text)),
    'counts', jsonb_build_object(
       'conversations_logged', (select count(*) from contact_events where person_id = x.id),
       'last_conversation', (select max(occurred_at)::date from contact_events where person_id = x.id),
       'attendance_records', (select count(*) from attendance where person_id = x.id),
       'groups', (select count(*) from group_members where person_id = x.id),
       'promises', (select count(*) from promises where person_id = x.id),
       'life_events', (select count(*) from life_events where person_id = x.id),
       'prayer_requests', (select count(*) from prayer_requests where person_id = x.id),
       'pressure_points', (select count(*) from pressure_points where person_id = x.id),
       'private_notes', (select count(*) from private_notes where person_id = x.id),
       'quick_notes', (select count(*) from quick_notes where person_id = x.id),
       'about_entries', (select count(*) from work where person_id = x.id) + (select count(*) from life_goals where person_id = x.id)
          + (select count(*) from dreams where person_id = x.id) + (select count(*) from bible_reading where person_id = x.id)
          + (select count(*) from relationships where person_id = x.id) + (select count(*) from gifts_skills where person_id = x.id)
          + (select count(*) from interests where person_id = x.id)),
    'never_kept', jsonb_build_array('the words of any text message', 'giving or donation records'),
    'explain', 'Prayer requests and private notes are only readable by the pastor who wrote them. Ask that pastor to go over them with the person.');
end $$;

-- Delete everything about the person (every table cascades from people), keep only the log.
create or replace function public.complete_data_request(p_request uuid, p_cancel bool default false)
returns void language plpgsql security definer set search_path = public as $$
declare d data_requests; x people;
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  select * into d from data_requests where id = p_request and church_id = my_church_id() and status = 'open';
  if d.id is null then raise exception 'no open request'; end if;
  if p_cancel then
    update data_requests set status = 'cancelled', completed_on = current_date, handled_by = auth.uid() where id = d.id;
    return;
  end if;
  if d.kind = 'delete' then
    if current_via() = 'claude' then
      raise exception 'Deleting a person is done in the app by the admin, not through Claude' using errcode = 'insufficient_privilege';
    end if;
    select * into x from people where id = d.person_id;
    if x.id is not null then
      if x.pco_id is not null then
        insert into deleted_people (church_id, pco_id_hash) values (x.church_id, pco_hash(x.pco_id)) on conflict do nothing;
      end if;
      delete from pending_signals where suggested_person_id = x.id;
      insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
      values (x.church_id, auth.uid(), current_via(), 'delete', 'people', x.id, x.id);
      delete from people where id = x.id;          -- cascades to every person table
    end if;
  end if;
  update data_requests set status = 'done', completed_on = current_date, handled_by = auth.uid() where id = d.id;
end $$;

-- ── Audit log screen (admin) ─────────────────────────────────────────────────
-- Who read or changed what, when, and through what (app / Claude / system / Muse). Never content.
create or replace function public.audit_feed(p_days int default 7, p_person uuid default null, p_sensitive_only bool default false)
returns table (at timestamptz, actor text, via text, action text, what text, person text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
    select a.at, coalesce(pa.name, case when a.actor is null then 'System' else 'Former user' end), a.via, a.action,
           replace(a.table_name, '_', ' '),
           case when a.person_id is null then null
                else coalesce((select concat_ws(' ', p.first_name, p.last_name) from people p where p.id = a.person_id), 'deleted person') end
    from audit_log a left join pastors pa on pa.id = a.actor
    where a.church_id = my_church_id()
      and a.at > now() - make_interval(days => greatest(1, least(p_days, 365)))
      and (p_person is null or a.person_id = p_person)
      and (not p_sensitive_only or a.table_name in ('prayer_requests','pressure_points','private_notes','quick_notes','child_notes','data_request_summary'))
    order by a.at desc
    limit 500;
end $$;

revoke execute on function public.request_data(uuid, text, text), public.list_data_requests(bool),
  public.data_request_summary(uuid), public.complete_data_request(uuid, bool), public.audit_feed(int, uuid, bool) from public, anon;
grant execute on function public.request_data(uuid, text, text), public.list_data_requests(bool),
  public.data_request_summary(uuid), public.complete_data_request(uuid, bool), public.audit_feed(int, uuid, bool) to authenticated;
