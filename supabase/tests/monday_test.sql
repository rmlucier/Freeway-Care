-- Freeway Care · Monday shows everyone, rough ages. Run: ops/test-db.sh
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
\set roy    '''00000000-0000-0000-0000-0000000000a1'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set mark   '''00000000-0000-0000-0000-000000000008'''
\set gary   '''00000000-0000-0000-0000-000000000010'''
\set frank  '''00000000-0000-0000-0000-000000000011'''
\set ollie  '''00000000-0000-0000-0000-000000000013'''

-- The real day, before the clock is replaced below.
select pg_temp.as_user(:roy);
select pg_temp.check(church_today() = (now() at time zone 'America/Detroit')::date, 'church day is Michigan''s, not UTC');
reset role;

-- A clock the test can set.
create function pg_temp.set_day(d date) returns void language plpgsql as $$
begin execute format('create or replace function public.church_today() returns date language sql stable as $f$ select %L::date $f$', d); end $$;
select current_date + ((8 - extract(isodow from current_date)::int) % 7) as monday \gset
select pg_temp.set_day(:'monday');

delete from pastor_rest; delete from daily_picks; delete from snoozes;
-- Everyone talked to yesterday: nobody is due.
delete from contact_events;
insert into contact_events (church_id, person_id, pastor_id, channel, direction, source, occurred_at)
  select church_id, id, :roy, 'sms', x.dir, 'manual', now() - x.ago
  from people, (values ('in', interval '26 hours'), ('out', interval '25 hours')) x(dir, ago) where assigned_pastor = :roy;
create temp table roster as select id from people p where assigned_pastor = :roy and in_care_pool(p) and (birthdate is null or age_years(birthdate) >= 16);
grant select on roster to authenticated;

select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from roster) > 5, 'seed has more people than a daily list');
select pg_temp.check((select count(*) from get_today()) = (select count(*) from roster), 'Monday: everyone, even with nobody due');
select pg_temp.check(not exists (select id from roster except select person_id from get_today()), 'Monday: the same people as the care pool');

-- Working the list
update daily_picks set status = 'texted' where person_id = :pete and pick_date = :'monday';
update daily_picks set status = 'skipped' where person_id = :gary and pick_date = :'monday';
select pg_temp.check(not exists (select 1 from get_today() where person_id in (:pete::uuid, :gary::uuid)), 'texted and skipped stay off after a reload');

-- The 6:00 job's picks don't replace the full list.
delete from daily_picks;
select set_daily_pick(:frank, 'from the morning job', 'how was the trip?');
select pg_temp.check((select count(*) from get_today()) = (select count(*) from roster), 'morning picks + everyone else');
select pg_temp.check((select opener from get_today() where person_id = :frank::uuid) = 'how was the trip?', 'the morning opener is kept');

-- A week's snooze taken on a Monday ends in time for the next one; a longer one holds.
delete from daily_picks;
insert into snoozes (person_id, pastor_id, until) values (:mark, :roy, :'monday'), (:ollie, :roy, :'monday'::date + 1);
select pg_temp.check(exists (select 1 from get_today() where person_id = :mark::uuid), 'snoozed until today: back');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :ollie::uuid), 'snoozed past today: hidden');
delete from snoozes; 

-- Tuesday: back to a few, and Monday's list doesn't empty it.
delete from daily_picks;
reset role;
update contact_events set occurred_at = now() - interval '60 days';
select pg_temp.as_user(:roy);
select count(*) from get_today();
update daily_picks set status = 'skipped' where person_id = :mark;
reset role; select pg_temp.set_day(:'monday'::date + 1); select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from get_today() where section = 'today') between 1 and 5, 'Tuesday: a few, not empty');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :mark::uuid), 'skipped Monday: not Tuesday');

-- Rest day wins.
reset role; select pg_temp.set_day(:'monday'); delete from daily_picks; select pg_temp.as_user(:roy);
insert into pastor_rest (church_id, pastor_id, weekday) values ('00000000-0000-0000-0000-00000000c001', :roy, 1);
select pg_temp.check((select count(*) from get_today() where section = 'today') = 0, 'Monday off: no list');
delete from pastor_rest;

-- Rough age: "he's like 4"
reset role; update people set birthdate = null where id = :gary; select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from get_today() where person_id = :gary::uuid), 'no birthday: treated as an adult');
select set_rough_age(:gary, 4);
select pg_temp.check((select age_years(birthdate) = 4 and birthdate = estimated_birthdate from people where id = :gary), 'about 4');
select pg_temp.check(is_minor(:gary), 'counts as a minor everywhere');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :gary::uuid), 'a kid drops off the open list at once');
select set_rough_age(:gary, null);
select set_under_16(:gary);
select pg_temp.check((select kid_age_unknown and is_minor(id) from people where id = :gary), 'under 16, age unknown: a minor');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :gary::uuid), 'under 16: off the list');
select set_rough_age(:gary, 9);
select pg_temp.check((select not kid_age_unknown from people where id = :gary), 'a guessed age replaces "unknown"');
select pg_temp.check((select age_years(birthdate) from people where id = :gary) = 9, 'an estimate can be changed');
select set_rough_age(:gary, null);
select pg_temp.check((select birthdate is null and estimated_birthdate is null from people where id = :gary), 'and cleared');
do $$ begin
  perform set_rough_age('00000000-0000-0000-0000-000000000001', 4);
  raise exception 'FAIL: a real birthday was overwritten';
exception when check_violation then raise notice 'ok  a real birthday is never overwritten'; end $$;
do $$ begin
  perform set_under_16('00000000-0000-0000-0000-000000000001');
  raise exception 'FAIL: under 16 overwrote a real birthday';
exception when check_violation then raise notice 'ok  under 16 never overwrites a real birthday'; end $$;

-- An estimate is not a birthday.
reset role;
update people set birthdate = current_date - interval '17 years', estimated_birthdate = current_date - interval '17 years' where id = :gary;
select pg_temp.as_user(:roy);
select pg_temp.check(not exists (select 1 from care_queue() where person_id = :gary::uuid and priority = 5), 'no birthday card from an estimate');
rollback;
\echo 'ALL MONDAY TESTS PASSED'
