-- Freeway Care · step 24 tests: data requests, deletion, audit feed. Run: ops/test-db.sh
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
\set paula  '''00000000-0000-0000-0000-000000000002'''

update people set pco_id = 'pco-pete-1' where id = :pete;
insert into prayer_requests (church_id, person_id, author_pastor, request)
values ('00000000-0000-0000-0000-00000000c001', :pete, :elissa, 'Job interview');

select pg_temp.as_user(:staff);
select pg_temp.fails('select request_data(''00000000-0000-0000-0000-000000000001'', ''delete'')', 'staff cannot log data requests');
select pg_temp.as_user(:elissa);
select request_data(:pete, 'view') as v \gset
select pg_temp.check(request_data(:pete, 'view') = :'v', 'same open request is not duplicated');
select request_data(:pete, 'delete', 'Moving away, asked for everything to be removed') as d \gset
select pg_temp.fails('select * from list_data_requests()', 'only admin sees the queue');
select pg_temp.as_user(:roy);
select pg_temp.check((select due_on from list_data_requests() where id = :'d') = current_date + 7, 'deletion due within 7 days');
select pg_temp.check((select person from list_data_requests() where id = :'d') = 'Pete Practice', 'admin sees who');
select data_request_summary(:'v') as s \gset
select pg_temp.check((:'s'::jsonb->'counts'->>'prayer_requests')::int >= 1, 'summary counts prayer requests');
select pg_temp.check(:'s'::jsonb::text not like '%Job interview%', 'summary never includes sensitive text');
select pg_temp.check(:'s'::jsonb::text !~* 'care_level|band|ring|thriving', 'summary never includes ratings');
select complete_data_request(:'v');
select complete_data_request(:'d');
reset role;
select pg_temp.check(not exists (select 1 from people where id = :pete), 'person is deleted');
select pg_temp.check(not exists (select 1 from prayer_requests where person_id = :pete), 'their prayer requests are gone');
select pg_temp.check(not exists (select 1 from contact_events where person_id = :pete), 'their contact log is gone');
select pg_temp.check(not exists (select 1 from attendance where person_id = :pete), 'their attendance is gone');
select pg_temp.check(exists (select 1 from deleted_people where pco_id_hash = pco_hash('pco-pete-1')), 'PCO will not re-import them');
select pg_temp.check(not exists (select 1 from deleted_people where pco_id_hash = 'pco-pete-1'), 'raw PCO id not kept');
select pg_temp.as_user(:roy);
select pg_temp.check((select person from list_data_requests(true) where id = :'d') = 'PP (deleted)', 'the log keeps initials only');
select pg_temp.check(exists (select 1 from audit_feed(1) where action = 'delete' and what = 'people'), 'deletion is in the audit log');
select pg_temp.check(exists (select 1 from audit_feed(1, null, true) where what = 'data request summary'), 'summary reads are audited');
select pg_temp.as_user(:elissa);
select pg_temp.fails('select * from audit_feed()', 'only admin reads the audit log');
select pg_temp.fails($$select complete_data_request(gen_random_uuid())$$, 'only admin completes requests');

rollback;
