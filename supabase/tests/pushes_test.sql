-- Freeway Care · step 20 tests: pushes + sermon next step. Run: ops/test-db.sh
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
\set paula  '''00000000-0000-0000-0000-000000000002'''
\set penny  '''00000000-0000-0000-0000-000000000004'''
\set dave   '''00000000-0000-0000-0000-000000000005'''
\set mark   '''00000000-0000-0000-0000-000000000008'''

update people set needs_care = true where id = :mark;

select pg_temp.as_user(:elissa);
select pg_temp.fails($q$insert into pushes (name, slug, starts_on, ends_on, ask, response_kind) values ('x','xxx',current_date,current_date,'x','prayer')$q$,
  'only the admin creates a push');
select pg_temp.as_user(:roy);
insert into pushes (name, slug, starts_on, ends_on, ask, response_kind, form)
values ('Breakthrough Month', 'breakthrough', current_date, current_date + 30, 'What''s your breakthrough prayer?', 'prayer',
        '[{"id":"prayer","type":"prayer","label":"What are you believing God for?"},{"id":"how","type":"choice","label":"How can we pray?","options":["Text me","Just pray"]}]');
select pg_temp.check((select count(*) from launch_push((select id from pushes where slug = 'breakthrough'))) = 1, 'push launches with a batch');
select pg_temp.check((select status from pushes where slug = 'breakthrough') = 'live', 'push is live');
select pg_temp.check(not exists (select 1 from push_participation where person_id = :mark), 'needs-care people are never pushed');
select pg_temp.check(not exists (select 1 from push_participation where person_id = :penny), 'kids are not in an adult push');
select pg_temp.check(exists (select 1 from push_participation where person_id = :pete), 'Pete is in the audience');
insert into pushes (name, slug, starts_on, ends_on, ask, response_kind) values ('Second', 'second', current_date, current_date + 7, 'x', 'signup');
select pg_temp.fails($q$select launch_push((select id from pushes where slug = 'second'))$q$, 'one live push at a time');
select pg_temp.fails($q$select link_code from push_participation$q$, 'link codes are never readable by the app');
select pg_temp.check((select push_link((select id from pushes where slug = 'breakthrough'), :pete)) is null, 'no link until the page is hosted');
reset role;
update churches set push_page_url = 'https://care.example.test/push/' where id = '00000000-0000-0000-0000-00000000c001';
select pg_temp.as_user(:roy);
select pg_temp.check((select push_link((select id from pushes where slug = 'breakthrough'), :pete) like 'https://care.example.test/push/?c=%'), 'personal link for Pete');

-- Asked when the launch draft is sent
insert into drafts (batch_id, person_id, body) select id, :pete, 'Pete, what''s one thing you''re believing God for this year?' from batches where occasion like 'push:%';
reset role;
select set_config('app.sending', 'on', true);
update drafts set status = 'sent', sent_at = now() where person_id = :pete;
select set_config('app.sending', '', true);
select pg_temp.check((select status = 'asked' from push_participation where person_id = :pete), 'sent launch text marks Pete asked');

-- Built-in page: prayer lands in prayer_requests (author-only), not in push_responses
select pg_temp.as_user(:roy);
select pg_temp.fails($q$select push_page_submit('nope', '{}')$q$, 'the app can''t call the page function');
reset role;
select pg_temp.check((select push_page(link_code)->>'first_name' = 'Pete' from push_participation where person_id = :pete), 'page greets Pete');
select pg_temp.check((select push_page_submit(link_code, '{"prayer":"A new job by spring","how":"Text me"}') = 'ok' from push_participation where person_id = :pete), 'page submit ok');
select pg_temp.check((select push_id is not null and author_pastor = :roy::uuid from prayer_requests where request = 'A new job by spring'), 'prayer filed with push, authored by his pastor');
select pg_temp.check((select answers::text not like '%new job%' and answers->>'how' = 'Text me' from push_responses), 'prayer text never lands in push_responses');
select pg_temp.check((select status = 'responded' from push_participation where person_id = :pete), 'Pete responded');
select pg_temp.check((select push_page_submit('nope', '{}')) = 'not_found', 'bad code finds nothing');

-- Picks: push angle for Elissa's asked people; one mention a week
update push_participation set status = 'asked', asked_at = now() - interval '8 days' where person_id = :paula;
select pg_temp.as_user(:elissa);
select pg_temp.check(exists (select 1 from push_pick_candidates() where person_id = :paula), 'asked-not-responded shows as a push pick');
select mark_push_mention((select id from pushes where slug = 'breakthrough'), :paula);
select pg_temp.check(not exists (select 1 from push_pick_candidates() where person_id = :paula), 'at most one push mention a week');

-- Follow-ups by rule
reset role;
update push_participation set responded_at = now() - interval '4 days' where person_id = :pete;
select pg_temp.as_user(:roy);
select pg_temp.check(exists (select 1 from push_followups() where person_id = :pete), 'follow-up due 3 days after response');
select mark_push_response((select id from pushes where slug = 'breakthrough'), :pete, null, 'followed_up');
select pg_temp.check(not exists (select 1 from push_followups() where person_id = :pete), 'followed up clears it for a week');
select pg_temp.check((select push_status((select id from pushes where slug = 'breakthrough'))->'by_status' ? 'followed_up'), 'status counts');
select pg_temp.check((select push_summary((select id from pushes where slug = 'breakthrough'))->'prayers'->>'filed' = '1'), 'summary counts prayers');
select pg_temp.check((select push_summary((select id from pushes where slug = 'breakthrough'))::text not like '%new job%'), 'summary has no prayer text');

-- Sermon next step on a money Sunday: only close/regular people who were there; no text stored
reset role;
select pg_temp.as_user(:roy);
select create_sermon_step('choose one step of generosity', true);
select pg_temp.check(not exists (select 1 from push_participation pp join pushes x on x.id = pp.push_id join people p on p.id = pp.person_id
                                 where x.kind = 'sermon_step' and p.closeness = 'newer'), 'money Sunday skips newer people');
select pg_temp.check(exists (select 1 from push_participation pp join pushes x on x.id = pp.push_id where x.kind = 'sermon_step' and pp.person_id = :dave),
  'Dave was there and is close');
reset role;
select push_page_submit(pp.link_code, '{"step":"give $50 a month"}') from push_participation pp join pushes x on x.id = pp.push_id
 where x.kind = 'sermon_step' and pp.person_id = :dave;
select pg_temp.check((select kind = 'generosity' and description is null from commitments where person_id = :dave and push_id is not null),
  'generosity commitment stores no text, no amount');

rollback;
