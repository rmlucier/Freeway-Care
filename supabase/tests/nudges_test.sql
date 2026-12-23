-- Freeway Care · step 13 tests: nudges, rest days, Sunday check-in. Run: ops/test-db.sh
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
\set roy   '''00000000-0000-0000-0000-0000000000a1'''
\set frank '''00000000-0000-0000-0000-000000000011'''
\set ollie '''00000000-0000-0000-0000-000000000013'''
\set pete  '''00000000-0000-0000-0000-000000000001'''
\set parker '''00000000-0000-0000-0000-000000000003'''

delete from pastor_rest;
delete from attendance where service_date = current_date;
insert into contact_events (church_id, person_id, pastor_id, channel, direction, source, occurred_at) values
  ('00000000-0000-0000-0000-00000000c001', :frank, :roy, 'sms', 'in', 'notification', now() - interval '21 hours'),
  ('00000000-0000-0000-0000-00000000c001', :ollie, :roy, 'sms', 'in', 'notification', now() - interval '2 hours');
insert into promises (person_id, author_pastor, promise, due_on) values (:pete, :roy, 'send the book', current_date);

select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from my_nudges() where kind = 'waiting' and person_id = :frank::uuid), 'waiting 21h → nudge');
select pg_temp.check(not exists (select 1 from my_nudges() where person_id = :ollie::uuid), 'waiting 2h → no nudge yet');
select pg_temp.check(exists (select 1 from my_nudges() where kind = 'promise' and person_id = :pete::uuid), 'promise due today → nudge');
insert into contact_events (person_id, pastor_id, channel, direction, source) values (:frank, :roy, 'sms', 'out', 'waiting_cleared');
select pg_temp.check(not exists (select 1 from my_nudges() where person_id = :frank::uuid), 'Replied ✓ clears the waiting nudge');

insert into pastor_rest (church_id, pastor_id, weekday) values ('00000000-0000-0000-0000-00000000c001', :roy, extract(dow from church_today())::int);
select pg_temp.check((select count(*) from my_nudges()) = 0, 'rest day: no nudges');
select pg_temp.check((select count(*) from get_today() where section = 'today') = 0, 'rest day: no picks');
delete from pastor_rest;

-- Sunday check-in
select pg_temp.check((select bool_and(mine) and not bool_or(from_checkins) from sunday_checkin_list()), 'no check-ins today → my people');
reset role;
insert into attendance (person_id, service_date, source) values (:pete, current_date, 'pco_checkin'), (:parker, current_date, 'pco_checkin');
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from sunday_checkin_list() where person_id = :pete::uuid and from_checkins), 'checked-in adult listed');
select pg_temp.check((select count(*) from sunday_checkin_list() where mine and not from_checkins) > 0, 'a kid''s check-in doesn''t hide the rest of my people');
insert into contact_events (person_id, pastor_id, channel, direction, source) values (:pete, :roy, 'in_person', 'out', 'manual');
select pg_temp.check((select talked from sunday_checkin_list() where person_id = :pete::uuid), 'tap logs in-person; shows as talked');
select pg_temp.check(not exists (select 1 from care_queue() where person_id = :pete::uuid and priority >= 7), 'talked today → not picked for being overdue');

rollback;
\echo 'ALL NUDGE TESTS PASSED'
