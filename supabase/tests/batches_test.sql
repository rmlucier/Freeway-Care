-- Freeway Care · batch + send-service tests (step 11). Run: ops/test-db.sh
\set ON_ERROR_STOP 1
begin;
create function pg_temp.as_user(uid uuid, via text default '') returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('app.via', via, true),
         set_config('role', 'authenticated', true)
$$;
create function pg_temp.check(ok bool, msg text) returns void language plpgsql as $$
begin
  if ok is not true then raise exception 'FAIL: %', msg; end if;
  raise notice 'ok  %', msg;
end $$;
create function pg_temp.tz_at(local_hour int) returns text language sql as $$
  -- an Etc/GMT zone where it is now local_hour o'clock (Etc/GMT-N = UTC+N)
  select case when o >= 0 then 'Etc/GMT-' || o else 'Etc/GMT+' || -o end
  from (select ((local_hour - extract(hour from now() at time zone 'UTC')::int + 36) % 24) - 12 as o) x
$$;
\set roy    '''00000000-0000-0000-0000-0000000000a1'''
\set elissa '''00000000-0000-0000-0000-0000000000a2'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set parker '''00000000-0000-0000-0000-000000000003'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set tina   '''00000000-0000-0000-0000-000000000007'''
\set frank  '''00000000-0000-0000-0000-000000000011'''
\set couple '''00000000-0000-0000-0000-0000000000f2'''

-- send-time tests need daytime at the church
update churches set timezone = pg_temp.tz_at(12);

-- ── Claude drafts, can't approve or send ─────────────────────────────────
select pg_temp.as_user(:roy, 'claude');
insert into batches (id, name, occasion) values ('00000000-0000-0000-0000-00000000bb01', 'Christmas Eve', 'christmas_eve');
insert into drafts (batch_id, person_id, body, sort_order) values
  ('00000000-0000-0000-0000-00000000bb01', :pete, 'hey man you coming christmas eve?', 1),
  ('00000000-0000-0000-0000-00000000bb01', :tina, 'save you a seat thursday night?', 2),
  ('00000000-0000-0000-0000-00000000bb01', :frank, 'christmas eve at 5, would love to see you', 3);
insert into drafts (batch_id, thread_id, body, sort_order) values
  ('00000000-0000-0000-0000-00000000bb01', :couple, 'you two coming thursday?', 4);
select pg_temp.check((select count(*) from drafts where batch_id = '00000000-0000-0000-0000-00000000bb01') = 4, 'Claude can add drafts');
update batches set status = 'review' where id = '00000000-0000-0000-0000-00000000bb01';
select pg_temp.check(true, 'Claude can submit a batch for review');
savepoint s1;
do $$ begin
  update batches set status = 'sending' where id = '00000000-0000-0000-0000-00000000bb01';
  raise exception 'FAIL: Claude started a send';
exception when insufficient_privilege then raise notice 'ok  Claude cannot start sending';
end $$;
do $$ begin
  update drafts set status = 'approved' where batch_id = '00000000-0000-0000-0000-00000000bb01';
  raise exception 'FAIL: Claude approved drafts';
exception when insufficient_privilege then raise notice 'ok  Claude cannot approve drafts';
end $$;
do $$ begin
  perform claim_next_draft('00000000-0000-0000-0000-00000000bb01');
  raise exception 'FAIL: Claude claimed a draft';
exception when insufficient_privilege then raise notice 'ok  Claude cannot run the send service';
end $$;

-- ── Recipient rules ──────────────────────────────────────────────────────
do $$ begin
  insert into drafts (batch_id, person_id, body) values ('00000000-0000-0000-0000-00000000bb01', '00000000-0000-0000-0000-000000000003', 'hey');
  raise exception 'FAIL: solo draft to a 16-year-old accepted';
exception when check_violation then raise notice 'ok  minors never get a solo batch text';
end $$;
reset role;
update people set do_not_text = true where id = :dave;
select pg_temp.as_user(:roy);
do $$ begin
  insert into drafts (batch_id, person_id, body) values ('00000000-0000-0000-0000-00000000bb01', '00000000-0000-0000-0000-000000000005', 'hey');
  raise exception 'FAIL: do-not-text accepted';
exception when check_violation then raise notice 'ok  do-not-text people are refused';
end $$;

-- ── Admin only ───────────────────────────────────────────────────────────
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from batches) = 0, 'non-admin pastor sees no batches');
select pg_temp.check((select count(*) from drafts) = 0, 'non-admin pastor sees no drafts');

-- ── App: approve, send, throttle, once-only ──────────────────────────────
select pg_temp.as_user(:roy);
update drafts set status = 'approved' where batch_id = '00000000-0000-0000-0000-00000000bb01' and person_id <> :tina::uuid or thread_id is not null;
update drafts set status = 'skipped' where person_id = :tina::uuid;
do $$ begin
  update drafts set status = 'sent' where person_id = '00000000-0000-0000-0000-000000000001';
  raise exception 'FAIL: app marked a draft sent directly';
exception when insufficient_privilege then raise notice 'ok  only the send service sets sent';
end $$;
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb01')) = 'stopped', 'not sending until the pastor presses Send');
update batches set status = 'sending' where id = '00000000-0000-0000-0000-00000000bb01';

create temp table c1 as select * from claim_next_draft('00000000-0000-0000-0000-00000000bb01');
select pg_temp.check((select state from c1) = 'send' and (select phones from c1) = array['+15550100001'], 'first claim: Pete, one phone');
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb01')) = 'wait', 'no second claim while one is in flight');
select finish_draft((select draft_id from c1), 'sent');
select pg_temp.check((select status from drafts where id = (select draft_id from c1)) = 'sent', 'draft marked sent');
select pg_temp.check(exists (select 1 from contact_events where person_id = :pete::uuid and source = 'batch_send'), 'send is logged as a contact');
select finish_draft((select draft_id from c1), 'sent');
select pg_temp.check((select count(*) from contact_events where person_id = :pete::uuid and source = 'batch_send') = 1, 'finishing twice logs once');
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb01')) = 'wait', 'throttled: under 25s since last send');

-- past the throttle, inside the hour
reset role;
update drafts set sent_at = now() - interval '40 seconds' where id = (select draft_id from c1);
select pg_temp.as_user(:roy);
create temp table c2 as select * from claim_next_draft('00000000-0000-0000-0000-00000000bb01');
select pg_temp.check((select names from c2) = array['Frank Fixture'], 'next approved draft in order: Frank');
select finish_draft((select draft_id from c2), 'sent');
reset role;
update drafts set sent_at = now() - interval '40 seconds' where id = (select draft_id from c2);
select pg_temp.as_user(:roy);
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb01')) = 'wait',
  'Pete & Paula thread waits: Pete''s household got a text this hour');
reset role;
update drafts set sent_at = now() - interval '2 hours' where status = 'sent';
select pg_temp.as_user(:roy);
create temp table c3 as select * from claim_next_draft('00000000-0000-0000-0000-00000000bb01');
select pg_temp.check(cardinality((select phones from c3)) = 2, 'couple thread returns both phones');
select finish_draft((select draft_id from c3), 'manual');
select mark_manual_sent((select draft_id from c3));
select pg_temp.check((select status from drafts where id = (select draft_id from c3)) = 'sent', 'manual group text confirmed as sent');
reset role;
update drafts set sent_at = now() - interval '2 hours' where batch_id = '00000000-0000-0000-0000-00000000bb01';
select pg_temp.as_user(:roy);
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb01')) = 'done', 'done when nothing approved is left');
select pg_temp.check((select status from batches where id = '00000000-0000-0000-0000-00000000bb01') = 'done', 'batch marked done');
do $$ begin
  update batches set status = 'sending' where id = '00000000-0000-0000-0000-00000000bb01';
  raise exception 'FAIL: finished batch restarted';
exception when check_violation then raise notice 'ok  a finished batch cannot restart';
end $$;

-- ── Kill mid-send: never re-sent ─────────────────────────────────────────
insert into batches (id, name, status) values ('00000000-0000-0000-0000-00000000bb02', 'Easter', 'review');
insert into drafts (batch_id, person_id, body, status) values ('00000000-0000-0000-0000-00000000bb02', :frank, 'easter sunday?', 'approved');
update batches set status = 'sending' where id = '00000000-0000-0000-0000-00000000bb02';
create temp table k1 as select * from claim_next_draft('00000000-0000-0000-0000-00000000bb02');
reset role;
update drafts set claimed_at = now() - interval '10 minutes' where id = (select draft_id from k1);
select pg_temp.as_user(:roy);
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb02')) = 'done', 'after a crash the claimed draft is not handed out again');
select pg_temp.check((select status from drafts where id = (select draft_id from k1)) = 'unknown', 'crashed draft flagged unknown');

-- ── Quiet hours ──────────────────────────────────────────────────────────
reset role;
update churches set timezone = pg_temp.tz_at(2);
insert into batches (id, church_id, name, status, created_by) values ('00000000-0000-0000-0000-00000000bb03', '00000000-0000-0000-0000-00000000c001', 'Late', 'review', :roy);
insert into drafts (batch_id, person_id, body, status) values ('00000000-0000-0000-0000-00000000bb03', :tina, 'hi', 'approved');
update batches set status = 'sending' where id = '00000000-0000-0000-0000-00000000bb03';
select pg_temp.as_user(:roy);
select pg_temp.check((select state from claim_next_draft('00000000-0000-0000-0000-00000000bb03')) = 'quiet', 'no sends at 2am church time');
select pg_temp.check((select status from batches where id = '00000000-0000-0000-0000-00000000bb03') = 'paused', 'quiet hours pause the batch');

-- ── Max 80 ───────────────────────────────────────────────────────────────
reset role;
do $$ begin
  insert into batches (id, church_id, name, created_by) values ('00000000-0000-0000-0000-00000000bb04', '00000000-0000-0000-0000-00000000c001', 'Big', '00000000-0000-0000-0000-0000000000a1');
  insert into threads (church_id, kind, label) select '00000000-0000-0000-0000-00000000c001', 'solo', 't' || g from generate_series(1, 81) g;
  insert into drafts (batch_id, thread_id, body)
    select '00000000-0000-0000-0000-00000000bb04', id, 'hi' from threads where label ~ '^t[0-9]+$';
  raise exception 'FAIL: 81 drafts accepted';
exception when check_violation then raise notice 'ok  max 80 drafts per batch';
end $$;

rollback;
\echo 'ALL BATCH TESTS PASSED'
