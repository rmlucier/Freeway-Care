-- Freeway Care · PCO People sync (§10, §16: "PCO sync never overwrites a pastor-edited field
-- without showing a conflict"). PCO stays the master for basics; pastors' edits win until resolved.

alter table public.people add column pco_values jsonb not null default '{}';   -- last values seen from PCO, per field
alter table public.churches add column pco_last_sync_at timestamptz;

create table public.pco_sync_runs (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  ok bool,
  seen int not null default 0, created int not null default 0, updated int not null default 0,
  skipped int not null default 0, conflicts int not null default 0,
  error text
);

create table public.pco_conflicts (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  field text not null,
  app_value text,
  pco_value text,
  note text,
  detected_at timestamptz not null default now(),
  resolved_at timestamptz,
  resolution text check (resolution in ('keep_app','take_pco')),
  resolved_by uuid references public.pastors(id)
);
create unique index pco_conflicts_open on public.pco_conflicts (person_id, field) where resolved_at is null;

-- Pilot mode (§15 milestone: "import 10 men only"): if this has rows for a church,
-- only these PCO ids are imported.
create table public.pco_import_allowlist (
  church_id uuid not null references public.churches(id),
  pco_id text not null,
  label text,
  primary key (church_id, pco_id)
);

alter table public.pco_sync_runs enable row level security;
alter table public.pco_conflicts enable row level security;
alter table public.pco_import_allowlist enable row level security;
create policy pco_runs_read on public.pco_sync_runs for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy pco_conflicts_read on public.pco_conflicts for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy pco_conflicts_resolve on public.pco_conflicts for update to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and public.is_pastoral());
create policy pco_allowlist_admin on public.pco_import_allowlist for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());

create trigger pco_conflicts_audit after insert or update or delete on public.pco_conflicts
  for each row execute function public.audit_row();

-- Resolve a conflict: keep the pastor's value, or take PCO's.
create or replace function public.resolve_pco_conflict(p_id uuid, p_resolution text)
returns void language plpgsql security invoker set search_path = public as $$
declare c record;
begin
  if p_resolution not in ('keep_app','take_pco') then raise exception 'resolution must be keep_app or take_pco'; end if;
  select * into c from pco_conflicts where id = p_id and resolved_at is null;
  if c is null then raise exception 'conflict not found or already resolved'; end if;
  if p_resolution = 'take_pco' then
    if c.field not in ('first_name','last_name','nickname','gender','birthdate','phone_e164','email','photo_url') then
      raise exception 'field % can''t be set from PCO', c.field;
    end if;
    execute format('update people set %I = $1::%s where id = $2', c.field,
                   case c.field when 'birthdate' then 'date' else 'text' end)
      using c.pco_value, c.person_id;
  end if;
  update pco_conflicts set resolved_at = now(), resolution = p_resolution, resolved_by = auth.uid() where id = p_id;
end $$;
grant execute on function public.resolve_pco_conflict(uuid, text) to authenticated;
