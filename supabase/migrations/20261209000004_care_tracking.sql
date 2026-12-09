-- Freeway Care · promises, commitments, life events, connections, groups,
-- attendance, contact events, snoozes, rest, data requests (§5, §7, §13a)

create table public.promises (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  promise text not null,
  due_on date,
  status text not null default 'open' check (status in ('open','done','dropped')),
  done_on date,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table public.commitments (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  push_id uuid,
  kind text not null,          -- scripture, serve, invite, prayer, generosity (never amounts, never whether they gave)
  description text,
  chosen_on date not null default current_date,
  check_back_on date,
  status text not null default 'open' check (status in ('open','kept','adjusted','dropped')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  -- Non-negotiable #6 guard: no money in commitments.
  constraint commitments_no_money check (coalesce(description,'') !~ '\$\s*\d|\d+\s*(dollars|bucks)')
);

create table public.life_events (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  author_pastor uuid references public.pastors(id) on delete set null,
  event_type text not null check (event_type in ('baby','engagement','wedding','hospital','surgery',
    'death_in_family','move','new_job','job_loss','graduation','retirement','baptism','salvation',
    'first_visit','joined_group','started_serving','other')),
  event_date date,
  note text,
  source text not null default 'pastor' check (source in ('pastor','pco','muse','birthday_engine')),
  acknowledged bool not null default false,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table public.connections (
  church_id uuid not null references public.churches(id),
  person_a uuid not null references public.people(id) on delete cascade,
  person_b uuid not null references public.people(id) on delete cascade,
  kind text not null check (kind in ('invited_by','friends','small_group','serves_with','coworkers','neighbors','introduced_by_pastor')),
  since date,
  primary key (person_a, person_b, kind),
  check (person_a <> person_b)
);

create table public.groups (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  name text not null,
  kind text not null check (kind in ('small_group','serve_team','class','mens','womens','youth')),
  pco_group_id text,
  leader_person_id uuid references public.people(id) on delete set null,
  unique (church_id, pco_group_id)
);

create table public.group_members (
  church_id uuid not null references public.churches(id),
  group_id uuid not null references public.groups(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  joined_on date,
  role text,
  primary key (group_id, person_id)
);

create table public.attendance (
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  service_date date not null,
  source text not null default 'pco',
  primary key (person_id, service_date)
);

-- Metadata only. Never a message body (non-negotiable #3).
create table public.contact_events (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  thread_id uuid references public.threads(id) on delete set null,
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  channel text not null check (channel in ('sms','call','in_person','video','email','card')),
  direction text not null check (direction in ('out','in')),
  occurred_at timestamptz not null default now(),
  source text not null check (source in ('tap_to_text','tap_to_call','batch_send','call_log',
    'notification','share','note','claude','manual','waiting_cleared')),
  created_at timestamptz not null default now()
);
create index on public.contact_events (person_id, occurred_at desc);
create index on public.contact_events (pastor_id, occurred_at desc);

create table public.snoozes (
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  until date not null,
  reason text,
  primary key (person_id, pastor_id)
);

create table public.pastor_rest (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  pastor_id uuid not null references public.pastors(id) on delete cascade,
  weekday int check (weekday between 0 and 6),
  starts_on date, ends_on date,
  note text,
  check (weekday is not null or (starts_on is not null and ends_on is not null))
);

create table public.data_requests (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid references public.people(id) on delete set null,   -- kept null after deletion
  person_label text,                                                  -- initials only, for the log
  kind text not null check (kind in ('view','delete')),
  requested_on date not null default current_date,
  completed_on date,
  handled_by uuid references public.pastors(id)
);

-- ── Triggers ───────────────────────────────────────────────────────────────
do $$
declare t text;
begin
  foreach t in array array['promises','commitments','life_events','attendance','contact_events','snoozes','group_members'] loop
    execute format('create trigger %I_church before insert or update of person_id on public.%I
                      for each row execute function public.set_church_from_person()', t, t);
  end loop;
  foreach t in array array['promises','commitments','life_events'] loop
    execute format('create index on public.%I (person_id)', t);
    execute format('create trigger %I_author before insert or update on public.%I
                      for each row execute function public.set_author()', t, t);
  end loop;
end $$;

-- connections: church comes from person_a; both must be in the same church
create or replace function public.check_connection_church() returns trigger
language plpgsql security definer set search_path = public as $$
declare a uuid; b uuid;
begin
  select church_id into a from people where id = new.person_a;
  select church_id into b from people where id = new.person_b;
  if a is null or a is distinct from b then
    raise exception 'connection across churches' using errcode = 'check_violation';
  end if;
  new.church_id := a;
  return new;
end $$;
create trigger connections_church before insert or update on public.connections
  for each row execute function public.check_connection_church();

create or replace function public.set_pastor_self() returns trigger
language plpgsql as $$
begin
  if auth.uid() is not null then new.pastor_id := auth.uid(); end if;
  return new;
end $$;
create trigger contact_events_pastor before insert on public.contact_events
  for each row execute function public.set_pastor_self();
create trigger snoozes_pastor before insert or update on public.snoozes
  for each row execute function public.set_pastor_self();

-- ── RLS ────────────────────────────────────────────────────────────────────
do $$
declare t text;
begin
  -- shared tier, pastors read + write
  foreach t in array array['promises','commitments','life_events','connections','groups','group_members','attendance'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format($p$create policy %I_rw on public.%I for all to authenticated
                      using (church_id = public.my_church_id() and public.is_pastoral())
                      with check (church_id = public.my_church_id() and public.is_pastoral())$p$, t, t);
  end loop;
end $$;

-- Contact log: all pastors read (mutual accountability), append-only, own rows.
alter table public.contact_events enable row level security;
create policy contact_events_read on public.contact_events for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy contact_events_insert on public.contact_events for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastoral() and pastor_id = auth.uid());
create policy contact_events_admin_delete on public.contact_events for delete to authenticated
  using (church_id = public.my_church_id() and public.is_admin());

alter table public.snoozes enable row level security;
create policy snoozes_rw on public.snoozes for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral())
  with check (church_id = public.my_church_id() and pastor_id = auth.uid());

alter table public.pastor_rest enable row level security;
create policy pastor_rest_read on public.pastor_rest for select to authenticated
  using (church_id = public.my_church_id());
create policy pastor_rest_own on public.pastor_rest for all to authenticated
  using (pastor_id = auth.uid()) with check (pastor_id = auth.uid() and church_id = public.my_church_id());

alter table public.data_requests enable row level security;
create policy data_requests_admin on public.data_requests for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());
create policy data_requests_pastor_insert on public.data_requests for insert to authenticated
  with check (church_id = public.my_church_id() and public.is_pastoral());
