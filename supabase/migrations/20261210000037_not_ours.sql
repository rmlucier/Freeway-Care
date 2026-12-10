-- Freeway Care · "Not ours" (Roy, 2026-12-10): people in PCO who aren't Freeway people (gave once, another church,
-- moved, deceased). Archived with a reason; hidden everywhere; PCO sync never un-archives; never deleted (PCO would re-import).
alter table public.people
  add column archive_reason text check (archive_reason in ('other_church','donor','moved','deceased','other')),
  add column archive_note text check (length(archive_note) <= 120);

create or replace function public.mark_not_ours(p_person uuid, p_reason text, p_note text default null) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_reason not in ('other_church','donor','moved','deceased','other') then
    raise exception 'reason: other_church, donor, moved, deceased or other' using errcode = 'check_violation';
  end if;
  update people set archived_at = now(), triage = 'archive', triaged_at = now(), triaged_by = auth.uid(),
    archive_reason = p_reason, archive_note = nullif(trim(p_note), ''), care_confirmed_at = null, needs_care = false
  where id = p_person and church_id = my_church_id();
  if not found then raise exception 'no such person' using errcode = 'no_data_found'; end if;
end $$;
revoke execute on function public.mark_not_ours(uuid, text, text) from public, anon;
grant execute on function public.mark_not_ours(uuid, text, text) to authenticated;

-- Undo / re-sort clears the reason too.
create or replace function public.triage_person(p_person uuid, p_choice text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if p_choice not in ('keep','fringe','archive','undo') then raise exception 'keep, fringe, archive or undo' using errcode = 'check_violation'; end if;
  update people set
    triage = nullif(p_choice, 'undo'), triaged_at = now(), triaged_by = auth.uid(),
    archived_at = case when p_choice = 'archive' then now() else null end,
    archive_reason = case when p_choice = 'archive' then archive_reason end,
    archive_note = case when p_choice = 'archive' then archive_note end,
    care_confirmed_at = case when p_choice in ('keep','fringe') then coalesce(care_confirmed_at, now())
                             when p_choice = 'archive' then null else care_confirmed_at end,
    attend_pattern = case when p_choice = 'fringe' and attend_pattern is null then 'few_months' else attend_pattern end
  where id = p_person and church_id = my_church_id();
  if not found then raise exception 'no such person' using errcode = 'no_data_found'; end if;
end $$;
