-- Freeway Care · step 18b tests: prayer team sharing, meetings, milestones. Run: ops/test-db.sh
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
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set frank  '''00000000-0000-0000-0000-000000000011'''

insert into prayer_team (church_id, name, phone_e164) values ('00000000-0000-0000-0000-00000000c001', 'Joan (prayer team)', '+15550199001');
insert into prayer_requests (id, church_id, person_id, author_pastor, request)
  values ('00000000-0000-0000-0000-0000000f0001', '00000000-0000-0000-0000-00000000c001', :pete, :roy, 'job interview Friday');

select pg_temp.as_user(:elissa);
select pg_temp.fails($$select * from share_prayer('00000000-0000-0000-0000-0000000f0001', 'first_name', true)$$, 'not the author → cannot share');
reset role;
select pg_temp.as_user(:roy);
select pg_temp.fails($$select * from share_prayer('00000000-0000-0000-0000-0000000f0001', 'first_name', false)$$, 'no permission → refused');
select pg_temp.check((select text_shared = 'Please pray: Pete — job interview Friday' and phones = '{+15550199001}'
                      from share_prayer('00000000-0000-0000-0000-0000000f0001', 'first_name', true)), 'first-name share text + team phones');
select pg_temp.check((select text_shared like 'Please pray: Someone in our church%' from share_prayer('00000000-0000-0000-0000-0000000f0001', 'anonymous', true)), 'anonymous hides the name');
select pg_temp.fails($$select * from share_prayer('00000000-0000-0000-0000-0000000f0001', 'first_name', true, 'praise')$$, 'praise only after answered');
select pg_temp.check(prayer_digest() like '%job interview%', 'weekly digest');
select pg_temp.check((select count(*) from audit_log where table_name = 'prayer_requests' and row_id = '00000000-0000-0000-0000-0000000f0001') >= 2, 'shares are audited');
reset role;
update prayer_requests set status = 'answered', answered_on = current_date, how_god_provided = 'got the job' where id = '00000000-0000-0000-0000-0000000f0001';
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from praise_reports_due() where prayer_id = '00000000-0000-0000-0000-0000000f0001'), 'answered + shared → praise report due');
select pg_temp.check((select text_shared from share_prayer('00000000-0000-0000-0000-0000000f0001', 'first_name', true, 'praise')) = 'Praise report: Pete — got the job', 'praise report');
select pg_temp.check(not exists (select 1 from praise_reports_due()), 'praise sent → not due');
select pg_temp.fails($$insert into prayer_shares (church_id, prayer_id, pastor_id, privacy, permission_confirmed, text_shared) values ('00000000-0000-0000-0000-00000000c001','00000000-0000-0000-0000-0000000f0001','00000000-0000-0000-0000-0000000000a1','anonymous',true,'x')$$, 'no direct inserts');
reset role;
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from prayer_shares) = 0, 'Elissa can''t see Roy''s shares');
reset role;

-- meetings
select pg_temp.as_user(:roy);
insert into meetings (person_id, kind, place, met_at) values (:frank, 'coffee', 'Biggby', now() - interval '2 hours');
select pg_temp.check(exists (select 1 from contact_events where person_id = :frank::uuid and channel = 'in_person' and occurred_at > now() - interval '3 hours'), 'meeting counts as an in-person conversation');
select pg_temp.check((select kind from last_meeting(:frank)) = 'coffee', 'last met: coffee');
insert into meetings (person_id, kind, met_at, planned) values (:pete, 'meal', now() + interval '2 days', true);
select pg_temp.check((select upcoming is not null from last_meeting(:pete)), 'planned meeting is upcoming');
select pg_temp.check(not exists (select 1 from contact_events where person_id = :pete::uuid and channel = 'in_person' and occurred_at > now()), 'planned ≠ contact yet');
reset role;

-- milestones
update people set baptized_on = current_date - interval '1 year' + interval '3 days' where id = :frank;
select pg_temp.as_user(:roy);
select pg_temp.check((select milestone = 'baptized' and years = 1 from milestones_upcoming(14) where person_id = :frank::uuid), 'baptism anniversary in 3 days');
select sort_my_list(:frank, 'off');
select pg_temp.check(not exists (select 1 from milestones_upcoming(14) where person_id = :frank::uuid), 'swiped off my list: no milestone card');
select sort_my_list(:frank, 'undo');
select sort_my_list(:frank, 'archive');
select pg_temp.check(not exists (select 1 from milestones_upcoming(14, true) where person_id = :frank::uuid), 'archived: no milestone card for anyone');
select pg_temp.check(not exists (select 1 from my_nudges() where person_id = :frank::uuid) and not exists (select 1 from leader_care() where person_id = :frank::uuid), 'or any other');
select sort_my_list(:frank, 'undo');
select pg_temp.check(exists (select 1 from milestones_upcoming(14) where person_id = :frank::uuid), 'undo brings it back');
reset role;
rollback;
