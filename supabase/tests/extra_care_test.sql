-- Freeway Care · a reply is not a to-do; texts that need extra care. Run: ops/test-db.sh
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
\set penny  '''00000000-0000-0000-0000-000000000004'''
\set mark   '''00000000-0000-0000-0000-000000000008'''
\set gary   '''00000000-0000-0000-0000-000000000010'''
\set frank  '''00000000-0000-0000-0000-000000000011'''
select id as elissa from pastors where name ilike '%elissa%' limit 1 \gset
select id as woman from people where assigned_pastor = :'elissa' and age_years(birthdate) >= 18 limit 1 \gset

-- A Wednesday at noon, church time, so "this week" has days behind it.
select date_trunc('week', now())::date + 2 as wed \gset
create function pg_temp.noon(d date) returns timestamptz language sql as $$ select (d + time '12:00') at time zone 'America/Detroit' $$;
create or replace function public.church_today() returns date language sql stable as $$ select date_trunc('week', now())::date + 2 $$;

delete from pastor_rest; delete from daily_picks; delete from snoozes; delete from contact_events; delete from promises;
delete from prayer_requests; delete from life_events; update people set needs_care = false;
insert into contact_events (church_id, person_id, pastor_id, channel, direction, source, occurred_at)
select '00000000-0000-0000-0000-00000000c001', v.p::uuid, :roy, 'sms', v.dir, 'manual', pg_temp.noon(v.d) from (values
  (:pete,  'out', :'wed'::date - 5), (:pete,  'in', :'wed'::date - 1),   -- texted Friday, answered Tuesday
  (:mark,  'in',  :'wed'::date - 1),                                     -- a group-chat "lol", never reached
  (:gary,  'out', :'wed'::date - 20), (:gary, 'in', :'wed'::date - 1),   -- not an answer to anything recent
  (:frank, 'out', :'wed'::date - 6), (:frank, 'in', :'wed'::date - 5)    -- answered last week
) v(p, dir, d);

select pg_temp.as_user(:roy);
create temp table today as select * from get_today();
select pg_temp.check(not exists (select 1 from today where section = 'pinned'), 'texting back pins nobody');
select pg_temp.check(not exists (select 1 from today where person_id = :pete::uuid), 'answered me this week: done for the week');
select pg_temp.check((select count(*) from today where person_id in (:mark::uuid, :gary::uuid, :frank::uuid)) = 3,
  'a text that isn''t an answer, or last week''s answer, keeps them on the list');
select pg_temp.check(not exists (select 1 from care_queue() where reason ilike '%waiting%'), 'no "waiting on you" reason');
select pg_temp.check(not (weekly_summary_data() ? 'waiting_over_24h'), 'no waiting line in the summary');

-- Flags
select add_care_flag('00000000-0000-0000-0000-0000000000c1', :pete, 'hurt', now() - interval '1 minute');
select add_care_flag('00000000-0000-0000-0000-0000000000c1', :pete, 'hurt', now() - interval '1 minute');
select add_care_flag(gen_random_uuid(), :pete, 'hurt', now());
select pg_temp.check((select count(*) from read_care_flags()) = 1, 'a retry or a second text on the same topic: one flag');
select pg_temp.check((select section = 'pinned' and reason = 'A text mentioned pain, an injury or being sick. Check on them.' and suggest = 'call' and pick_status = 'flagged'
  from get_today() where person_id = :pete::uuid), 'pinned with the topic, even though he answered this week');
select add_care_flag(gen_random_uuid(), :mark, 'hospital', now());
select pg_temp.check((select count(*) from get_today() where person_id = :mark::uuid) = 1, 'flagged person shows once, not in both sections');
select add_care_flag(gen_random_uuid(), :mark, 'danger', now());
select pg_temp.check((select person_id = :mark::uuid and reason = 'A text sounded like they may not be safe. Call now.' from get_today() limit 1), 'not safe comes first');
select add_care_flag(gen_random_uuid(), :'woman', 'death', now());
select pg_temp.check(exists (select 1 from get_today() where person_id = :'woman'::uuid), 'texted me, assigned to Elissa: still on my Today');
select add_care_flag(gen_random_uuid(), :penny, 'hurt', now()), add_care_flag(gen_random_uuid(), gen_random_uuid(), 'hurt', now()),
       add_care_flag(gen_random_uuid(), :gary, 'nonsense', now()), add_care_flag(gen_random_uuid(), :gary, null, now());
select pg_temp.check((select count(*) from read_care_flags()) = 4, 'under 16, unknown person or topic: ignored without an error');

-- Privacy
do $$ begin perform topic from care_flags; raise exception 'FAIL: topic readable directly';
exception when insufficient_privilege then raise notice 'ok  topic only through the audited read'; end $$;
do $$ begin insert into care_flags (person_id, topic, occurred_at) values ('00000000-0000-0000-0000-000000000001', 'hurt', now());
  raise exception 'FAIL: direct insert'; exception when insufficient_privilege then raise notice 'ok  no direct writes'; end $$;
select pg_temp.as_user(:'elissa');
select pg_temp.check((select count(*) from read_care_flags()) = 0 and (select count(*) from care_flags) = 0, 'another pastor sees none of it');
select pg_temp.check(not exists (select 1 from get_today() where pick_status = 'flagged'), 'nor on Today');
select clear_care_flags(:pete);
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from get_today() where person_id = :pete::uuid), 'another pastor can''t clear mine');
reset role;
select pg_temp.check(exists (select 1 from audit_log where table_name = 'care_flags' and action = 'read' and person_id = :pete::uuid)
  and exists (select 1 from audit_log where table_name = 'care_flags' and action = 'insert'), 'reads and writes are audited');

-- Handled
select pg_temp.as_user(:roy);
select clear_care_flags(:pete), clear_care_flags(:mark);
select pg_temp.check(not exists (select 1 from get_today() where person_id = :pete::uuid), 'handled: off Today');
select add_care_flag(gen_random_uuid(), :pete, 'hurt', now() + interval '1 minute'), add_care_flag(gen_random_uuid(), :mark, 'danger', now() + interval '1 minute');
select pg_temp.check(not exists (select 1 from get_today() where person_id = :pete::uuid), 'same topic stays quiet for 3 days');
select pg_temp.check(exists (select 1 from get_today() where person_id = :mark::uuid and pick_status = 'flagged'), 'except not being safe');
select add_care_flag(gen_random_uuid(), :pete, 'death', now());
select pg_temp.check(exists (select 1 from get_today() where person_id = :pete::uuid), 'a new topic still flags');
reset role; update care_flags set cleared_at = now() - interval '8 days' where person_id = :pete::uuid and topic = 'hurt';
select pg_temp.as_user(:roy); select clear_care_flags(:pete);
reset role;
select pg_temp.check(not exists (select 1 from care_flags where person_id = :pete::uuid and topic = 'hurt'), 'old handled flags are deleted');

rollback;
\echo 'ALL EXTRA CARE TESTS PASSED'
