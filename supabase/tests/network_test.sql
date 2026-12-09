-- Freeway Care · Network view tests: edges, out of reach, overview, introductions. Run: ops/test-db.sh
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
\set staff  '''00000000-0000-0000-0000-0000000000a3'''
\set pete   '''00000000-0000-0000-0000-000000000001'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set mark   '''00000000-0000-0000-0000-000000000008'''
\set ollie  '''00000000-0000-0000-0000-000000000013'''
\set frank  '''00000000-0000-0000-0000-000000000011'''

select pg_temp.as_user(:roy);
select pg_temp.check((select count(*) from network_edges() where kind = 'same_group' or kind = 'serves_with') > 0, 'shared groups are edges');
select pg_temp.check(exists (select 1 from out_of_reach() where person_id = :ollie::uuid), 'no Paul, no group, no ties → out of reach');
select pg_temp.check(not exists (select 1 from out_of_reach() where person_id = :pete::uuid), 'Pete is in a group and talked recently');
select pg_temp.check((select bool_and(reasons <> '{}') from out_of_reach()), 'out of reach always says why');
select pg_temp.check(exists (select 1 from suggest_introductions(null, 5)), 'introductions suggested');
select pg_temp.check(not exists (select 1 from suggest_introductions(null, 20) s join people a on a.id = s.person_id
                                  join people b on b.id = s.introduce_to where a.gender is distinct from b.gender), 'introductions are same gender');

insert into mentorships (mentor_id, mentee_id) values (:dave, :pete), (:pete, :mark);
select pg_temp.check((network_overview() -> 'generations' -> 0 ->> 'depth')::int = 3, 'Dave → Pete → Mark = 3 generations');
select pg_temp.check(not exists (select 1 from out_of_reach() where person_id = :mark::uuid and 'no Paul, no group or team, no connections' = any(reasons)), 'a Paul brings Mark in reach');
select pg_temp.check(exists (select 1 from network_edges() where kind = 'paul_timothy'), 'mentoring is an edge');
reset role;
select pg_temp.as_user(:staff);
select pg_temp.check(network_overview() is not null, 'staff see the network');
reset role;
set role anon;
select pg_temp.check(not has_function_privilege('anon', 'public.network_overview()', 'execute'), 'anon cannot');
reset role;
rollback;
