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

-- The rest of the week: whoever is left, all of them.
delete from daily_picks;
reset role;
update contact_events set occurred_at = now() - interval '60 days';
select pg_temp.as_user(:roy);
select count(*) from get_today();
update daily_picks set status = 'skipped' where person_id = :mark;
update daily_picks set status = 'texted' where person_id = :pete;
update daily_picks set opener = 'how was the trip?' where person_id = :frank;
reset role; select pg_temp.set_day(:'monday'::date + 1); select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from get_today()) = (select count(*) from roster) - 2, 'Tuesday: everyone left, not just a few');
select pg_temp.check(not exists (select 1 from get_today() where person_id in (:mark::uuid, :pete::uuid)), 'skipped or texted Monday: done');
select pg_temp.check((select opener from get_today() where person_id = :frank::uuid) = 'how was the trip?', 'an opener carries over');
reset role; select pg_temp.set_day(:'monday'::date + 6); select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from get_today()) = (select count(*) from roster) - 2, 'Sunday: still there after days with the app closed');
-- A promise that comes due brings a done person back, but not the day after.
insert into promises (person_id, author_pastor, promise, due_on) values (:pete, :roy, 'call about the job', current_date);
select pg_temp.check((select reason from get_today() where person_id = :pete::uuid) like 'You promised%', 'done, then a promise comes due: back');
delete from daily_picks where pick_date > :'monday';
reset role; select pg_temp.set_day(:'monday'::date + 1); select pg_temp.as_user(:roy);
select pg_temp.check(not exists (select 1 from get_today() where person_id = :pete::uuid), 'but never the day after');
delete from promises where person_id = :pete;
reset role; select pg_temp.set_day(:'monday'::date + 7); select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from get_today()) = (select count(*) from roster), 'next Monday: everyone again');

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

-- Nobody counts adults on Sundays: an old kid check-in and none since says nothing.
reset role; delete from attendance;
insert into attendance (person_id, service_date, source) values (:mark, current_date - 40, 'kid_checkin');
select pg_temp.as_user(:roy);
select pg_temp.check(not exists (select 1 from care_queue() where reason ilike '%Sundays%'), 'no "hasn''t been here" reason');
select refresh_connectedness(); select refresh_care_levels();
select pg_temp.check(not exists (select 1 from connectedness_list() where array_to_string(reasons, ' ') ilike '%Sundays%'), 'rings: no Sunday counts');
select pg_temp.check(not exists (select 1 from care_level_list() where array_to_string(reasons, ' ') ilike '%Sundays%'), 'Care Level: no Sunday counts');

-- My list + swipe deck
reset role; select pg_temp.set_day(:'monday'); delete from daily_picks; delete from pastor_rest;
insert into people (id, church_id, first_name, last_name, pco_id, gender) values
  ('00000000-0000-0000-0000-0000000000f1', '00000000-0000-0000-0000-00000000c001', 'Blake', 'Blank', 'L1', null),
  ('00000000-0000-0000-0000-0000000000f2', '00000000-0000-0000-0000-00000000c001', 'Wanda', 'Woman', 'L2', 'f');
\set blake '''00000000-0000-0000-0000-0000000000f1'''
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from my_list_deck(100) where id = :blake::uuid and not on_my_list), 'blank gender: in the deck');
select pg_temp.check(not exists (select 1 from my_list_deck(100) d join people p on p.id = d.id where p.gender = 'f' or age_years(p.birthdate) < 16), 'no women or kids in the deck');
select pg_temp.check(exists (select 1 from my_list_deck(100) where id = :mark::uuid and on_my_list), 'my current guys are in the deck too');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :blake::uuid), 'not on Today yet');
select sort_my_list(:blake, 'on');
select pg_temp.check(exists (select 1 from get_today() where person_id = :blake::uuid), 'swiped right: on Today at once');
select pg_temp.check(not exists (select 1 from my_list_deck(100) where id = :blake::uuid), 'and out of the deck');
select sort_my_list(:blake, 'undo');
select pg_temp.check((select assigned_pastor is null and gender is null and triage is null and care_confirmed_at is null and list_decided_at is null from people where id = :blake), 'undo puts everything back');
select sort_my_list(:mark, 'off');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :mark::uuid), 'off my list: gone from Today');
select pg_temp.check((select archived_at is null from people where id = :mark), 'but still in the directory');
select sort_my_list(:mark, 'undo');
select pg_temp.check(exists (select 1 from get_today() where person_id = :mark::uuid), 'undo: back on Today');
select sort_my_list(:blake, 'archive');
select pg_temp.check((select archived_at is not null from people where id = :blake), 'archived');
select sort_my_list(:blake, 'undo'); select sort_my_list(:blake, 'kid');
select pg_temp.check((select is_minor(id) from people where id = :blake), 'kid');
select sort_my_list(:blake, 'undo'); select sort_my_list(:blake, 'woman');
select pg_temp.check((select gender = 'f' and assigned_pastor is distinct from :roy::uuid and birthdate is null from people where id = :blake), 'woman: off a man''s list');
select sort_my_list(:blake, 'undo'); select sort_my_list(:blake, 'on', false);
select pg_temp.check(exists (select 1 from my_list_deck(100) where id = :blake::uuid and on_my_list), 'added by Claude: on the list, still in the deck');
reset role;
select id as staffer from pastors where role = 'staff' limit 1 \gset
select id as elissa from pastors where role = 'pastor' limit 1 \gset
select pg_temp.as_user(:'staffer');
do $$ begin perform sort_my_list('00000000-0000-0000-0000-0000000000f1', 'on'); raise exception 'FAIL: staff changed a list';
exception when insufficient_privilege then raise notice 'ok  staff can''t change a list'; end $$;
select pg_temp.as_user(:'elissa');
do $$ begin perform sort_my_list('00000000-0000-0000-0000-000000000008', 'on'); raise exception 'FAIL: took another pastor''s person';
exception when insufficient_privilege then raise notice 'ok  a pastor can''t take from another pastor''s list'; end $$;
rollback;
\echo 'ALL MONDAY TESTS PASSED'
