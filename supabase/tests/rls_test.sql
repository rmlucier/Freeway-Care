-- Freeway Care · database tests (SPEC.md §16). Run: ops/test-db.sh
-- Each block impersonates a user the way PostgREST does (role + JWT claims),
-- and raises on failure. Runs in one transaction that is rolled back.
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

-- ids from seed.sql
\set roy    '''00000000-0000-0000-0000-0000000000a1'''
\set elissa '''00000000-0000-0000-0000-0000000000a2'''
\set staff  '''00000000-0000-0000-0000-0000000000a3'''
\set other  '''00000000-0000-0000-0000-0000000000b1'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set parker '''00000000-0000-0000-0000-000000000003'''
\set penny  '''00000000-0000-0000-0000-000000000004'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set mark   '''00000000-0000-0000-0000-000000000008'''

-- ── Sensitive: author-only, sharing, audited reads ─────────────────────────
select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from read_prayer_requests()) = 1, 'Roy sees only his own prayer request');
select pg_temp.check((select count(*) from read_private_notes()) = 1, 'Roy sees his private note');

select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from read_prayer_requests()) = 1, 'Elissa sees only her own prayer request');
select pg_temp.check((select count(*) from read_private_notes()) = 0, 'Elissa cannot read Roy''s unshared private note');

do $$ begin
  perform request from prayer_requests;
  raise exception 'FAIL: direct select on prayer_requests should be denied';
exception when insufficient_privilege then raise notice 'ok  direct SELECT of sensitive content is denied';
end $$;

-- Roy shares his note with Elissa → she can read it
select pg_temp.as_user(:roy);
update private_notes set shared_with = array[:elissa::uuid] where person_id = :dave::uuid;
select pg_temp.as_user(:elissa);
select pg_temp.check((select count(*) from read_private_notes()) = 1, 'Sharing works: Elissa reads note Roy shared');
-- …but she can't edit it
update private_notes set body = 'changed' where person_id = :dave::uuid;
reset role;
select pg_temp.check((select body from private_notes where person_id = :dave::uuid) <> 'changed', 'Shared reader cannot edit');

-- Claude via connector: reads are logged as via=claude
select pg_temp.as_user(:roy);
select set_config('app.via', 'claude', true);
select count(*) from read_prayer_requests(:pete::uuid);
select set_config('app.via', '', true);
reset role;
select pg_temp.check((select count(*) from audit_log where action='read' and via='claude' and actor=:roy::uuid) = 1,
  'Claude read of a prayer request is in audit_log with via=claude');
select pg_temp.check((select count(*) from audit_log where action='read' and table_name='private_notes') >= 2,
  'App reads of private notes are audited');

-- Writes are audited
select pg_temp.as_user(:roy);
insert into prayer_requests (person_id, author_pastor, request) values (:pete::uuid, :roy::uuid, 'test');
reset role;
select pg_temp.check((select count(*) from audit_log where action='insert' and table_name='prayer_requests' and actor=:roy::uuid) = 1,
  'Sensitive insert is audited');

-- Can't author as someone else
select pg_temp.as_user(:elissa);
insert into prayer_requests (person_id, author_pastor, request) values (:paula::uuid, :roy::uuid, 'spoof');
reset role;
select pg_temp.check((select author_pastor from prayer_requests where request='spoof') = :elissa::uuid,
  'author_pastor is forced to the signed-in pastor');

-- No consent → no sensitive or profile notes
select pg_temp.as_user(:roy);
do $$ begin
  insert into prayer_requests (person_id, request) values ('00000000-0000-0000-0000-000000000008', 'no consent');
  raise exception 'FAIL: prayer request without notes_consent should be rejected';
exception when insufficient_privilege then raise notice 'ok  no notes_consent → no prayer request';
end $$;
do $$ begin
  insert into interests (person_id, interest) values ('00000000-0000-0000-0000-000000000008', 'golf');
  raise exception 'FAIL: interest without notes_consent should be rejected';
exception when insufficient_privilege then raise notice 'ok  no notes_consent → no profile notes';
end $$;
insert into relationships (person_id, name, relation, birthdate) values (:mark::uuid, 'Mark''s son', 'son', '2015-01-01');
select pg_temp.check(true, 'family dates allowed without consent');

-- ── Staff: people list yes, notes no ──────────────────────────────────────
select pg_temp.as_user(:staff);
select pg_temp.check((select count(*) from people) = 14, 'Staff sees the people list');
select pg_temp.check((select count(*) from work) = 0, 'Staff cannot see profile notes');
select pg_temp.check((select count(*) from contact_events) = 0, 'Staff cannot see the contact log');
select pg_temp.check((select count(*) from read_prayer_requests()) = 0, 'Staff cannot read prayer requests');

-- ── Church isolation ──────────────────────────────────────────────────────
select pg_temp.as_user(:other);
select pg_temp.check((select count(*) from people) = 1, 'Other church sees only its own person');
select pg_temp.check((select count(*) from read_prayer_requests()) = 0, 'Other church sees no Freeway prayer');
do $$ begin
  insert into promises (person_id, promise) values ('00000000-0000-0000-0000-000000000001', 'cross-church');
  raise exception 'FAIL: cross-church insert should be rejected';
exception when insufficient_privilege then raise notice 'ok  cannot write to a person in another church';
end $$;

-- ── Minors in threads (non-negotiable #7) ─────────────────────────────────
reset role;
savepoint s1;
do $$
declare t uuid;
begin
  insert into threads (church_id, kind, label) values ('00000000-0000-0000-0000-00000000c001','teen_parent','no parent')
    returning id into t;
  insert into thread_members values (t, '00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-00000000c001');
  set constraints all immediate;
  raise exception 'FAIL: teen thread without parent accepted';
exception when check_violation then raise notice 'ok  teen thread rejected without a parent';
end $$;
rollback to s1;
do $$
declare t uuid;
begin
  insert into threads (church_id, kind, label) values ('00000000-0000-0000-0000-00000000c001','solo','teen solo')
    returning id into t;
  insert into thread_members values (t, '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000c001'),
                                    (t, '00000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-00000000c001');
  set constraints all immediate;
  raise exception 'FAIL: minor in a non-teen_parent thread accepted';
exception when check_violation then raise notice 'ok  minor only allowed in teen_parent threads';
end $$;
rollback to s1;
do $$
declare t uuid;
begin
  insert into threads (church_id, kind, label) values ('00000000-0000-0000-0000-00000000c001','teen_parent','child')
    returning id into t;
  insert into thread_members values (t, '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000c001'),
                                    (t, '00000000-0000-0000-0000-000000000004', '00000000-0000-0000-0000-00000000c001');
  set constraints all immediate;
  raise exception 'FAIL: under-16 thread member accepted';
exception when check_violation then raise notice 'ok  under-16 can never be in a thread';
end $$;
rollback to s1;
do $$ begin
  delete from thread_members where thread_id = '00000000-0000-0000-0000-0000000000f3'
    and person_id = '00000000-0000-0000-0000-000000000001';
  set constraints all immediate;
  raise exception 'FAIL: removing the parent from a teen thread accepted';
exception when check_violation then raise notice 'ok  cannot remove the parent from a teen thread';
end $$;
rollback to s1;

-- ── Contact log is metadata only and pastor-stamped ──────────────────────
select pg_temp.check(not exists (select 1 from information_schema.columns
  where table_schema='public' and table_name='contact_events' and column_name in ('body','text','message')),
  'contact_events has no message body column');
select pg_temp.as_user(:elissa);
insert into contact_events (person_id, pastor_id, channel, direction, source)
  values (:paula::uuid, :roy::uuid, 'sms', 'in', 'notification');
reset role;
select pg_temp.check((select pastor_id from contact_events order by created_at desc limit 1) = :elissa::uuid,
  'contact event is stamped with the signed-in pastor');

-- ── No giving data (non-negotiable #6) ────────────────────────────────────
select pg_temp.check(not exists (select 1 from information_schema.columns
  where table_schema='public' and column_name ~* '(giving|donation|tithe|amount)'),
  'no giving/amount columns anywhere');

rollback;
\echo 'ALL DATABASE TESTS PASSED'
