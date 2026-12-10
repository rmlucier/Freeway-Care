-- Freeway Care · fix a contact log (Roy, 2026-12-10: "accidentally clicked call"). The log stays append-only for
-- everyone else; the pastor who logged it (or the admin) can change the channel/time or remove it. Every change is audited.
create or replace function public.remove_contact(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
declare c contact_events;
begin
  select * into c from contact_events where id = p_id and church_id = my_church_id();
  if c.id is null or not (c.pastor_id = auth.uid() or is_admin()) then
    raise exception 'only the pastor who logged it can remove it' using errcode = 'insufficient_privilege';
  end if;
  delete from contact_events where id = c.id;
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (c.church_id, auth.uid(), coalesce(nullif(current_setting('app.via', true), ''), 'app'), 'delete', 'contact_events', c.id, c.person_id);
end $$;

create or replace function public.edit_contact(p_id uuid, p_channel text default null, p_occurred_at timestamptz default null) returns void
language plpgsql security definer set search_path = public as $$
declare c contact_events;
begin
  select * into c from contact_events where id = p_id and church_id = my_church_id();
  if c.id is null or c.pastor_id <> auth.uid() then
    raise exception 'only the pastor who logged it can change it' using errcode = 'insufficient_privilege';
  end if;
  if p_occurred_at > now() + interval '5 minutes' then raise exception 'that time is in the future' using errcode = 'check_violation'; end if;
  update contact_events set channel = coalesce(p_channel, channel), occurred_at = coalesce(p_occurred_at, occurred_at) where id = c.id;
  insert into audit_log (church_id, actor, via, action, table_name, row_id, person_id)
  values (c.church_id, auth.uid(), coalesce(nullif(current_setting('app.via', true), ''), 'app'), 'update', 'contact_events', c.id, c.person_id);
end $$;
revoke execute on function public.remove_contact(uuid), public.edit_contact(uuid, text, timestamptz) from public, anon;
grant execute on function public.remove_contact(uuid), public.edit_contact(uuid, text, timestamptz) to authenticated;
