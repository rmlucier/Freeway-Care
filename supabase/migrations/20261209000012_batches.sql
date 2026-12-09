-- Freeway Care · step 11: batches + throttled send (SPEC §8 non-negotiable 8, §9 screen 7, §12a.4–5)
-- Claude drafts; only the app approves and sends. Each draft sends at most once: a claimed draft that
-- never reports back becomes 'unknown' (check Messages), never re-sent.

create table public.batches (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  name text not null,
  occasion text,
  status text not null default 'draft'
    check (status in ('draft','review','sending','paused','done','cancelled')),
  created_by uuid not null default auth.uid() references public.pastors(id),
  send_started_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.drafts (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  batch_id uuid not null references public.batches(id) on delete cascade,
  thread_id uuid references public.threads(id) on delete cascade,
  person_id uuid references public.people(id) on delete cascade,
  body text not null check (length(body) between 1 and 640),
  sort_order int not null default 0,
  status text not null default 'pending'
    check (status in ('pending','approved','skipped','sending','sent','failed','manual','unknown')),
  idempotency_key text not null unique default gen_random_uuid()::text,
  claimed_at timestamptz,
  sent_at timestamptz,
  error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (num_nonnulls(thread_id, person_id) = 1)
);
create unique index drafts_one_per_thread on public.drafts (batch_id, thread_id) where thread_id is not null;
create unique index drafts_one_per_person on public.drafts (batch_id, person_id) where person_id is not null;
create index on public.drafts (batch_id, status, sort_order);

create trigger batches_touch before update on public.batches for each row execute function public.touch_updated_at();
create trigger drafts_touch before update on public.drafts for each row execute function public.touch_updated_at();

-- church + recipient rules on every draft
create or replace function public.check_draft() returns trigger
language plpgsql security definer set search_path = public as $$
declare b record; n int;
begin
  select church_id, status into b from batches where id = new.batch_id;
  new.church_id := b.church_id;
  if tg_op = 'INSERT' then
    if b.status not in ('draft','review') then
      raise exception 'batch is no longer open for drafts' using errcode = 'check_violation';
    end if;
    select count(*) into n from drafts where batch_id = new.batch_id;
    if n >= 80 then raise exception 'max 80 drafts per batch' using errcode = 'check_violation'; end if;
  end if;
  if new.person_id is not null and exists (
       select 1 from people p where p.id = new.person_id
       and (p.church_id <> b.church_id or p.do_not_text or p.exclude_from_care or p.status = 'deceased'
            or p.phone_e164 is null or (p.birthdate is not null and age_years(p.birthdate) < 18))) then
    raise exception 'person can''t get a batch text (do-not-text, excluded, no phone, or under 18: use a teen_parent thread)'
      using errcode = 'check_violation';
  end if;
  if new.thread_id is not null and (
       not exists (select 1 from threads t where t.id = new.thread_id and t.church_id = b.church_id)
       or exists (select 1 from thread_members tm join people p on p.id = tm.person_id
                  where tm.thread_id = new.thread_id and (p.do_not_text or p.exclude_from_care or p.status = 'deceased'))) then
    raise exception 'thread can''t get a batch text (other church, do-not-text, or excluded member)'
      using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger drafts_check before insert or update of batch_id, person_id, thread_id on public.drafts
  for each row execute function public.check_draft();

-- Claude may draft and submit for review. Approving, sending, pausing happen only in the app (§11).
create or replace function public.guard_batch_status() returns trigger
language plpgsql as $$
begin
  if current_via() = 'claude' and new.status not in ('draft','review') then
    raise exception 'only the app can approve or send a batch' using errcode = 'insufficient_privilege';
  end if;
  if tg_op = 'UPDATE' and new.status = 'sending' and old.status <> 'sending' then
    if old.status not in ('review','paused') then
      raise exception 'a batch starts sending from review or paused' using errcode = 'check_violation';
    end if;
    new.send_started_at := coalesce(old.send_started_at, now());
  end if;
  if tg_op = 'UPDATE' and old.status in ('done','cancelled') and new.status <> old.status then
    raise exception 'batch is finished' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger batches_guard before insert or update of status on public.batches
  for each row execute function public.guard_batch_status();

create or replace function public.guard_draft_status() returns trigger
language plpgsql as $$
begin
  if current_via() = 'claude' and (new.status <> 'pending'
       or (tg_op = 'UPDATE' and old.status <> 'pending')) then
    raise exception 'only the app can approve, skip or send drafts' using errcode = 'insufficient_privilege';
  end if;
  -- sending states are set only by claim_next_draft / finish_draft (security definer, app.sending = on)
  if new.status in ('sending','sent','failed','manual','unknown') and coalesce(current_setting('app.sending', true), '') <> 'on' then
    raise exception 'send states are set by the send service only' using errcode = 'insufficient_privilege';
  end if;
  if tg_op = 'UPDATE' and old.status in ('sending','sent','manual','unknown') and coalesce(current_setting('app.sending', true), '') <> 'on' then
    raise exception 'draft already went out' using errcode = 'insufficient_privilege';
  end if;
  return new;
end $$;
create trigger drafts_guard before insert or update on public.drafts
  for each row execute function public.guard_draft_status();


-- ── RLS: batches are admin-only (§6) ───────────────────────────────────────
alter table public.batches enable row level security;
alter table public.drafts enable row level security;
create policy batches_admin on public.batches for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());
create policy drafts_admin on public.drafts for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin())
  with check (church_id = public.my_church_id() and public.is_admin());

create or replace function public.set_batch_church() returns trigger
language plpgsql as $$
begin
  new.church_id := coalesce(new.church_id, public.my_church_id());
  return new;
end $$;
create trigger batches_church before insert on public.batches
  for each row execute function public.set_batch_church();

-- ── Recipients: phones for a draft (solo person, or every textable thread member) ──
create or replace function public.draft_recipients(d public.drafts)
returns table (person_id uuid, phone text, household_id uuid)
language sql stable security definer set search_path = public as $$
  select p.id, p.phone_e164, p.household_id from people p where p.id = d.person_id and p.phone_e164 is not null
  union all
  select p.id, p.phone_e164, p.household_id from thread_members tm join people p on p.id = tm.person_id
  where tm.thread_id = d.thread_id and p.phone_e164 is not null
    and (p.birthdate is null or age_years(p.birthdate) >= 16)
$$;

-- ── Send service ───────────────────────────────────────────────────────────
-- Returns one instruction for the phone's send loop:
--   send    → text body to phones (one phone = send it; more = group thread, pastor sends by hand)
--   wait    → try again in wait_seconds (throttle, or a household member got a text this hour)
--   quiet   → outside 8:00–21:00 church time; batch paused
--   done    → nothing left; batch done
--   stopped → batch isn't sending (paused/cancelled) or isn't yours
create or replace function public.claim_next_draft(p_batch uuid)
returns table (state text, draft_id uuid, body text, phones text[], names text[], wait_seconds int)
language plpgsql security definer set search_path = public as $$
declare
  b record; tz text; local_t time; last_sent timestamptz; d public.drafts; blocked uuid[];
begin
  if current_via() = 'claude' then raise exception 'only the app sends' using errcode = 'insufficient_privilege'; end if;
  select * into b from batches where id = p_batch and church_id = my_church_id() for update;
  if b.id is null or not is_admin() or b.created_by <> auth.uid() or b.status <> 'sending' then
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

-- p_outcome: sent | failed | manual (group thread: the pastor sends it from Messages)
create or replace function public.finish_draft(p_draft uuid, p_outcome text, p_error text default null)
returns void
language plpgsql security definer set search_path = public as $$
declare d public.drafts;
begin
  if current_via() = 'claude' then raise exception 'only the app sends' using errcode = 'insufficient_privilege'; end if;
  if p_outcome not in ('sent','failed','manual') then raise exception 'bad outcome'; end if;
  select x.* into d from drafts x join batches b on b.id = x.batch_id
   where x.id = p_draft and b.church_id = my_church_id() and b.created_by = auth.uid() and x.status = 'sending'
   for update of x;
  if d.id is null then return; end if;
  perform set_config('app.sending', 'on', true);
  update drafts set status = p_outcome, sent_at = now(), error = p_error where id = d.id;
  if p_outcome = 'sent' then
    insert into contact_events (person_id, thread_id, pastor_id, channel, direction, source)
    select r.person_id, d.thread_id, auth.uid(), 'sms', 'out', 'batch_send' from draft_recipients(d) r;
  end if;
end $$;

-- A group-thread draft the pastor sent by hand from Messages.
create or replace function public.mark_manual_sent(p_draft uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare d public.drafts;
begin
  if current_via() = 'claude' then raise exception 'only the app sends' using errcode = 'insufficient_privilege'; end if;
  select x.* into d from drafts x join batches b on b.id = x.batch_id
   where x.id = p_draft and b.church_id = my_church_id() and b.created_by = auth.uid() and x.status in ('manual','unknown')
   for update of x;
  if d.id is null then return; end if;
  perform set_config('app.sending', 'on', true);
  update drafts set status = 'sent', sent_at = now(), error = null where id = d.id;
  insert into contact_events (person_id, thread_id, pastor_id, channel, direction, source)
  select r.person_id, d.thread_id, auth.uid(), 'sms', 'out', 'batch_send' from draft_recipients(d) r;
end $$;

revoke execute on function public.claim_next_draft(uuid), public.finish_draft(uuid, text, text),
  public.mark_manual_sent(uuid), public.draft_recipients(public.drafts) from public, anon;
grant execute on function public.claim_next_draft(uuid), public.finish_draft(uuid, text, text),
  public.mark_manual_sent(uuid), public.draft_recipients(public.drafts) to authenticated;
