-- Freeway Care · step 19: whole-church communication rhythm (SPEC §10c)
-- One big message a month. Monday plan, Tuesday email draft, Saturday stage line.
-- The app drafts; Roy sends the email from PCO People. Personal invites win over broadcasts.

create table public.comms_months (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  month date not null check (extract(day from month) = 1),
  big_message text not null check (length(big_message) between 3 and 300),
  push_id uuid,                                   -- FK added with pushes (step 20)
  series text,
  updated_at timestamptz not null default now(),
  unique (church_id, month)
);

create table public.comms_weeks (
  id uuid primary key default gen_random_uuid(),
  church_id uuid not null references public.churches(id),
  week_of date not null check (extract(isodow from week_of) = 1),   -- Monday
  big_message_angle text,
  stage_line text check (length(stage_line) <= 300),
  email_theme text,
  email_subject text check (length(email_subject) <= 120),
  email_body_md text,
  email_kind text check (email_kind in ('story','event','mixed')),
  email_status text not null default 'draft' check (email_status in ('draft','approved','sent')),
  broadcast_text text check (length(broadcast_text) <= 320),
  broadcast_at timestamptz,
  priority_event_id uuid references public.church_events(id) on delete set null,
  notes text,
  -- From PCO, entered monthly: Claude compares story-led vs event-led weeks.
  email_recipients int, email_opens int, email_clicks int,
  updated_at timestamptz not null default now(),
  unique (church_id, week_of)
);
create trigger comms_months_touch before update on public.comms_months for each row execute function public.touch_updated_at();
create trigger comms_weeks_touch before update on public.comms_weeks for each row execute function public.touch_updated_at();

create or replace function public.set_comms_church() returns trigger language plpgsql as $$
begin new.church_id := coalesce(new.church_id, public.my_church_id()); return new; end $$;
create trigger comms_months_church before insert on public.comms_months for each row execute function public.set_comms_church();
create trigger comms_weeks_church before insert on public.comms_weeks for each row execute function public.set_comms_church();

-- Claude drafts; only Roy (in the app) marks the email approved or sent.
create or replace function public.guard_comms_status() returns trigger language plpgsql as $$
begin
  if current_via() = 'claude' and new.email_status <> 'draft'
     and (tg_op = 'INSERT' or new.email_status is distinct from old.email_status) then
    raise exception 'only the pastor approves or sends the email' using errcode = 'insufficient_privilege';
  end if;
  if tg_op = 'UPDATE' and current_via() = 'claude' and old.email_status = 'sent'
     and (new.email_body_md is distinct from old.email_body_md or new.email_subject is distinct from old.email_subject) then
    raise exception 'this email already went out' using errcode = 'check_violation';
  end if;
  return new;
end $$;
create trigger comms_weeks_guard before insert or update on public.comms_weeks for each row execute function public.guard_comms_status();

-- Pastors and staff read (the Wednesday staff meeting says the same one thing). Admin writes.
alter table public.comms_months enable row level security;
alter table public.comms_weeks enable row level security;
create policy cm_read on public.comms_months for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy cm_admin on public.comms_months for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin()) with check (church_id = public.my_church_id() and public.is_admin());
create policy cw_read on public.comms_weeks for select to authenticated
  using (church_id = public.my_church_id() and public.is_pastor_or_staff());
create policy cw_admin on public.comms_weeks for all to authenticated
  using (church_id = public.my_church_id() and public.is_admin()) with check (church_id = public.my_church_id() and public.is_admin());

-- ── What Claude needs to plan a week ────────────────────────────────────────
create or replace function public.comms_plan_data(p_week date default null)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  ch uuid := my_church_id();
  wk date := date_trunc('week', coalesce(p_week, current_date))::date;
  tz text;
begin
  if not is_pastoral() then return null; end if;
  select timezone into tz from churches where id = ch;
  return jsonb_build_object(
    'week_of', wk, 'sunday', wk + 6,
    'big_message', (select jsonb_build_object('message', big_message, 'series', series, 'push_id', push_id)
                    from comms_months where church_id = ch and month = date_trunc('month', wk + 6)::date),
    'weeks_into_big_message', (wk + 6 - date_trunc('month', wk + 6)::date) / 7 + 1,
    'events_next_14_days', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'title', e.title,
          'when', to_char(e.starts_at at time zone tz, 'Dy Mon FMDD FMHH12:MIam'), 'invite_priority', e.invite_priority,
          'audience', e.audience, 'signup_url', e.signup_url) order by e.invite_priority desc, e.starts_at)
        from church_events e where e.church_id = ch and not e.cancelled
          and e.starts_at >= wk and e.starts_at < wk + 14), '[]'),
    'suggested_priority_event', (select e.id from church_events e where e.church_id = ch and not e.cancelled
          and e.starts_at >= wk and e.starts_at < wk + 14 and e.invite_priority >= 2
          order by e.invite_priority desc, e.starts_at limit 1),
    'last_weeks', coalesce((select jsonb_agg(jsonb_build_object('week_of', w.week_of, 'subject', w.email_subject, 'kind', w.email_kind,
          'stage_line', w.stage_line, 'open_rate', round(w.email_opens::numeric / nullif(w.email_recipients, 0), 2),
          'click_rate', round(w.email_clicks::numeric / nullif(w.email_recipients, 0), 3)) order by w.week_of desc)
        from comms_weeks w where w.church_id = ch and w.week_of < wk and w.week_of >= wk - 28), '[]'),
    'story_vs_event', (select jsonb_build_object(
          'story_led_open_rate', round(avg(w.email_opens::numeric / nullif(w.email_recipients, 0)) filter (where w.email_kind = 'story'), 2),
          'event_led_open_rate', round(avg(w.email_opens::numeric / nullif(w.email_recipients, 0)) filter (where w.email_kind = 'event'), 2),
          'weeks_measured', count(*) filter (where w.email_opens is not null))
        from comms_weeks w where w.church_id = ch and w.week_of >= wk - 120),
    'this_month_counts', (select jsonb_build_object(
          'baptisms', count(*) filter (where l.event_type = 'baptism'),
          'salvations', count(*) filter (where l.event_type = 'salvation'),
          'joined_groups', count(*) filter (where l.event_type = 'joined_group'),
          'started_serving', count(*) filter (where l.event_type = 'started_serving'))
        from life_events l where l.church_id = ch and l.event_date >= date_trunc('month', wk + 6)::date),
    'prayers_answered_last_30_days', (select count(*) from prayer_requests where church_id = ch and answered_on > current_date - 30)
  );
end $$;

-- Shareable stories: answered prayers marked testimony-OK that I can read (audited through read_prayer_requests).
create or replace function public.testimony_candidates(p_from date default null, p_to date default null)
returns table (prayer_id uuid, person_id uuid, name text, request text, how_god_provided text, answered_on date)
language sql volatile security definer set search_path = public as $$
  select r.id, r.person_id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), r.request, r.how_god_provided, r.answered_on
  from read_prayer_requests() r join people p on p.id = r.person_id
  where r.testimony_ok and r.status = 'answered'
    and r.answered_on >= coalesce(p_from, current_date - 60) and r.answered_on <= coalesce(p_to, current_date)
  order by r.answered_on desc
$$;

-- ── Personal wins: who to take off a church broadcast about an event ──────────
-- Anyone personally invited (or with a personal draft queued/sent) within 48h of the broadcast.
create or replace function public.broadcast_exclusions(p_event uuid, p_at timestamptz default now())
returns table (person_id uuid, name text, phone text, why text)
language sql stable security definer set search_path = public as $$
  select distinct on (p.id) p.id, concat_ws(' ', coalesce(p.nickname, p.first_name), p.last_name), p.phone_e164, x.why
  from (
    select i.person_id, 'personal invite ' || to_char(i.invited_at, 'Dy FMHH12am') as why
    from event_invites i where i.event_id = p_event and i.invited_at between p_at - interval '48 hours' and p_at + interval '48 hours'
    union all
    select r.person_id, 'personal text in batch'
    from batches b join drafts d on d.batch_id = b.id cross join lateral draft_recipients(d) r
    where b.occasion = 'event:' || p_event and d.status in ('approved','sending','sent')
      and coalesce(d.sent_at, now()) between p_at - interval '48 hours' and p_at + interval '48 hours'
  ) x join people p on p.id = x.person_id
  where is_pastoral() and p.church_id = my_church_id() and p.phone_e164 is not null
  order by p.id
$$;

revoke execute on function public.comms_plan_data(date), public.testimony_candidates(date, date), public.broadcast_exclusions(uuid, timestamptz) from public, anon;
grant execute on function public.comms_plan_data(date), public.testimony_candidates(date, date), public.broadcast_exclusions(uuid, timestamptz) to authenticated;
