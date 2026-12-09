-- Freeway Care · step 15 tests: Wednesday summary data. Run: ops/test-db.sh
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
\set elissa '''00000000-0000-0000-0000-0000000000a2'''
\set staff  '''00000000-0000-0000-0000-0000000000a3'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set dave   '''00000000-0000-0000-0000-000000000005'''

insert into prayer_requests (church_id, person_id, author_pastor, request, status, answered_on, how_god_provided, testimony_ok)
  values ('00000000-0000-0000-0000-00000000c001', :pete, :roy, 'job', 'answered', current_date - 1, 'got the job', true)
  returning id \gset pr_
insert into prayer_categories (prayer_request_id, church_id, category) values (:'pr_id', '00000000-0000-0000-0000-00000000c001', 'work');
insert into promises (person_id, author_pastor, promise, due_on) values (:dave, :roy, 'lunch', current_date - 3);
update people set path_stage = 'contribute' where id = :dave;

select pg_temp.as_user(:roy);
create temp table j as select weekly_summary_data() as d;
select pg_temp.check(jsonb_array_length((select d->'answered_prayers' from j)) = 1, 'answered prayer this week listed');
select pg_temp.check((select d->'answered_prayers'->0->>'testimony_ok' from j) = 'true', 'testimony permission flagged');
select pg_temp.check(exists (select 1 from audit_log where table_name = 'prayer_requests' and action = 'read' and actor = :roy::uuid), 'prayer read for the summary is audited');
select pg_temp.check((select d->'overdue_promises'->0->>'promise' from j) = 'lunch', 'overdue promise listed');
select pg_temp.check((select d->'path_changes'->0->>'to' from j) = 'contribute', 'path stage change listed');
select pg_temp.check((select d->'prayer_themes_30_days'->0->>'category' from j) = 'work', 'prayer themes are categories with counts');
select pg_temp.check(position('job' in (select d->>'prayer_themes_30_days' from j)) = 0, 'themes never include request text');

select pg_temp.as_user(:elissa);
select pg_temp.check(jsonb_array_length(weekly_summary_data()->'answered_prayers') = 0, 'Elissa''s summary has none of Roy''s prayers');
select pg_temp.check(jsonb_array_length(weekly_summary_data(:roy)->'answered_prayers') = 0, 'asking for Roy''s summary never reveals his prayers');
select pg_temp.check((select count(*) from prayer_categories) = 0, 'prayer categories only readable as counts');

select pg_temp.as_user(:staff);
do $$ begin
  perform weekly_summary_data();
  raise exception 'FAIL: staff got a summary';
exception when insufficient_privilege then raise notice 'ok  staff cannot get the summary';
end $$;

select pg_temp.as_user(:roy);
insert into weekly_summaries (church_id, pastor_id, week_of, body_md) values ('00000000-0000-0000-0000-00000000c001', :roy, current_date, 'roy only');
insert into weekly_summaries (church_id, pastor_id, week_of, body_md) values ('00000000-0000-0000-0000-00000000c001', null, current_date, 'combined');
select pg_temp.as_user(:elissa);
select pg_temp.check((select array_agg(body_md) from weekly_summaries) = array['combined'], 'Elissa sees the combined summary, not Roy''s');

rollback;
\echo 'ALL SUMMARY TESTS PASSED'
