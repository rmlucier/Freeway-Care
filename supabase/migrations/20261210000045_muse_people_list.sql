-- Muse people list (Roy, 2026-12-10): Setup → Admin builds a copyable Muse prompt with the NAMES of the church's
-- adults so Muse can match them against Roy's Facebook/Instagram friends and send life-event signals only for them.
-- Names only: no phones, emails, ages, ratings, notes or care data (§7). No one under 18. Archived / "Not ours"
-- people are out (in_care_pool). Muse never reads this: the admin copies it by hand, and each copy is recorded.

create table public.muse_list_copies (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id) on delete cascade,
  copied_by uuid references public.pastors(id) on delete set null,
  copied_at timestamptz not null default now(),
  kind text not null check (kind in ('full', 'new')),
  person_ids uuid[] not null default '{}'
);
create index on public.muse_list_copies (church_id, copied_at desc);
alter table public.muse_list_copies enable row level security;
create policy muse_list_copies_admin on public.muse_list_copies for select to authenticated
  using (church_id = public.my_church_id() and public.is_admin());
create trigger muse_list_copies_audit after insert on public.muse_list_copies
  for each row execute function public.audit_row();

-- Everyone Muse may know about, and whether they were in a list already copied to Muse.
create or replace function public.muse_people()
returns table (person_id uuid, name text, already_sent boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  return query
    with sent as (select distinct unnest(c.person_ids) as id from muse_list_copies c where c.church_id = my_church_id())
    select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
           exists (select 1 from sent s where s.id = p.id)
    from people p
    where p.church_id = my_church_id() and in_care_pool(p)
      and (p.birthdate is null or age_years(p.birthdate) >= 18)
    order by p.last_name nulls last, coalesce(p.nickname, p.first_name);
end $$;

create or replace function public.muse_list_copied(p_kind text, p_ids uuid[]) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  insert into muse_list_copies (church_id, copied_by, kind, person_ids)
  select my_church_id(), auth.uid(), p_kind, coalesce(array_agg(p.id), '{}')
  from people p where p.id = any(p_ids) and p.church_id = my_church_id();
end $$;

-- When the last list went to Muse (for the check-in reminder).
create or replace function public.muse_list_last_copied() returns timestamptz
language sql stable security definer set search_path = public as $$
  select max(copied_at) from muse_list_copies where church_id = my_church_id() and is_admin()
$$;

revoke execute on function public.muse_people(), public.muse_list_copied(text, uuid[]), public.muse_list_last_copied() from public, anon;
grant execute on function public.muse_people(), public.muse_list_copied(text, uuid[]), public.muse_list_last_copied() to authenticated;
