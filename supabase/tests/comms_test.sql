-- Freeway Care · step 19 tests: comms rhythm. Run: ops/test-db.sh
\set ON_ERROR_STOP 1
begin;
create function pg_temp.as_user(uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated')::text, true),
         set_config('role', 'authenticated', true)
$$;
create function pg_temp.check(ok bool, msg text) returns void language plpgsql as $$
begin
  if ok is not true then raise exception 'FAIL: %', msg; end if;
  raise notice 'ok  %', msg;
end $$;
create function pg_temp.fails(q text, msg text) returns void language plpgsql as $$
begin
  begin execute q; exception when others then raise notice 'ok  %', msg; return; end;
  raise exception 'FAIL: % (no error)', msg;
end $$;
\set roy    '''00000000-0000-0000-0000-0000000000a1'''
\set elissa '''00000000-0000-0000-0000-0000000000a2'''
\set staff  '''00000000-0000-0000-0000-0000000000a3'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set dave   '''00000000-0000-0000-0000-000000000005'''

select pg_temp.as_user(:roy);
insert into comms_months (month, big_message, series) values (date_trunc('month', current_date + 6)::date, 'Breakthrough Month', 'Breakthrough');
insert into church_events (church_id, source, source_id, title, starts_at, invite_priority)
values ('00000000-0000-0000-0000-00000000c001', 'manual', 'mn', 'Marriage Night', date_trunc('week', current_date) + interval '4 days 19 hours', 3);
select pg_temp.check((select comms_plan_data()->'big_message'->>'message') = 'Breakthrough Month', 'plan data carries the big message');
select pg_temp.check((select comms_plan_data()->>'suggested_priority_event') is not null, 'priority event suggested');
insert into comms_weeks (week_of, big_message_angle, stage_line, email_subject, email_body_md, email_kind)
values (date_trunc('week', current_date)::date, 'Pray bold', 'If you want in, you''ll get a text from me this week.', 'What 40 of you are praying for', 'Body', 'story');
select pg_temp.fails($q$insert into comms_weeks (week_of) values (current_date + 1 - extract(isodow from current_date)::int + 1)$q$, 'week_of must be a Monday');

-- Claude drafts only
select set_config('app.via', 'claude', true);
update comms_weeks set email_body_md = 'Body v2';
select pg_temp.fails($q$update comms_weeks set email_status = 'approved'$q$, 'Claude can''t approve the email');
select set_config('app.via', '', true);
update comms_weeks set email_status = 'sent';
select set_config('app.via', 'claude', true);
select pg_temp.fails($q$update comms_weeks set email_body_md = 'changed'$q$, 'Claude can''t rewrite a sent email');
select set_config('app.via', '', true);

-- Staff read the plan; Elissa can't write it
select pg_temp.as_user(:staff);
select pg_temp.check((select count(*) from comms_weeks) = 1, 'staff see the week''s plan');
update comms_weeks set stage_line = 'x';
select pg_temp.check((select stage_line <> 'x' from comms_weeks), 'staff can''t edit');
select pg_temp.as_user(:elissa);
update comms_weeks set stage_line = 'nope';
select pg_temp.check((select stage_line <> 'nope' from comms_weeks), 'Elissa can''t change the plan (admin writes)');

-- Personal wins
select pg_temp.as_user(:roy);
insert into event_invites (church_id, event_id, person_id, via)
select '00000000-0000-0000-0000-00000000c001', id, :pete, 'pick' from church_events where source_id = 'mn';
select pg_temp.check((select count(*) from broadcast_exclusions((select id from church_events where source_id = 'mn'))) = 1,
  'personally invited people come off the broadcast');
select pg_temp.check((select count(*) from broadcast_exclusions((select id from church_events where source_id = 'mn'), now() + interval '3 days')) = 0,
  'outside 48 hours they stay on');

-- Testimonies only with permission, only what I can read
insert into prayer_requests (person_id, request, status, answered_on, testimony_ok) values (:pete, 'job', 'answered', current_date - 3, true);
insert into prayer_requests (person_id, request, status, answered_on, testimony_ok) values (:dave, 'private one', 'answered', current_date - 3, false);
select pg_temp.check((select count(*) from testimony_candidates()) = 1, 'only testimony-OK answered prayers');
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from testimony_candidates()) = 0, 'Elissa can''t see Roy''s testimony candidates unless shared');

rollback;
