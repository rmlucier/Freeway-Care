-- Freeway Care · step 20: pushes (SPEC §10b). A season with one ask of every person, turned into personal
-- conversations, tracked per person, and filed back into their profile. Also the one-week sermon next step.
-- Money topics: never amounts, never whether someone gave; generosity commitments carry no text by default.

create table public.pushes (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  name text not null,
  slug text not null check (slug ~ '^[a-z0-9-]{3,40}$'),
  starts_on date not null, ends_on date not null,
  audience text[] not null default array['adults'] check (audience <@ array['adults','teens','attended','close_regular']),
  ask text not null,
  kind text not null default 'season' check (kind in ('season','sermon_step')),
  response_kind text not null check (response_kind in ('assessment','prayer','commitment','signup','reflection')),
  response_url text,                         -- outside assessment/form, optional
  form jsonb not null default '[]',           -- built-in page questions: [{id, type: text|choice|scale|prayer, label, options?}]
  sermon_series text,
  money_topic bool not null default false,
  followup_rule jsonb not null default '{"after_response_days":3,"then_every_days":7,"after_close_every_days":30}',
  status text not null default 'planning' check (status in ('planning','live','closing','closed')),
  priority int not null default 0,
  created_by uuid not null default auth.uid() references public.pastors(id),
  created_at timestamptz not null default now(),
  unique (church_id, slug),
  check (ends_on >= starts_on)
);

create table public.push_participation (
  push_id uuid not null references public.pushes(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  church_id uuid not null references public.churches(id),
  pastor_id uuid references public.pastors(id) on delete set null,
  status text not null default 'not_asked'
    check (status in ('not_asked','asked','responded','followed_up','completed','declined')),
  asked_at timestamptz, responded_at timestamptz, completed_at timestamptz,
  last_mention_at timestamptz, last_followup_at timestamptz,
  response_ref uuid,
  link_code text not null unique default translate(encode(gen_random_bytes(12), 'base64'), '+/=', 'xyz'),
  primary key (push_id, person_id)
);
create index on public.push_participation (person_id);

create table public.assessment_results (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  person_id uuid not null references public.people(id) on delete cascade,
  push_id uuid references public.pushes(id) on delete set null,
  taken_on date not null default current_date,
  scores jsonb not null default '{}',
  summary text,
  suggested_path_stage text check (suggested_path_stage in ('guest','connect','cultivate','contribute','lead')),
  suggested_next_step text,
  created_at timestamptz not null default now()
);
create index on public.assessment_results (person_id);
create trigger assessment_results_church before insert on public.assessment_results
  for each row execute function public.set_church_from_person();

-- Answers from the built-in page that aren't sensitive (choices, scales, signups). Prayer and reflection
-- text never lands here: it goes to prayer_requests / private_notes, author-only and audited.
create table public.push_responses (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  push_id uuid not null references public.pushes(id) on delete cascade,
  person_id uuid not null references public.people(id) on delete cascade,
  answers jsonb not null default '{}',
  created_at timestamptz not null default now()
);

alter table public.prayer_requests add constraint prayer_requests_push_fk foreign key (push_id) references public.pushes(id) on delete set null;
alter table public.commitments add constraint commitments_push_fk foreign key (push_id) references public.pushes(id) on delete set null;
alter table public.comms_months add constraint comms_months_push_fk foreign key (push_id) references public.pushes(id) on delete set null;

create trigger pushes_church before insert on public.pushes for each row execute function public.set_comms_church();

alter table public.pushes enable row level security;
alter table public.push_participation enable row level security;
alter table public.assessment_results enable row level security;
alter table public.push_responses enable row level security;
create policy pushes_read on public.pushes for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy pushes_admin on public.pushes for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin()) with check (church_id = public.my_church_id() and public.is_admin());
create policy pp_read on public.push_participation for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
create policy pp_update on public.push_participation for update to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral()) with check (church_id = public.my_church_id());
create policy ar_rw on public.assessment_results for all to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral()) with check (church_id = public.my_church_id() and public.is_pastoral());
create policy presp_read on public.push_responses for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastoral());
-- The link code is a bearer secret: never readable by clients; only the definer functions use it.
revoke select (link_code) on public.push_participation from authenticated, anon;
revoke select on public.push_participation from authenticated;
grant select (push_id, person_id, church_id, pastor_id, status, asked_at, responded_at, completed_at, last_mention_at,
              last_followup_at, response_ref) on public.push_participation to authenticated;

-- ── Audience ────────────────────────────────────────────────────────────────
create or replace function public.push_audience(p_push uuid)
returns table (person_id uuid, pastor_id uuid, teen bool)
language sql stable security definer set search_path = public as $$
  select p.id, coalesce(p.assigned_pastor, x.created_by),
         p.birthdate is not null and age_years(p.birthdate) < 18
  from pushes x join people p on p.church_id = x.church_id
  where x.id = p_push and in_care_pool(p) and not p.needs_care and not p.do_not_text
    and (case when p.birthdate is not null and age_years(p.birthdate) < 18
              then 'teens' = any(x.audience) and age_years(p.birthdate) >= 16
              else true end)
    and (not 'attended' = any(x.audience)
         or exists (select 1 from attendance a where a.person_id = p.id and a.service_date >= x.starts_on - 1 and a.service_date <= x.starts_on))
    and (not (x.money_topic or 'close_regular' = any(x.audience)) or p.closeness in ('close','regular'))
$$;

-- ── Lifecycle ───────────────────────────────────────────────────────────────
create or replace function public.launch_push(p_push uuid, p_allow_overlap bool default false)
returns table (batch_id uuid, audience int, teens int)
language plpgsql security definer set search_path = public as $$
#variable_conflict use_column
declare x pushes; b uuid; n int; t int;
begin
  select * into x from pushes where id = p_push and church_id = my_church_id();
  if x.id is null or not is_admin() then raise exception 'admin only' using errcode = 'insufficient_privilege'; end if;
  if x.status <> 'planning' then raise exception 'push is already %', x.status using errcode = 'check_violation'; end if;
  if x.kind = 'season' and not p_allow_overlap and exists (select 1 from pushes o where o.church_id = x.church_id and o.id <> x.id
        and o.kind = 'season' and o.status in ('live','closing')) then
    raise exception 'another push is live; one at a time (or allow overlap if audiences don''t overlap)' using errcode = 'check_violation';
  end if;
  insert into push_participation (push_id, person_id, church_id, pastor_id)
  select p_push, a.person_id, x.church_id, a.pastor_id from push_audience(p_push) a
  on conflict do nothing;
  update pushes set status = 'live' where id = p_push;
  insert into batches (church_id, name, occasion, created_by)
  values (x.church_id, x.name || ' launch', 'push:' || p_push, auth.uid()) returning id into b;
  select count(*), count(*) filter (where a.teen) into n, t from push_audience(p_push) a;
  return query select b, n, t;
end $$;

-- A sent draft in a 'push:<id>' batch marks the person asked.
create or replace function public.push_asked_from_draft() returns trigger
language plpgsql security definer set search_path = public as $$
declare b batches; pid uuid;
begin
  if new.status not in ('sent','manual') or old.status = new.status then return new; end if;
  select * into b from batches where id = new.batch_id;
  if b.occasion is null or b.occasion not like 'push:%' then return new; end if;
  begin pid := substr(b.occasion, 6)::uuid; exception when others then return new; end;
  update push_participation pp set status = 'asked', asked_at = coalesce(asked_at, now()), last_mention_at = now()
  where pp.push_id = pid and pp.status = 'not_asked'
    and pp.person_id in (select new.person_id where new.person_id is not null
                         union select tm.person_id from thread_members tm where tm.thread_id = new.thread_id);
  return new;
end $$;
create trigger drafts_push_asked after update of status on public.drafts
  for each row execute function public.push_asked_from_draft();

-- Personal response link for a person (the code is the only key; no login).
-- Where the static response page (web/push/index.html) is hosted, e.g. https://care.freeway.church/push/
alter table public.churches add column if not exists push_page_url text check (push_page_url ~ '^https://');

create or replace function public.push_link(p_push uuid, p_person uuid) returns text
language sql stable security definer set search_path = public as $$
  select c.push_page_url || '?c=' || pp.link_code from push_participation pp join churches c on c.id = pp.church_id
  where pp.push_id = p_push and pp.person_id = p_person and pp.church_id = my_church_id() and is_pastoral()
$$;

-- ── Responses ───────────────────────────────────────────────────────────────
-- Built-in page (called by the push Edge Function as the service role, with the link code).
create or replace function public.push_page(p_code text)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('push', x.name, 'ask', x.ask, 'form', x.form, 'response_kind', x.response_kind,
                            'first_name', coalesce(p.nickname, p.first_name), 'open', x.status in ('live','closing'),
                            'responded', pp.status not in ('not_asked','asked'))
  from push_participation pp join pushes x on x.id = pp.push_id join people p on p.id = pp.person_id
  where pp.link_code = p_code
$$;

create or replace function public.push_page_submit(p_code text, p_answers jsonb)
returns text language plpgsql security definer set search_path = public as $$
declare pp push_participation; x pushes; q jsonb; v text; author uuid; ref uuid; clean jsonb := '{}';
begin
  select * into pp from push_participation where link_code = p_code;
  if pp.push_id is null then return 'not_found'; end if;
  select * into x from pushes where id = pp.push_id;
  if x.status not in ('live','closing') then return 'closed'; end if;
  author := coalesce(pp.pastor_id, x.created_by);
  perform set_config('app.via', 'system', true);
  for q in select * from jsonb_array_elements(x.form) loop
    v := left(trim(p_answers->>(q->>'id')), 2000);
    if v is null or v = '' then continue; end if;
    if q->>'type' = 'prayer' then
      insert into prayer_requests (church_id, person_id, author_pastor, request, cadence, check_back_on, push_id)
      values (x.church_id, pp.person_id, author, v, 'weekly', current_date + 7, x.id) returning id into ref;
    elsif q->>'type' = 'text' and x.response_kind in ('reflection','commitment') then
      if x.money_topic then
        insert into commitments (church_id, person_id, author_pastor, push_id, kind, description, check_back_on)
        values (x.church_id, pp.person_id, author, x.id, 'generosity', null, current_date + 14) returning id into ref;
      elsif x.response_kind = 'commitment' then
        insert into commitments (church_id, person_id, author_pastor, push_id, kind, description, check_back_on)
        values (x.church_id, pp.person_id, author, x.id, 'next_step', v, current_date + 14) returning id into ref;
      else
        insert into private_notes (church_id, person_id, author_pastor, body)
        values (x.church_id, pp.person_id, author, x.name || ': ' || v) returning id into ref;
      end if;
    else
      clean := clean || jsonb_build_object(q->>'id', v);    -- choice / scale / short non-sensitive answers
    end if;
  end loop;
  if clean <> '{}' then
    insert into push_responses (church_id, push_id, person_id, answers) values (x.church_id, x.id, pp.person_id, clean);
  end if;
  update push_participation set status = case when status in ('not_asked','asked') then 'responded' else status end,
         responded_at = coalesce(responded_at, now()), response_ref = coalesce(ref, response_ref)
  where push_id = pp.push_id and person_id = pp.person_id;
  return 'ok';
end $$;
revoke execute on function public.push_page(text), public.push_page_submit(text, jsonb) from public, anon, authenticated;

-- Mark responded from Claude / the app after filing a reply by hand.
create or replace function public.mark_push_response(p_push uuid, p_person uuid, p_ref uuid default null, p_status text default 'responded')
returns void language plpgsql security definer set search_path = public as $$
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  if p_status not in ('responded','followed_up','completed','declined') then raise exception 'bad status'; end if;
  update push_participation set status = p_status,
    responded_at = case when p_status = 'responded' then coalesce(responded_at, now()) else responded_at end,
    completed_at = case when p_status = 'completed' then now() else completed_at end,
    last_followup_at = case when p_status = 'followed_up' then now() else last_followup_at end,
    response_ref = coalesce(p_ref, response_ref)
  where push_id = p_push and person_id = p_person and church_id = my_church_id();
  if not found then
    insert into push_participation (push_id, person_id, church_id, pastor_id, status, responded_at, response_ref)
    select p_push, p_person, my_church_id(), auth.uid(), p_status, now(), p_ref
    where exists (select 1 from pushes where id = p_push and church_id = my_church_id());
  end if;
end $$;

-- ── Daily picks: push angle (≤1 of 3 picks, ≤1 mention a week incl. event invites, never needs_care) ──
create or replace function public.push_pick_candidates(p_limit int default 5)
returns table (person_id uuid, name text, push text, ask text, days_since_asked int)
language sql stable security definer set search_path = public as $$
  select p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), x.name, x.ask,
         (current_date - pp.asked_at::date)
  from push_participation pp join pushes x on x.id = pp.push_id join people p on p.id = pp.person_id
  where is_pastoral() and pp.church_id = my_church_id() and x.status = 'live'
    and pp.status = 'asked' and pp.pastor_id = auth.uid() and not p.needs_care
    and coalesce(pp.last_mention_at, 'epoch') < now() - interval '7 days'
    and not exists (select 1 from event_invites i where i.person_id = p.id and i.invited_at > now() - interval '7 days')
    and not exists (select 1 from push_participation o where o.person_id = p.id and o.last_mention_at > now() - interval '7 days')
  order by x.priority desc, pp.asked_at
  limit p_limit
$$;

create or replace function public.mark_push_mention(p_push uuid, p_person uuid) returns void
language sql security definer set search_path = public as $$
  update push_participation set last_mention_at = now()
  where push_id = p_push and person_id = p_person and church_id = my_church_id() and is_pastoral()
$$;

-- Follow-ups due by the push's rule (mine).
create or replace function public.push_followups()
returns table (push_id uuid, push text, person_id uuid, name text, status text, responded_at timestamptz, why text)
language sql stable security definer set search_path = public as $$
  select x.id, x.name, p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), pp.status, pp.responded_at,
         case when pp.last_followup_at is null then 'first follow-up after their response' else 'regular check-in' end
  from push_participation pp join pushes x on x.id = pp.push_id join people p on p.id = pp.person_id
  where is_pastoral() and pp.church_id = my_church_id() and pp.pastor_id = auth.uid()
    and pp.status in ('responded','followed_up')
    and (case
      when pp.last_followup_at is null then pp.responded_at < now() - make_interval(days => coalesce((x.followup_rule->>'after_response_days')::int, 3))
      when x.status in ('live','closing') then pp.last_followup_at < now() - make_interval(days => coalesce((x.followup_rule->>'then_every_days')::int, 7))
      else x.response_kind = 'prayer' and pp.last_followup_at < now() - make_interval(days => coalesce((x.followup_rule->>'after_close_every_days')::int, 30))
    end)
  order by pp.responded_at
$$;

-- ── Status and close-out ────────────────────────────────────────────────────
create or replace function public.push_status(p_push uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('push', x.name, 'status', x.status, 'ask', x.ask,
    'by_status', (select jsonb_object_agg(s, n) from (select pp.status s, count(*) n from push_participation pp where pp.push_id = x.id group by 1) t),
    'mine', (select coalesce(jsonb_agg(jsonb_build_object('name', concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name),
                    'status', pp.status, 'closeness', p.closeness) order by pp.status, p.first_name), '[]')
             from push_participation pp join people p on p.id = pp.person_id where pp.push_id = x.id and pp.pastor_id = auth.uid()))
  from pushes x where x.id = p_push and x.church_id = my_church_id() and is_pastoral()
$$;

create or replace function public.push_summary(p_push uuid)
returns jsonb language sql volatile security definer set search_path = public as $$
  select jsonb_build_object('push', x.name, 'dates', format('%s to %s', x.starts_on, x.ends_on),
    'participation', (select jsonb_object_agg(s, n) from (select pp.status s, count(*) n from push_participation pp where pp.push_id = x.id group by 1) t),
    'prayers', (select jsonb_build_object('filed', count(*), 'answered', count(*) filter (where status = 'answered'))
                from prayer_requests where push_id = x.id),
    'commitments', (select count(*) from commitments where push_id = x.id),
    'assessments', (select count(*) from assessment_results where push_id = x.id),
    'testimony_candidates', (select coalesce(jsonb_agg(jsonb_build_object('name', t.name, 'how_god_provided', t.how_god_provided)), '[]')
                             from testimony_candidates(x.starts_on, current_date) t
                             where t.prayer_id in (select id from prayer_requests where push_id = x.id)),
    'never_responded_mine', (select coalesce(jsonb_agg(concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name) order by p.first_name), '[]')
                             from push_participation pp join people p on p.id = pp.person_id
                             where pp.push_id = x.id and pp.pastor_id = auth.uid() and pp.status in ('not_asked','asked')))
  from pushes x where x.id = p_push and x.church_id = my_church_id() and is_pastoral()
$$;

-- Sermon next step: a one-week push to the people who were there, from the Sunday check-in.
create or replace function public.create_sermon_step(p_step text, p_money bool default false, p_sunday date default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; sun date := coalesce(p_sunday, current_date - extract(dow from current_date)::int);
begin
  if not is_pastoral() then raise exception 'pastors only' using errcode = 'insufficient_privilege'; end if;
  insert into pushes (church_id, name, slug, starts_on, ends_on, audience, ask, kind, response_kind, money_topic, form,
                      followup_rule, created_by)
  values (my_church_id(), 'Next step: ' || left(p_step, 60), 'step-' || to_char(sun, 'YYYYMMDD'), sun, sun + 7,
          array['adults','attended'] || case when p_money then array['close_regular'] else '{}'::text[] end,
          p_step, 'sermon_step', 'commitment', p_money,
          jsonb_build_array(jsonb_build_object('id', 'step', 'type', 'text', 'label', 'What step did you land on?')),
          '{"after_response_days":14,"then_every_days":21}', auth.uid())
  on conflict (church_id, slug) do update set ask = excluded.ask, money_topic = excluded.money_topic, name = excluded.name
  returning pushes.id into v_id;
  insert into push_participation (push_id, person_id, church_id, pastor_id)
  select v_id, a.person_id, my_church_id(), a.pastor_id from push_audience(v_id) a on conflict do nothing;
  update pushes set status = 'live' where pushes.id = v_id and status = 'planning';
  return v_id;
end $$;

revoke execute on function public.push_audience(uuid), public.launch_push(uuid, bool), public.push_link(uuid, uuid),
  public.mark_push_response(uuid, uuid, uuid, text), public.push_pick_candidates(int), public.mark_push_mention(uuid, uuid),
  public.push_followups(), public.push_status(uuid), public.push_summary(uuid), public.create_sermon_step(text, bool, date) from public, anon;
grant execute on function public.push_audience(uuid), public.launch_push(uuid, bool), public.push_link(uuid, uuid),
  public.mark_push_response(uuid, uuid, uuid, text), public.push_pick_candidates(int), public.mark_push_mention(uuid, uuid),
  public.push_followups(), public.push_status(uuid), public.push_summary(uuid), public.create_sermon_step(text, bool, date) to authenticated;
