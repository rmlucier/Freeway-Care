// PCO sync tests against LOCAL Supabase with a fake Planning Center. Run: ops/test-mcp.sh
import postgres from "npm:postgres@3.4.7";
import { assert, assertEquals } from "jsr:@std/assert@1";
import { syncCheckIns, syncGroups, syncPco, type FetchFn } from "./pco.ts";
import { makeHandler, sha256Hex } from "../mcp/server.ts";

const DB = Deno.env.get("LOCAL_DB_URL") ?? "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
if (!/127\.0\.0\.1|localhost/.test(DB)) throw new Error("Refusing to run tests against a non-local database");
const sql = postgres(DB, { max: 3, onnotice: () => {} });
const CH = "00000000-0000-0000-0000-00000000c001";
const ROY = "00000000-0000-0000-0000-0000000000a1";
const ELISSA = "00000000-0000-0000-0000-0000000000a2";
const creds = { appId: "fake", secret: "fake" };

// Fake PCO people. Mutate between syncs to simulate changes in Planning Center.
type P = { id: string; first: string; last: string; gender: string; birthdate?: string; phone?: string; email?: string; hh?: string; membership?: string; status?: string };
let pco: P[] = [];
let checkIns: { id: string; person: string; at: string }[] = [];
const ok = (body: unknown) => Promise.resolve(new Response(JSON.stringify(body), { status: 200 }));
let groupMembers: Record<string, string[]> = {};
const fake: FetchFn = (url) => {
  if (url.includes("/groups/v2/groups/")) {
    const gid = url.split("/groups/v2/groups/")[1].split("/")[0];
    return ok({ data: (groupMembers[gid] ?? []).map((pid, i) => ({ id: `M${gid}${i}`, type: "Membership",
      attributes: { role: i === 0 ? "leader" : "member", joined_at: "2026-01-04T00:00:00Z" },
      relationships: { person: { data: { id: pid, type: "Person" } } } })), links: {} });
  }
  if (url.includes("/groups/v2/groups")) {
    return ok({ data: [{ id: "G1", type: "Group", attributes: { name: "Men's Breakfast", archived_at: null } },
                       { id: "G9", type: "Group", attributes: { name: "Old Group", archived_at: "2025-01-01T00:00:00Z" } }], links: {} });
  }
  if (url.includes("/team_positions")) {
    return ok({ data: [{ id: "P1", type: "TeamPosition", attributes: { name: "Front door" } },
                       { id: "P2", type: "TeamPosition", attributes: { name: "Coffee" } }], links: {} });
  }
  if (url.includes("/person_team_position_assignments")) {
    return ok({ data: (groupMembers.TEAM ?? []).flatMap((pid) => ["P1", "P2"].map((pos) => ({ id: `A${pid}${pos}`, type: "PersonTeamPositionAssignment",
      attributes: {}, relationships: { person: { data: { id: pid, type: "Person" } }, team_position: { data: { id: pos, type: "TeamPosition" } } } }))), links: {} });
  }
  if (url.includes("/services/v2/teams/")) {
    return ok({ data: (groupMembers.TEAM ?? []).map((pid) => ({ id: pid, type: "Person", attributes: {} })), links: {} });
  }
  if (url.includes("/services/v2/teams")) {
    return ok({ data: [{ id: "S1", type: "Team", attributes: { name: "Greeters", archived_at: null } }], links: {} });
  }
  if (url.includes("/check_ins/")) {
    const data = checkIns.map((c) => ({ id: c.id, type: "CheckIn", attributes: { created_at: c.at, kind: "Regular" },
      relationships: { person: { data: { id: c.person, type: "Person" } } } }));
    return Promise.resolve(new Response(JSON.stringify({ data, included: [], links: {} }), { status: 200 }));
  }
  const page = Number(new URL(url).searchParams.get("offset") ?? 0);
  const slice = pco.slice(page, page + 2);   // 2 per page to exercise pagination
  const included: unknown[] = [];
  const data = slice.map((p) => {
    const rels: Record<string, unknown> = { phone_numbers: { data: [] }, emails: { data: [] }, households: { data: [] } };
    if (p.phone) { rels.phone_numbers = { data: [{ id: `ph${p.id}`, type: "PhoneNumber" }] }; included.push({ id: `ph${p.id}`, type: "PhoneNumber", attributes: { number: p.phone, location: "Mobile", primary: true } }); }
    if (p.email) { rels.emails = { data: [{ id: `em${p.id}`, type: "Email" }] }; included.push({ id: `em${p.id}`, type: "Email", attributes: { address: p.email, primary: true } }); }
    if (p.hh) { rels.households = { data: [{ id: p.hh, type: "Household" }] }; included.push({ id: p.hh, type: "Household", attributes: { name: `${p.last} Household` } }); }
    return { id: p.id, type: "Person", attributes: { first_name: p.first, last_name: p.last, gender: p.gender, birthdate: p.birthdate ?? null, membership: p.membership ?? "Visitor", status: p.status ?? "active", created_at: "2026-11-01T00:00:00Z", avatar: "https://x/static/no_photo_thumbnail.svg" }, relationships: rels };
  });
  const next = page + 2 < pco.length ? `https://api.planningcenteronline.com/people/v2/people?offset=${page + 2}` : undefined;
  return Promise.resolve(new Response(JSON.stringify({ data, included, links: { next } }), { status: 200 }));
};

async function person(pcoId: string) { return (await sql`select * from people where pco_id = ${pcoId}`)[0]; }

Deno.test.beforeEach(async () => {
  groupMembers = {};
  await sql`delete from groups where pco_group_id in ('G1','G9','svc:S1')`;
  checkIns = [];
  await sql`delete from attendance where person_id in (select id from people where pco_id like 'T%')`;
  await sql`update churches set pco_checkins_synced_to = null`;
  await sql`update pco_sync_runs set finished_at = now(), lease_until = null where finished_at is null`;
  await sql`delete from pco_conflicts`; await sql`delete from pco_import_allowlist`;
  await sql`delete from people where pco_id like 'T%'`; await sql`delete from households where pco_household_id like 'TH%'`;
  pco = [
    { id: "T1", first: "Adam", last: "Alpha", gender: "Male", birthdate: "1980-01-02", phone: "(517) 555-0201", email: "Adam@Example.test", hh: "TH1", membership: "Member" },
    { id: "T2", first: "Beth", last: "Alpha", gender: "Female", phone: "517-555-0202", hh: "TH1" },
    { id: "T3", first: "Carl", last: "Charlie", gender: "M" },
  ];
});
Deno.test.afterAll(async () => {
  await sql`delete from attendance where person_id in (select id from people where pco_id like 'T%')`;
  await sql`delete from pco_conflicts`; await sql`delete from people where pco_id like 'T%'`;
  await sql`delete from households where pco_household_id like 'TH%'`; await sql`delete from mcp_tokens`; await sql.end();
});

Deno.test("first sync creates people with households, E.164 phones, pastors by gender", async () => {
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.seen, r.created, r.conflicts], [3, 3, 0]);
  const a = await person("T1"), b = await person("T2");
  assertEquals(a.phone_e164, "+15175550201");
  assertEquals(a.email, "adam@example.test");
  assertEquals(a.status, "member");
  assertEquals(b.status, "guest");
  assertEquals(a.assigned_pastor, ROY);
  assertEquals(b.assigned_pastor, ELISSA);
  assertEquals(a.household_id, b.household_id);
  assertEquals(a.photo_url, null, "PCO placeholder avatar is not stored");
});

Deno.test("re-running with no PCO changes changes nothing", async () => {
  await syncPco(sql, CH, creds, fake);
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.created, r.updated, r.conflicts], [0, 0, 0]);
});

Deno.test("PCO change flows in when no pastor edited the field", async () => {
  await syncPco(sql, CH, creds, fake);
  pco[2].last = "Charleston";
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals(r.updated, 1);
  assertEquals((await person("T3")).last_name, "Charleston");
});

Deno.test("pastor edit + PCO change → conflict, pastor value kept; resolve take_pco", async () => {
  await syncPco(sql, CH, creds, fake);
  await sql`update people set email = 'adam.new@example.test' where pco_id = 'T1'`;   // pastor edits
  pco[0].email = "adam.pco@example.test";                                            // PCO changes too
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals(r.conflicts, 1);
  assertEquals((await person("T1")).email, "adam.new@example.test", "pastor value not overwritten");
  const [c] = await sql`select * from pco_conflicts where field = 'email' and resolved_at is null`;
  assertEquals([c.app_value, c.pco_value], ["adam.new@example.test", "adam.pco@example.test"]);
  // resolving as a pastor through the RPC
  await sql.begin(async (tx) => {
    await tx`select set_config('request.jwt.claims', ${JSON.stringify({ sub: ROY, role: "authenticated" })}, true), set_config('role','authenticated',true)`;
    await tx`select resolve_pco_conflict(${c.id}, 'take_pco')`;
  });
  assertEquals((await person("T1")).email, "adam.pco@example.test");
});

Deno.test("gender filled in later puts them on the matching list, unless a pastor already decided", async () => {
  pco[2].gender = "";
  await syncPco(sql, CH, creds, fake);
  assertEquals((await person("T3")).assigned_pastor, null, "blank gender: nobody's list");
  await sql`update people set list_decided_at = now() where pco_id = 'T3'`;   // taken off by hand
  pco[2].gender = "M";
  await syncPco(sql, CH, creds, fake);
  assertEquals((await person("T3")).assigned_pastor, null, "a pastor's choice stands");
  pco[2].gender = "";
  await syncPco(sql, CH, creds, fake);
  await sql`update people set list_decided_at = null where pco_id = 'T3'`;
  pco[2].gender = "M";
  await syncPco(sql, CH, creds, fake);
  assertEquals((await person("T3")).assigned_pastor, ROY);
});

Deno.test("a rough age gives way to PCO's real birthday, no conflict", async () => {
  await syncPco(sql, CH, creds, fake);
  const was = pco[0].birthdate;
  await sql`update people set birthdate = '2022-06-22', estimated_birthdate = '2022-06-22' where pco_id = 'T1'`;
  pco[0].birthdate = "2022-03-05";
  try {
    const r = await syncPco(sql, CH, creds, fake);
    assertEquals([r.updated, r.conflicts], [1, 0]);
    assertEquals((await sql`select birthdate::text as b from people where pco_id = 'T1'`)[0].b, "2022-03-05");
  } finally { pco[0].birthdate = was; }
});

Deno.test("pastor edit with PCO unchanged is left alone on every sync", async () => {
  await syncPco(sql, CH, creds, fake);
  await sql`update people set nickname = 'Ace' where pco_id = 'T1'`;
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.updated, r.conflicts], [0, 0]);
  assertEquals((await person("T1")).nickname, "Ace");
});

Deno.test("pilot allowlist imports only listed people", async () => {
  await sql`insert into pco_import_allowlist (church_id, pco_id) values (${CH}, 'T1'), (${CH}, 'T3')`;
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.created, r.skipped], [2, 1]);
  assertEquals(await person("T2"), undefined);
});

Deno.test("family members can share a phone: both keep it, no conflict", async () => {
  pco[1].phone = pco[0].phone;     // Beth listed with Adam's number
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.created, r.conflicts], [3, 0]);
  assertEquals((await person("T2")).phone_e164, "+15175550201");
  assertEquals((await person("T1")).phone_e164, "+15175550201");
});

Deno.test("inactive in PCO is flagged, status not changed", async () => {
  await syncPco(sql, CH, creds, fake);
  pco[2].status = "inactive";
  await syncPco(sql, CH, creds, fake);
  assertEquals((await person("T3")).status, "guest");
  assertEquals((await sql`select count(*)::int as n from pco_conflicts where field = 'pco_status'`)[0].n, 1);
});

Deno.test("someone entered by hand is linked by phone; differing names become conflicts, not overwrites", async () => {
  await sql`insert into people (church_id, first_name, last_name, phone_e164) values (${CH}, 'Carlie', 'Hand', '+15175550299')`;
  pco[2].phone = "517-555-0299";
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals(r.created, 2);
  const c = await person("T3");
  assertEquals([c.first_name, c.last_name], ["Carlie", "Hand"]);
  assertEquals((await sql`select count(*)::int as n from pco_conflicts where person_id = ${c.id}`)[0].n, 2);
});

Deno.test("a failed PCO call is recorded and nothing half-applies", async () => {
  const broken: FetchFn = () => Promise.resolve(new Response("nope", { status: 401 }));
  let threw = false;
  try { await syncPco(sql, CH, creds, broken); } catch { threw = true; }
  assert(threw);
  const [run] = await sql`select ok, error from pco_sync_runs order by started_at desc limit 1`;
  assertEquals(run.ok, false);
  assert(String(run.error).includes("401"));
});

Deno.test("sync works in chunks: stops after the page budget, resumes where it stopped, counts carry over", async () => {
  await sql`update pco_sync_runs set finished_at = now() where finished_at is null`;
  const a = await syncPco(sql, CH, creds, fake, { maxPages: 1 });   // fake serves 2 per page
  assertEquals([a.done, a.pages, a.seen, a.created], [false, 1, 2, 2]);
  const [open] = await sql`select finished_at, next_url, lease_until from pco_sync_runs where id = ${a.run_id}`;
  assertEquals(open.finished_at, null);
  assert(open.next_url, "position saved");
  assertEquals(open.lease_until, null, "lease released between chunks");
  const b = await syncPco(sql, CH, creds, fake, { maxPages: 1 });
  assertEquals([b.run_id, b.done, b.pages, b.seen, b.created], [a.run_id, true, 2, 3, 3]);
  const [done] = await sql`select ok, finished_at from pco_sync_runs where id = ${a.run_id}`;
  assert(done.ok && done.finished_at);
});

Deno.test("a sync already working holds the lease; a second call doesn't double-process", async () => {
  await sql`update pco_sync_runs set finished_at = now() where finished_at is null`;
  const a = await syncPco(sql, CH, creds, fake, { maxPages: 1 });
  await sql`update pco_sync_runs set lease_until = now() + interval '1 minute' where id = ${a.run_id}`;
  const b = await syncPco(sql, CH, creds, fake);
  assertEquals([b.busy, b.run_id, b.created], [true, a.run_id, 0]);
  await sql`update pco_sync_runs set finished_at = now(), lease_until = null where id = ${a.run_id}`;
});

Deno.test("people PCO already marks inactive are not imported", async () => {
  pco[2].status = "inactive";
  const r = await syncPco(sql, CH, creds, fake);
  assertEquals([r.created, r.skipped], [2, 1]);
  assertEquals(await person("T3"), undefined);
});

Deno.test("care pool: an old PCO record is out until there's a recent signal", async () => {
  const [x] = await sql`insert into people (church_id, pco_id, first_name, status, first_visit_on)
                        values (${CH}, 'TX1', 'Old', 'guest', '2019-05-05') returning id`;
  const inPool = async () => (await sql`select in_care_pool(p) as v from people p where p.id = ${x.id}`)[0].v;
  assertEquals(await inPool(), false, "card filled out years ago, nothing since");
  await sql`insert into attendance (church_id, person_id, service_date) values (${CH}, ${x.id}, current_date - 7)`;
  assertEquals(await inPool(), true, "came last Sunday");
  await sql`delete from attendance where person_id = ${x.id}`;
  await sql`update people set status = 'regular' where id = ${x.id}`;
  assertEquals(await inPool(), true, "a pastor marked them regular");
  await sql`update people set status = 'left' where id = ${x.id}`;
  assertEquals(await inPool(), false);
  await sql`delete from people where id = ${x.id}`;
});

Deno.test("a kid's check-in marks the kid and the adults in their household as present", async () => {
  pco.push({ id: "T4", first: "Kiddo", last: "Alpha", gender: "M", birthdate: "2018-03-03", hh: "TH1" });
  await syncPco(sql, CH, creds, fake);
  const sunday = new Date(Date.now() - 3 * 86_400_000).toISOString();
  checkIns = [{ id: "CI1", person: "T4", at: sunday }, { id: "CI2", person: "NOT-IN-APP", at: sunday }];
  const r = await syncCheckIns(sql, CH, creds, fake);
  assertEquals([r.checkins, r.kids_marked, r.adults_marked, r.unknown_people, r.done], [2, 1, 2, 1, true]);
  const sources = await sql`select p.pco_id, a.source from attendance a join people p on p.id = a.person_id
                            where p.pco_id like 'T%' order by p.pco_id`;
  assertEquals(sources.map((x) => `${x.pco_id}:${x.source}`), ["T1:kid_checkin", "T2:kid_checkin", "T4:pco_checkin"]);
  const [adam] = await sql`select in_care_pool(p) as v from people p where pco_id = 'T1'`;
  assertEquals(adam.v, true, "parent is in the care pool from the kid's check-in");
  assertEquals((await syncCheckIns(sql, CH, creds, fake)).checkins, 2, "re-run is harmless");
  assertEquals((await sql`select count(*)::int as n from attendance a join people p on p.id = a.person_id where p.pco_id like 'T%'`)[0].n, 3);
});

Deno.test("connector: set_attendance_pattern, suggest_care_pool, add_to_care_pool", async () => {
  await syncPco(sql, CH, creds, fake);
  await sql`update people set first_visit_on = '2019-01-01' where pco_id in ('T1','T2','T3')`;   // old records, no signal
  const tok = "fwc_" + crypto.randomUUID().replaceAll("-", "") + crypto.randomUUID().replaceAll("-", "");
  await sql`insert into mcp_tokens (church_id, pastor_id, kind, token_hash) values (${CH}, ${ROY}, 'claude', ${await sha256Hex(tok)})`;
  const handler = makeHandler(sql, { pcoFetch: fake, pcoCreds: creds });
  const call = async (name: string, args: Record<string, unknown>) => {
    const res = (await (await handler(new Request("http://x/mcp", {
      method: "POST", headers: { authorization: `Bearer ${tok}`, "content-type": "application/json" },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }),
    }))).json()).result;
    return { err: res.isError as boolean, text: res.content[0].text as string };
  };
  const inPool = async (id: string) => (await sql`select in_care_pool(p) as v from people p where pco_id = ${id}`)[0].v;
  assertEquals(await inPool("T1"), false);

  const m = JSON.parse((await call("set_attendance_pattern", { person: "Adam Alpha", pattern: "monthly" })).text);
  assertEquals(m.comes, "monthly");
  assertEquals(await inPool("T1"), true, "staff say he comes monthly");
  await call("set_attendance_pattern", { person: "Adam Alpha", pattern: "rarely" });
  assertEquals(await inPool("T1"), false, "not in a year+ does not put him in the pool");
  await call("set_attendance_pattern", { person: "Adam Alpha", pattern: "weekly" });

  const sug = JSON.parse((await call("suggest_care_pool", {})).text) as { name: string; reasons: string[] }[];
  const beth = sug.find((x) => x.name === "Beth Alpha");
  assert(beth && beth.reasons.includes("family is in the pool"), JSON.stringify(sug));

  assert((await call("add_to_care_pool", { people: ["Beth Alpha"] })).err, "needs confirmation");
  assert(!(await call("add_to_care_pool", { people: ["Beth Alpha"], confirmed: true })).err);
  assertEquals(await inPool("T2"), true);
  assertEquals((await person("T2")).status, "guest", "status untouched");
});

Deno.test("groups and serve teams sync from PCO and put members in the care pool", async () => {
  await syncPco(sql, CH, creds, fake);
  await sql`update people set first_visit_on = '2019-01-01' where pco_id in ('T1','T2','T3')`;
  const pool = async (id: string) => (await sql`select in_care_pool(p) as v from people p where pco_id = ${id}`)[0].v;
  assertEquals(await pool("T3"), false);
  groupMembers = { G1: ["T1", "T3", "NOPE"], TEAM: ["T2"] };
  const r = await syncGroups(sql, CH, creds, fake);
  assertEquals([r.groups, r.teams, r.memberships, r.unknown_people], [1, 1, 3, 1]);
  const [g] = await sql`select kind, leader_person_id from groups where pco_group_id = 'G1'`;
  assertEquals(g.kind, "mens");
  assertEquals(g.leader_person_id, (await person("T1")).id);
  assertEquals((await sql`select kind from groups where pco_group_id = 'svc:S1'`)[0].kind, "serve_team");
  assertEquals((await sql`select gm.role from group_members gm join groups g on g.id = gm.group_id where g.pco_group_id = 'svc:S1'`)[0].role,
    "Front door, Coffee", "Services positions saved as the role");
  assertEquals([await pool("T1"), await pool("T2"), await pool("T3")], [true, true, true]);
  // T3 leaves the group in PCO → removed on next sync, and out of the pool again
  groupMembers = { G1: ["T1"], TEAM: ["T2"] };
  assertEquals((await syncGroups(sql, CH, creds, fake)).removed, 1);
  assertEquals(await pool("T3"), false);
});

Deno.test("connector: pco_sync is admin-only", async () => {
  const mint = async (id: string) => {
    const t = "fwc_" + crypto.randomUUID().replaceAll("-", "") + crypto.randomUUID().replaceAll("-", "");
    await sql`insert into mcp_tokens (church_id, pastor_id, kind, token_hash) values (${CH}, ${id}, 'claude', ${await sha256Hex(t)})`;
    return t;
  };
  const handler = makeHandler(sql, { pcoFetch: fake, pcoCreds: creds });
  const call = async (tok: string) => (await (await handler(new Request("http://x/mcp", {
    method: "POST", headers: { authorization: `Bearer ${tok}`, "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "pco_sync", arguments: {} } }),
  }))).json()).result;
  const el = await call(await mint(ELISSA));
  assert(el.isError && /admin/.test(el.content[0].text));
  const roy = await call(await mint(ROY));
  assert(!roy.isError, roy.content[0].text);
  assertEquals(JSON.parse(roy.content[0].text).created, 3);
});
