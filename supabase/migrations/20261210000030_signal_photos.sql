-- Freeway Care · Muse signals may carry one photo (Roy, 2026-12-10). SPEC §10 Muse, §5 privacy.
-- The connector downloads the photo into a private bucket (no public URLs). Pastors see it; it is deleted
-- when the signal is dismissed, or when the person or life event is deleted (sweep_signal_photos).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('signal-photos', 'signal-photos', false, 5242880, array['image/jpeg','image/png','image/webp'])
on conflict (id) do nothing;

alter table public.pending_signals add column if not exists photo_path text;
alter table public.life_events add column if not exists photo_path text;

-- Objects are <church_id>/<uuid>.<ext>. Pastoral staff of that church can view; nobody uploads but the connector (service role).
create policy signal_photos_read on storage.objects for select to authenticated
  using (bucket_id = 'signal-photos' and public.is_pastoral()
         and (storage.foldername(name))[1] = public.my_church_id()::text);

drop function if exists public.muse_add_signal(uuid, text, text, date, text);
create or replace function public.muse_add_signal(p_church uuid, p_name text, p_type text, p_date date, p_url text, p_photo text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare id uuid; sug uuid;
begin
  if p_photo is not null and split_part(p_photo, '/', 1) <> p_church::text then raise exception 'bad photo path'; end if;
  select (array_agg(p.id))[1] into sug from people p
  where p.church_id = p_church and p.status not in ('deceased')
    and lower(concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name)) = lower(trim(p_name))
  having count(*) = 1;
  perform set_config('app.via', 'muse', true);
  insert into pending_signals (church_id, name, event_type, event_date, source_url, suggested_person_id, photo_path)
  values (p_church, trim(p_name), p_type, p_date, p_url, sug, p_photo) returning pending_signals.id into id;
  insert into audit_log (church_id, actor, via, action, table_name, row_id) values (p_church, null, 'muse', 'insert', 'pending_signals', id);
  return id;
end $$;
revoke execute on function public.muse_add_signal(uuid, text, text, date, text, text) from public, anon, authenticated;

-- Confirming carries the photo onto the life event; dismissing drops the reference (the sweep deletes the file).
create or replace function public.confirm_signal(p_signal uuid, p_person uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare s pending_signals; who uuid; le uuid;
begin
  select * into s from pending_signals where id = p_signal and church_id = my_church_id() for update;
  if s.id is null or not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if s.status <> 'pending' then raise exception 'already %', s.status using errcode = 'check_violation'; end if;
  who := coalesce(p_person, s.suggested_person_id);
  if who is null or not exists (select 1 from people where id = who and church_id = s.church_id) then
    raise exception 'which person? no confident match' using errcode = 'check_violation';
  end if;
  insert into life_events (church_id, person_id, author_pastor, event_type, event_date, source, source_url, photo_path)
  values (s.church_id, who, auth.uid(), s.event_type, coalesce(s.event_date, s.created_at::date), 'muse', s.source_url, s.photo_path)
  returning id into le;
  update pending_signals set status = 'confirmed', person_id = who, life_event_id = le, decided_by = auth.uid(), decided_at = now()
  where id = s.id;
  return le;
end $$;

create or replace function public.dismiss_signal(p_signal uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  update pending_signals set status = 'dismissed', decided_by = auth.uid(), decided_at = now(), photo_path = null
  where id = p_signal and church_id = my_church_id() and status = 'pending';
end $$;

-- Photo files no longer referenced by a pending signal or a life event (dismissed, person deleted, event deleted).
-- The connector deletes these through the Storage API (direct deletes from storage tables are not allowed).
create or replace function public.orphan_signal_photos() returns setof text
language sql security definer set search_path = public, storage as $$
  select o.name from storage.objects o
  where o.bucket_id = 'signal-photos' and o.created_at < now() - interval '10 minutes'
    and not exists (select 1 from public.pending_signals s where s.photo_path = o.name and s.status <> 'dismissed')
    and not exists (select 1 from public.life_events e where e.photo_path = o.name)
  limit 100
$$;
revoke execute on function public.orphan_signal_photos() from public, anon, authenticated;
