// Connector tests against LOCAL Supabase (fake seed). Run: ops/test-mcp.sh
// Covers SPEC §16: per-pastor visibility through Claude, no send/approve/delete tools,
// every Claude write audited, consent and confirmation guards.
import postgres from "npm:postgres@3.4.7";
import { assert, assertEquals, assertMatch } from "jsr:@std/assert@1";
import { makeHandler, sha256Hex } from "./server.ts";
import { tools } from "./tools.ts";

const DB = Deno.env.get("LOCAL_DB_URL") ?? "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
if (!/127\.0\.0\.1|localhost/.test(DB)) throw new Error("Refusing to run tests against a non-local database");
const sql = postgres(DB, { max: 3, onnotice: () => {} });
// Fake church calendar for sync_calendar: a men's breakfast in 5 days, Marriage Night in 9.
const ics = (d: number, h: number) => new Date(Date.now() + d * 86400000).toISOString().slice(0, 10).replace(/-/g, "") + `T${String(h).padStart(2, "0")}0000Z`;
const FEED = `BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:mb-1\nSUMMARY:Men's Breakfast\nDTSTART:${ics(5, 13)}\nDTEND:${ics(5, 15)}\nEND:VEVENT\nBEGIN:VEVENT\nUID:mn-1\nSUMMARY:Marriage Night\nDTSTART:${ics(9, 23)}\nURL:https://example.test/mn\nEND:VEVENT\nEND:VCALENDAR`;
const handler = makeHandler(sql, { calFetch: async () => FEED });

const ROY = "00000000-0000-0000-0000-0000000000a1";
const ELISSA = "00000000-0000-0000-0000-0000000000a2";
const STAFF = "00000000-0000-0000-0000-0000000000a3";
const OTHER = "00000000-0000-0000-0000-0000000000b1";

async function mint(pastor: string): Promise<string> {
  const tok = "fwc_" + crypto.randomUUID().replaceAll("-", "") + crypto.randomUUID().replaceAll("-", "");
  await sql`insert into mcp_tokens (church_id, pastor_id, kind, token_hash)
            select church_id, id, 'claude', ${await sha256Hex(tok)} from pastors where id = ${pastor}`;
  return tok;
}
const tok: Record<string, string> = {};

let n = 0;
async function rpc(token: string | null, method: string, params: unknown = {}) {
  const res = await handler(new Request("http://x/functions/v1/mcp", {
    method: "POST",
    headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) },
    body: JSON.stringify({ jsonrpc: "2.0", id: ++n, method, params }),
  }));
  return { status: res.status, body: res.status === 202 ? null : await res.json() };
}
async function call(who: string, name: string, args: Record<string, unknown> = {}) {
  const { body } = await rpc(tok[who], "tools/call", { name, arguments: args });
  const r = body.result;
  if (!r) console.error(JSON.stringify(body));
  return { isError: !!r?.isError, text: r?.content?.[0]?.text as string, data: r?.isError ? null : JSON.parse(r.content[0].text) };
}

Deno.test.beforeAll(async () => {
  for (const [k, id] of Object.entries({ roy: ROY, elissa: ELISSA, staff: STAFF, other: OTHER })) tok[k] = await mint(id);
});
Deno.test.afterAll(async () => { await sql`delete from mcp_tokens`; await sql.end(); });

Deno.test("no token or a bad token is rejected", async () => {
  assertEquals((await rpc(null, "tools/list")).status, 401);
  assertEquals((await rpc("fwc_" + "0".repeat(64), "tools/list")).status, 401);
});

Deno.test("revoked token is rejected", async () => {
  const t = await mint(ROY);
  await sql`update mcp_tokens set revoked_at = now() where token_hash = ${await sha256Hex(t)}`;
  assertEquals((await rpc(t, "tools/list")).status, 401);
});

Deno.test("staff can't use the connector", async () => {
  assertEquals((await rpc(tok.staff, "tools/list")).status, 403);
});

Deno.test("token in the URL path works (for Claude custom connector URLs)", async () => {
  const res = await handler(new Request(`http://x/functions/v1/mcp/${tok.roy}`, {
    method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "ping" }),
  }));
  assertEquals(res.status, 200);
});

Deno.test("initialize negotiates version and names the pastor", async () => {
  const { body } = await rpc(tok.roy, "initialize", { protocolVersion: "2025-06-18", capabilities: {}, clientInfo: { name: "t", version: "1" } });
  assertEquals(body.result.protocolVersion, "2025-06-18");
  assertMatch(body.result.instructions, /Pastor Roy/);
});

Deno.test("no tool can send, approve, or delete", async () => {
  const { body } = await rpc(tok.roy, "tools/list");
  const names: string[] = body.result.tools.map((t: { name: string }) => t.name);
  assert(names.length >= 20, `expected many tools, got ${names.length}`);
  for (const n of names) assert(!/send|approve|delete|remove|submit/i.test(n), `forbidden tool: ${n}`);
});

Deno.test("Elissa's token can't read Roy's unshared care items; Roy's can", async () => {
  const roy = await call("roy", "get_person", { person: "Dave Demo" });
  assertEquals(roy.data.care.private_notes.length, 1);
  const el = await call("elissa", "get_person", { person: "Dave Demo" });
  assertEquals(el.data.care.private_notes.length, 0);
  const elPrayer = await call("elissa", "list_prayer", { status: "all" });
  assert(elPrayer.data.every((r: { person: string }) => r.person === "Paula Practice"), "Elissa sees only her prayer");
});

Deno.test("care reads through Claude are audited with via=claude", async () => {
  await sql`delete from audit_log where via = 'claude' and action = 'read'`;
  await call("roy", "list_prayer", { status: "all" });
  const [{ count }] = await sql`select count(*)::int from audit_log where via = 'claude' and action = 'read' and actor = ${ROY}`;
  assert(count >= 1);
});

Deno.test("every Claude write lands in audit_log as that pastor", async () => {
  const before = (await sql`select count(*)::int as c from audit_log where via = 'claude' and action <> 'read'`)[0].c;
  const pr = await call("roy", "add_prayer_request", { person: "Pete Practice", request: "test", check_back_on: "2027-01-05" });
  assert(!pr.isError, pr.text);
  await call("roy", "add_promise", { person: "Pete Practice", promise: "Coffee Thursday" });
  await call("roy", "log_contact", { person: "Pete Practice", channel: "call", direction: "out" });
  await call("roy", "add_note", { person: "Pete Practice", text: "Talked about work" });
  const after = (await sql`select count(*)::int as c from audit_log where via = 'claude' and action <> 'read' and actor = ${ROY}`)[0].c;
  assertEquals(after - before, 4);
  await sql`delete from prayer_requests where request = 'test'`;
  await sql`delete from promises where promise = 'Coffee Thursday'`;
  await sql`delete from contact_events where source = 'claude'`;
  await sql`delete from quick_notes where body = 'Talked about work'`;
});

Deno.test("ambiguous names return candidates instead of guessing", async () => {
  const r = await call("roy", "get_person", { person: "Practice" });
  assert(r.isError);
  assertMatch(r.text, /matches \d people/);
});

Deno.test("no notes consent → profile notes refused, family dates allowed", async () => {
  const r = await call("roy", "add_profile_item", { person: "Mark Mockup", kind: "interest", interest: "golf" });
  assert(r.isError); assertMatch(r.text, /consent/);
  const f = await call("roy", "add_profile_item", { person: "Mark Mockup", kind: "family", relation: "daughter", name: "Mia", birthdate: "2014-05-01" });
  assert(!f.isError, f.text);
  await sql`delete from relationships where name = 'Mia'`;
});

Deno.test("status change needs confirmation", async () => {
  const r = await call("roy", "update_person", { person: "Mark Mockup", status: "left" });
  assert(r.isError); assertMatch(r.text, /confirmed=true/);
  const ok = await call("roy", "update_person", { person: "Mark Mockup", path_stage: "connect" });
  assert(!ok.isError, ok.text);
});

Deno.test("Elissa can't edit Roy's prayer request through Claude", async () => {
  const [pr] = await sql`select id from prayer_requests where author_pastor = ${ROY} limit 1`;
  const r = await call("elissa", "mark_prayer_answered", { id: pr.id, how_god_provided: "x" });
  assert(r.isError);
});

Deno.test("another church can't see or reach Freeway people", async () => {
  const s = await call("other", "search_people", { query: "Pete" });
  assertEquals(s.data.length, 0);
  const g = await call("other", "get_person", { person: "00000000-0000-0000-0000-000000000001" });
  assert(g.isError);
});

Deno.test("quick notes: unfiled list and filing", async () => {
  const add = await call("roy", "add_note", { text: "Ran into someone at the hardware store" });
  const list = await call("roy", "list_unfiled_notes");
  assert(list.data.some((n: { id: string }) => n.id === add.data.saved));
  const el = await call("elissa", "list_unfiled_notes");
  assert(!el.data.some((n: { id: string }) => n.id === add.data.saved), "Elissa can't see Roy's notes");
  const f = await call("roy", "file_note", { note_id: add.data.saved, person: "Pete Practice" });
  assert(!f.isError, f.text);
  await sql`delete from quick_notes where id = ${add.data.saved}`;
});

Deno.test("list_candidates never includes minors", async () => {
  const r = await call("roy", "list_candidates", { scope: "all" });
  assert(!r.data.some((p: { name: string }) => p.name.startsWith("Parker") || p.name.startsWith("Penny")));
  assert(r.data.some((p: { name: string; waiting_on_you: boolean }) => p.name === "Dave Demo" && p.waiting_on_you));
});

Deno.test("today: flagged texts pinned, a reply alone isn't, picks stable for the day, never under-16s", async () => {
  await sql`delete from daily_picks`;
  const a = await call("roy", "get_today");
  assert(!a.isError, a.text);
  const pinned = (r: typeof a) => r.data.items.filter((i: { section: string }) => i.section === "pinned").map((i: { name: string }) => i.name);
  assert(!pinned(a).includes("Dave Demo"), "texting back doesn't pin anyone");
  assert(!a.data.items.some((i: { name: string }) => i.name.startsWith("Penny")));
  const b = await call("roy", "get_today");
  assertEquals(JSON.stringify(b.data.items), JSON.stringify(a.data.items), "same list on reopen");
  await sql`insert into care_flags (church_id, person_id, author_pastor, topic, occurred_at)
    select p.church_id, p.id, ps.id, 'hospital', now() from people p, pastors ps
    where p.first_name = 'Dave' and p.last_name = 'Demo' and ps.id = '00000000-0000-0000-0000-0000000000a1'`;
  const f = await call("roy", "get_today");
  await sql`delete from care_flags`;
  assert(pinned(f).includes("Dave Demo"), f.text);
  assert(f.text.includes("mentioned the hospital"), f.text);
  await sql`delete from daily_picks`;
});

Deno.test("rough age: a guess is a minor's age, never a birthday", async () => {
  const gary = "00000000-0000-0000-0000-000000000010";
  await sql`update people set birthdate = null where id = ${gary}`;
  try {
    const r = await call("roy", "update_person", { person: "Gary Guest", rough_age: 4 });
    assert(!r.isError, r.text);
    const p = await call("roy", "get_person", { person: gary, include_care: false });
    assertEquals([p.data.basics.age, p.data.basics.age_is_estimate, p.data.basics.birthdate], [4, true, null], p.text);
    const u = await call("roy", "update_person", { person: gary, under_16: true });
    assert(!u.isError, u.text);
    const q = await call("roy", "get_person", { person: gary, include_care: false });
    assertEquals([q.data.basics.age, q.data.basics.birthdate], ["under 16, exact age unknown", null], q.text);
    const real = await call("roy", "update_person", { person: "Mark Mockup", rough_age: 4 });
    assert(real.isError, "a real birthday is never overwritten");
  } finally { await sql`update people set birthdate = '1990-04-04', estimated_birthdate = null, kid_age_unknown = false where id = ${gary}`; }
});

Deno.test("flags sent as text are honored, unclear ones refused", async () => {
  const ollie = "00000000-0000-0000-0000-000000000013";
  try {
    const r = await call("roy", "update_person", { person: ollie, exclude_from_care: "true", confirmed: true });
    assert(!r.isError, r.text);
    assertEquals((await sql`select exclude_from_care as x from people where id = ${ollie}`)[0].x, true);
    assert((await call("roy", "update_person", { person: ollie, do_not_text: "yep" })).isError);
  } finally { await sql`update people set exclude_from_care = false where id = ${ollie}`; }
});

Deno.test("my_list: on and off need a yes; adding leaves them in the swipe deck", async () => {
  const [{ id }] = await sql`insert into people (church_id, first_name, last_name, pco_id) values ('00000000-0000-0000-0000-00000000c001', 'Blake', 'Blankgender', 'TLIST') returning id`;
  const row = async () => (await sql`select assigned_pastor is not null as mine, gender, list_decided_at is not null as decided, in_care_pool(p) as pool from people p where id = ${id}`)[0];
  try {
    assert((await call("roy", "update_person", { person: id, my_list: true })).isError, "needs confirmed");
    const on = await call("roy", "update_person", { person: id, my_list: "true", confirmed: true });
    assert(!on.isError, on.text);
    assertEquals({ ...(await row()) }, { mine: true, gender: "m", decided: false, pool: true });
    assert(!(await call("roy", "update_person", { person: id, my_list: false, confirmed: true })).isError);
    assertEquals([(await row()).mine, (await row()).decided], [false, true]);
  } finally { await sql`delete from people where id = ${id}`; }
});

Deno.test("care_pool_summary counts people", async () => {
  const r = await call("roy", "care_pool_summary");
  assert(!r.isError && r.data.in_pool > 0 && r.data.on_my_list > 0 && r.data.still_to_sort > 0, r.text);
});

Deno.test("set_daily_picks rejects robotic openers and saves good ones", async () => {
  await sql`delete from daily_picks`;
  const bad = await call("roy", "set_daily_picks", { picks: [{ person: "Mark Mockup", reason: "test", opener: "Just wanted to reach out — how are you?" }] });
  assert(bad.isError && /Rewrite/.test(bad.text), bad.text);
  assertEquals((await sql`select count(*)::int as n from daily_picks`)[0].n, 0, "nothing saved");
  const ok = await call("roy", "set_daily_picks", { picks: [{ person: "Mark Mockup", reason: "test", opener: "hey man, how's the new job treating you?" }] });
  assert(!ok.isError, ok.text);
  const t = await call("roy", "get_today");
  assert(t.data.items.some((i: { name: string; opener: string }) => i.name === "Mark Mockup" && i.opener?.startsWith("hey man")));
  await sql`delete from daily_picks`;
});

Deno.test("voice profile is the pastor's own; Elissa can't see Roy's", async () => {
  const s = await call("roy", "update_voice_profile", { profile_md: "short, lowercase, no emoji", add_samples: ["hey man", "you good?"] });
  assertEquals(s.data.samples, 2);
  assertEquals((await call("roy", "get_voice_profile")).data.profile_md, "short, lowercase, no emoji");
  assertEquals((await call("elissa", "get_voice_profile")).data.profile_md, null);
  const c = await call("roy", "check_draft", { text: "Hey Mark, how are you?" });
  assert(!c.data.ok && c.data.problems.some((p: string) => /lowercase/.test(p)));
  await call("roy", "record_draft_edit", { original: "Hey Mark", edited: "hey man" });
  assertEquals((await call("elissa", "get_voice_profile")).data.recent_edits, undefined);
  await sql`delete from voice_profiles`; await sql`delete from draft_edits`;
});

Deno.test("batches: Claude drafts with checks, can't send; non-admin can't see", async () => {
  const c = await call("roy", "create_batch", { name: "Test Christmas", occasion: "christmas_eve" });
  assert(!c.isError, c.text);
  const bad = await call("roy", "add_drafts", { batch: "Test Christmas", drafts: [
    { person: "Frank Fixture", body: "hey man you coming thursday?" },
    { person: "Rita Regular", body: "hey man you coming thursday night?" },
  ] });
  assert(bad.isError && /first|start/.test(bad.text), bad.text);
  const robotic = await call("roy", "add_drafts", { batch: "Test Christmas", drafts: [{ person: "Frank Fixture", body: "Just wanted to reach out — come Thursday" }] });
  assert(robotic.isError && /Rewrite/.test(robotic.text), robotic.text);
  const minor = await call("roy", "add_drafts", { batch: "Test Christmas", drafts: [{ person: "Parker Practice", body: "you coming thursday?" }] });
  assert(minor.isError, "minor solo draft refused");
  const ok = await call("roy", "add_drafts", { batch: "Test Christmas", drafts: [
    { person: "Frank Fixture", body: "you coming christmas eve?" },
    { thread: "Pete & Paula", body: "pete, paula, save you two a seat thursday?" },
  ] });
  assert(!ok.isError, ok.text);
  const f = await call("roy", "finish_drafting", { batch: "Test Christmas" });
  assert(!f.isError, f.text);
  const g = await call("roy", "get_batch", { batch: "Test Christmas" });
  assertEquals(g.data.status, "review");
  assert(g.data.drafts.every((d: { status: string }) => d.status === "pending"), "nothing approved by Claude");
  const el = await call("elissa", "list_batches");
  assertEquals(el.data.length, 0);
  await sql`delete from batches`;
});

Deno.test("Wednesday summary: data, save, combined is admin-only", async () => {
  const p = await call("roy", "add_prayer_request", { person: "Pete Practice", request: "new job", category: "work" });
  assert(!p.isError, p.text);
  const d = await call("roy", "get_summary_data", {});
  assert(!d.isError, d.text);
  assert(Array.isArray(d.data.prayer_themes_30_days) && d.data.prayer_themes_30_days.some((t: { category: string }) => t.category === "work"));
  assert(!JSON.stringify(d.data.prayer_themes_30_days).includes("new job"), "themes carry no request text");
  const ch = await call("roy", "get_summary_data", { scope: "church" });
  assertEquals(ch.data.pastors.length, 2);
  assert((await call("elissa", "get_summary_data", { scope: "church" })).isError);
  assert(!(await call("roy", "save_summary", { body_md: "# week" })).isError);
  assert(!(await call("roy", "save_summary", { body_md: "# week v2" })).isError, "same week overwrites");
  assert(!(await call("roy", "save_summary", { body_md: "# church", combined: true })).isError);
  assert((await call("elissa", "save_summary", { body_md: "x", combined: true })).isError);
  const rows = await sql`select pastor_id, body_md from weekly_summaries order by body_md`;
  assertEquals(rows.map((r) => r.body_md), ["# church", "# week v2"]);
  await sql`delete from weekly_summaries`; await sql`delete from prayer_requests where request = 'new job'`;
});

Deno.test("rest: day off and time off are the pastor's own", async () => {
  await sql`delete from pastor_rest`;
  const d = await call("roy", "set_day_off", { day: "friday" });
  assert(!d.isError, d.text);
  const v = await call("roy", "add_time_off", { starts_on: "2030-07-01", ends_on: "2030-07-10", note: "vacation" });
  assert(!v.isError, v.text);
  const l = await call("roy", "list_time_off");
  assertEquals(l.data.rest.length, 2);
  assertEquals((await call("elissa", "list_time_off")).data.rest.length, 0);
  assert((await call("roy", "add_time_off", { starts_on: "2030-07-10", ends_on: "2030-07-01" })).isError);
  await sql`delete from pastor_rest`;
});

Deno.test("Care Level + Paul/Timothy", async () => {
  const counts = await call("roy", "list_by_care_level", {});
  assert(!counts.isError, counts.text);
  assert(counts.data.length > 0);
  const pete = await call("roy", "care_level", { person: "Pete Practice" });
  assert(!pete.isError, pete.text);
  assert(pete.data.reasons.length > 0, "always explains itself");
  const o = await call("roy", "override_care_level", { person: "Rita Regular", level: 3, reason: "knows something" });
  assert(!o.isError, o.text);
  assertEquals(o.data.band, "outreach");
  assert((await call("roy", "override_care_level", { person: "Rita Regular", level: 3, reason: "" })).isError, "reason required");
  assert(!(await call("roy", "override_care_level", { person: "Rita Regular", level: null, reason: "clear" })).isError);

  assert((await call("roy", "start_mentorship", { paul: "Paula Practice", timothy: "Frank Fixture" })).isError, "same gender by default");
  const s = await call("roy", "start_mentorship", { paul: "Dave Demo", timothy: "Frank Fixture", focus: "new believer" });
  assert(!s.isError, s.text);
  const g = await call("roy", "get_mentorships", { person: "Frank Fixture" });
  assertEquals(g.data[0].role, "their_paul");
  assert(!(await call("roy", "log_mentor_meeting", { mentorship_id: s.data.id })).isError);
  const sug = await call("roy", "suggest_mentor", { person: "Mark Mockup" });
  assert(!sug.isError, sug.text);
  const e = await call("roy", "end_mentorship", { mentorship_id: s.data.id, outcome: "completed" });
  assert(!e.isError, e.text);
  await sql`delete from mentorships`;
  await sql`update care_levels set override_level = null, override_until = null`;
});

Deno.test("Connectedness rings: read, movement, override; no vibe tool", async () => {
  const c = await call("roy", "list_by_ring", {});
  assert(!c.isError, c.text);
  const d = await call("roy", "connectedness", { person: "Dave Demo" });
  assert(!d.isError, d.text);
  assertEquals(d.data.ring, "core");
  assert(!(await call("roy", "ring_movement", {})).isError);
  const o = await call("roy", "override_ring", { person: "Mark Mockup", ring: "connected", reason: "new on the team" });
  assert(!o.isError, o.text);
  assertEquals(o.data.ring, "connected");
  assert((await call("roy", "override_ring", { person: "Mark Mockup", ring: "core", reason: "" })).isError);
  assert(!(await call("roy", "override_ring", { person: "Mark Mockup", ring: null, reason: "clear" })).isError);
  assert(!tools.some((t) => /vibe/.test(t.name)), "Claude has no vibe tool");
});

Deno.test("Network: overview, out of reach, introductions, next steps", async () => {
  const o = await call("roy", "network_overview", {});
  assert(!o.isError, o.text);
  assert(Array.isArray(o.data.available_pauls));
  const r = await call("roy", "out_of_reach", { gender: "m" });
  assert(!r.isError, r.text);
  assert(r.data.every((x: { gender: string }) => x.gender === "m"));
  const i = await call("roy", "suggest_introductions", {});
  assert(!i.isError, i.text);
  assert(!(await call("roy", "suggest_timothys", { person: "Dave Demo" })).isError);
  const n = await call("roy", "suggest_next_step", { person: "Mark Mockup" });
  assert(!n.isError, n.text);
  assert(typeof n.data.suggestion === "string");
  const s = await call("roy", "get_summary_data", {});
  assert(Array.isArray(s.data.introductions), "Wednesday summary carries introductions");
});

Deno.test("Events: feed, tag, who to invite, invites, follow-ups", async () => {
  await sql`delete from church_events`;
  assert((await call("elissa", "set_calendar_feed", { url: "https://example.test/cal.ics" })).isError, "admin only");
  assert(!(await call("roy", "set_calendar_feed", { url: "webcal://example.test/cal.ics" })).isError);
  const s = await call("roy", "sync_calendar");
  assert(!s.isError, s.text);
  assertEquals(s.data.created, 2);
  assertEquals(s.data.untagged.length, 2);
  assertEquals((await call("roy", "sync_calendar")).data.updated, 2, "re-sync updates, no duplicates");
  assert((await call("elissa", "tag_event", { event: "Men's Breakfast", audience: ["men"] })).isError, "only admin tags");
  await sql`insert into church_events (church_id, source, source_id, title, starts_at)
            values ('00000000-0000-0000-0000-00000000c001', 'manual', 'mb-next', 'Men''s Breakfast', now() + interval '40 days')`;
  const t = await call("roy", "tag_event", { event: "Men's Breakfast", audience: ["men"], kind: "social" });
  assert(!t.isError, t.text);
  assertEquals(t.data.events_tagged, 2, "recurring: every Men's Breakfast is tagged");
  const [nx] = await sql`select audience from church_events where source_id = 'mb-next'`;
  assertEquals(nx.audience, ["men"]);
  await sql`delete from church_events where source = 'ical' and title = 'Men''s Breakfast'`;
  assert(!(await call("roy", "sync_calendar")).isError);
  const [re] = await sql`select audience, kind from church_events where source = 'ical' and title = 'Men''s Breakfast'`;
  assertEquals([re.audience, re.kind], [["men"], "social"], "new occurrences inherit the tag");
  const w = await call("roy", "who_should_i_invite", { event: "Men's Breakfast" });
  assert(!w.isError, w.text);
  assert(w.data.people.length > 0);
  const first = w.data.people[0].name;
  assert(!(await call("roy", "log_event_invite", { event: "Men's Breakfast", people: [first] })).isError);
  const w2 = await call("roy", "who_should_i_invite", { event: "Men's Breakfast" });
  assert(!w2.data.people.some((p: { name: string }) => p.name === first), "invited this week → not again");
  assert(!(await call("roy", "boost_event", { event: "Marriage Night", level: 2 })).isError);
  const l = await call("roy", "list_events", { days: 14 });
  assertEquals(l.data.length, 2);
  assert(!(await call("elissa", "mark_event_attendance", { event: "Men's Breakfast", people: ["Pete Practice"], status: "attended" })).isError, "any pastor can mark");
  assert(!(await call("roy", "event_followups")).isError);
  const b = await call("roy", "create_batch_from_event", { event: "Marriage Night" });
  assert(!b.isError, b.text);
  assert((await call("elissa", "create_batch_from_event", { event: "Marriage Night" })).isError);
  await sql`delete from batches`; await sql`delete from church_events`; await sql`update churches set calendar_ical_url = null`;
});

Deno.test("My circle is private; care tasks with volunteers", async () => {
  assert(!(await call("roy", "add_to_my_circle", { name: "Jim A.", relation: "accountability", rhythm_days: 14 })).isError);
  assert(!(await call("roy", "my_rhythm", { label: "date night", every_days: 7 })).isError);
  const m = await call("roy", "my_circle");
  assert(m.data.due.length >= 2, m.text);
  assertEquals((await call("elissa", "my_circle")).data.circle.length, 0, "Elissa can't see Roy's circle");
  assert(!(await call("roy", "log_circle_contact", { name: "Jim", asked_about_me: true })).isError);
  assert(!(await call("roy", "my_rhythm", { label: "date night", done: true })).isError);
  assertEquals((await call("roy", "my_circle")).data.due.length, 0);

  assert(!(await call("roy", "set_care_volunteer", { person: "Dave Demo", willing: true, skills: ["meals"] })).isError);
  const day = (n: number) => new Date(Date.now() + n * 86400000).toISOString().slice(0, 10);
  const t = await call("roy", "create_care_task", { person: "Frank Fixture", kind: "meal_train", title: "Meals for Frank after surgery", details: "no nuts", dates: [day(1), day(3)] });
  assert(!t.isError, t.text);
  const sv = await call("roy", "suggest_volunteers", { task: "Meals for Frank" });
  assertEquals(sv.data.people[0].name, "Dave Demo");
  const l = await call("roy", "list_care_tasks");
  const slot = l.data[0].slots[0].slot_id;
  assert(!(await call("roy", "update_care_slot", { slot_id: slot, volunteer: "Dave Demo", status: "yes" })).isError);
  await sql`delete from care_tasks`; await sql`delete from my_circle`; await sql`delete from my_rhythms`; await sql`delete from asked_about_me`;
  await sql`update people set care_volunteer = false, volunteer_skills = '{}'`;
});

Deno.test("Prayer team needs permission; meetings; milestones", async () => {
  const p = await call("roy", "add_prayer_request", { person: "Pete Practice", request: "new job" });
  assert(!p.isError, p.text);
  const id = (await sql`select id from prayer_requests where request = 'new job'`)[0].id;
  assert(!(await call("roy", "add_prayer_team_member", { name: "Joan", phone: "+15550199001" })).isError);
  assert((await call("elissa", "add_prayer_team_member", { name: "X" })).isError, "admin only");
  // Added by nickname without contact, then fixed by linking the directory person: one entry, contact from people.
  await sql`update people set phone_e164 = '+15550199002' where first_name = 'Frank' and last_name = 'Fixture'`;
  assert(!(await call("roy", "add_prayer_team_member", { name: "Frankie F" })).isError);
  const fx = await call("roy", "add_prayer_team_member", { name: "Frankie F", person: "Frank Fixture" });
  assert(!fx.isError, fx.text);
  assert(fx.data.updated_existing && fx.data.has_phone && fx.data.name === "Frank Fixture", fx.text);
  assertEquals((await sql`select count(*)::int as n from prayer_team where name in ('Frankie F','Frank Fixture')`)[0].n, 1);
  assert((await call("roy", "share_with_prayer_team", { prayer_id: id, privacy: "first_name", permission_confirmed: false })).isError, "needs permission");
  const s = await call("roy", "share_with_prayer_team", { prayer_id: id, privacy: "first_name", permission_confirmed: true });
  assert(!s.isError, s.text);
  assertEquals(s.data.text_shared, "Please pray: Pete — new job");
  assert((await call("elissa", "share_with_prayer_team", { prayer_id: id, privacy: "anonymous", permission_confirmed: true })).isError, "not Elissa's");
  assert((await call("roy", "prayer_team_digest")).data.digest.includes("new job"));
  const m = await call("roy", "log_meeting", { person: "Frank Fixture", kind: "coffee", place: "Biggby" });
  assert(!m.isError, m.text);
  assert(!(await call("roy", "milestones_upcoming", {})).isError);
  const sum = await call("roy", "get_summary_data", {});
  assert(Array.isArray(sum.data.milestones_next_14_days));
  await sql`delete from prayer_team`; await sql`delete from meetings`; await sql`delete from prayer_requests where request = 'new job'`;
});

Deno.test("Family ministry: kids pastor sees only family tools and their families", async () => {
  const KARA = "00000000-0000-0000-0000-0000000000a5";
  await sql`insert into auth.users (id, instance_id, aud, role, email) values (${KARA}, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'kids@example.test')`;
  await sql`insert into pastors (id, church_id, name, role) values (${KARA}, '00000000-0000-0000-0000-00000000c001', 'Kara Kids', 'children_pastor')`;
  tok.kara = await mint(KARA);
  try {
    const list = (await rpc(tok.kara, "tools/list")).body.result.tools.map((t: { name: string }) => t.name);
    assert(list.includes("today_families") && !list.includes("search_people") && !list.includes("care_level"), list.join(","));
    assert(!(await rpc(tok.roy, "tools/list")).body.result.tools.some((t: { name: string }) => t.name === "today_families"));
    assertEquals((await rpc(tok.kara, "tools/call", { name: "get_person", arguments: { person: "Dave Demo" } })).body.error?.code, -32602, "pastor tools are hidden");
    const init = await rpc(tok.kara, "initialize", { protocolVersion: "2025-06-18" });
    assertMatch(init.body.result.instructions, /Never text a child/);

    const fams = await call("kara", "list_families");
    assertEquals(fams.data.length, 1, fams.text);
    const f = await call("kara", "get_family", { family: "Penny" });
    assertEquals(f.data.family, "Pete & Paula Practice", f.text);
    assert((await call("kara", "get_family", { family: "Dave" })).isError, "Dave's family is out of range");
    assert(!(await call("kara", "add_child_note", { child: "Penny", body: "Memory verse Joshua 1:9", kind: "working_on" })).isError);
    assert(!(await call("kara", "add_child_milestone", { child: "Penny", kind: "first_serve" })).isError);
    assert(!(await call("kara", "set_family_rhythm", { days: 14 })).isError);
    assert((await call("kara", "today_families")).data.length <= 3);

    const cue = await call("kara", "create_parent_cue", { story: "Daniel", big_idea: "God is with us", question: "When were you brave?" });
    assertEquals(cue.data.write_for.length, 1, cue.text);
    const d = await call("kara", "add_parent_cue_drafts", { drafts: [{ family: "Practice", body: "Pete, Sunday Penny heard about Daniel. Ask her at dinner when she was brave this week." }] });
    assert(!d.isError, d.text);
    assertEquals((await call("kara", "get_parent_cue")).data.drafts.length, 1);
    assert(!(await call("kara", "finish_parent_cue")).isError);
    assert(!(await call("kara", "log_family_contact", { family: "Practice", channel: "sms" })).isError);
    assert(!(await call("kara", "flag_for_pastor", { family: "Practice", reason: "Asked about baptism for Penny" })).isError);
    const [{ n }] = await sql`select count(*)::int as n from audit_log where via = 'claude' and table_name = 'child_notes' and actor = ${KARA}`;
    assert(n >= 1, "child note write audited as Claude");
  } finally {
    await sql`delete from batches where created_by = ${KARA}`; await sql`delete from parent_cues`; await sql`delete from child_notes`;
    await sql`delete from family_handoffs`; await sql`delete from child_milestones`; await sql`delete from contact_events where pastor_id = ${KARA}`;
    await sql`update people set first_served_on = null where id = '00000000-0000-0000-0000-000000000004'`;
    await sql`delete from mcp_tokens where pastor_id = ${KARA}`; await sql`delete from family_ministry`;
    await sql`delete from pastors where id = ${KARA}`; await sql`delete from auth.users where id = ${KARA}`;
  }
});

Deno.test("Leader care, thank-you batch, board snapshot", async () => {
  await sql`update groups set leader_person_id = '00000000-0000-0000-0000-000000000005' where id = '00000000-0000-0000-0000-0000000000e1'`;
  try {
    const l = await call("roy", "leader_care");
    assert(l.data.some((x: { name: string; signals: string[] }) => x.name === "Dave Demo" && x.signals.length > 0), l.text);
    assert((await call("roy", "get_summary_data", {})).data.leaders_might_be_carrying_a_lot.length >= 1);
    const t = await call("roy", "create_leader_thankyou");
    assert(!t.isError && t.data.leaders.length >= 1, t.text);
    assert((await call("elissa", "create_leader_thankyou")).isError, "admin only");
    const b = await call("roy", "board_snapshot", {});
    assert(!b.isError && "people_with_a_paul" in b.data, b.text);
    assert(!/Dave|Pete|Paula/.test(b.text), "no names on the board snapshot");
    assert((await call("elissa", "board_snapshot", {})).isError, "admin only");
  } finally {
    await sql`update groups set leader_person_id = null`;
    await sql`delete from batches where occasion = 'leader_thankyou'`; await sql`delete from board_snapshots`;
  }
});

Deno.test("Comms rhythm: big message, plan, email and stage checks, Claude can't send", async () => {
  try {
    const month = new Date().toISOString().slice(0, 10);
    assert(!(await call("roy", "set_big_message", { month, message: "Breakthrough Month", series: "Breakthrough" })).isError);
    assert((await call("elissa", "set_big_message", { month, message: "x" })).isError, "admin only");
    const g = await call("roy", "get_comms_week", {});
    assert(!g.isError && g.data.data.week_of, g.text);
    assert(!(await call("roy", "plan_comms_week", { big_message_angle: "Pray bold this week", email_theme: "answered prayer" })).isError);
    const bad = await call("roy", "draft_email", { subject: "Freeway Weekly", body_md: "Hi all.", kind: "event" });
    assert(bad.isError && /generic/.test(bad.text), bad.text);
    const body = "Friends, " + Array(170).fill("story").join(" ") + "\nOne next step: reply to my text this week. Everything else is on the calendar: {calendar}";
    const ok = await call("roy", "draft_email", { subject: "What 40 of you are praying for", body_md: body, kind: "story" });
    assert(!ok.isError, ok.text);
    assert((await call("roy", "draft_stage_line", { line: "Camp; breakfast; serve team; kids night. Sign up. Now. Today." })).isError);
    assert(!(await call("roy", "draft_stage_line", { line: "If you want to be part of Breakthrough Month, you'll get a text from me this week, just reply." })).isError);
    const [w] = await sql`select email_status from comms_weeks`;
    assertEquals(w.email_status, "draft", "Claude never approves or sends the email");
    assert(!(await call("roy", "record_email_stats", { week: month, recipients: 200, opens: 90, clicks: 12 })).isError);
    assert(!(await call("roy", "testimony_candidates", {})).isError);
  } finally {
    await sql`delete from comms_weeks`; await sql`delete from comms_months`;
  }
});

Deno.test("Pushes: plan, launch with personal links, file responses, follow-ups, close", async () => {
  try {
    const day = (n: number) => new Date(Date.now() + n * 86400000).toISOString().slice(0, 10);
    const cp = await call("roy", "create_push", { name: "Breakthrough Month", slug: "breakthrough", starts_on: day(0), ends_on: day(30),
      ask: "What's your breakthrough prayer?", response_kind: "prayer", form: [{ id: "prayer", type: "prayer", label: "What are you believing God for?" }] });
    assert(!cp.isError, cp.text);
    assert((await call("elissa", "create_push", { name: "x", slug: "xyz", starts_on: day(0), ends_on: day(1), ask: "x", response_kind: "signup" })).isError);
    const l = await call("roy", "launch_push", { push: "Breakthrough" });
    assert(!l.isError && l.data.audience > 0, l.text);
    const noPage = await call("roy", "add_drafts", { batch: l.data.batch, drafts: [{ person: "Pete Practice", body: "Pete, what's one thing you're believing God for? {link}" }] });
    assert(noPage.isError && /hosted/.test(noPage.text), noPage.text);
    assert(!(await call("roy", "set_push_page_url", { url: "https://care.example.test/push/" })).isError);
    const d = await call("roy", "add_drafts", { batch: l.data.batch, drafts: [{ person: "Pete Practice", body: "Pete, what's one thing you're believing God for? {link}" }] });
    assert(!d.isError, d.text);
    const [dr] = await sql`select body from drafts where person_id = '00000000-0000-0000-0000-000000000001' and body like '%care.example.test%'`;
    assert(dr && !dr.body.includes("{link}"), "link filled in server-side");
    const r = await call("roy", "record_push_response", { push: "Breakthrough", person: "Pete Practice", text: "A new job by spring" });
    assert(!r.isError && r.data.filed === "prayer", r.text);
    assert(!(await call("roy", "push_status", { push: "Breakthrough" })).isError);
    assert(!(await call("roy", "push_picks")).isError);
    assert(!(await call("roy", "push_followups")).isError);
    const s = await call("roy", "close_push", { push: "Breakthrough" });
    assertEquals(s.data.prayers.filed, 1, s.text);
    const step = await call("roy", "sermon_next_step", { step: "choose one step of generosity", money_topic: true });
    assert(!step.isError && step.data.batch, step.text);
  } finally {
    await sql`delete from prayer_requests where push_id is not null`; await sql`delete from commitments where push_id is not null`;
    await sql`delete from batches where occasion like 'push:%'`; await sql`delete from pushes`;
    await sql`update churches set push_page_url = null`;
  }
});

Deno.test("Integrations: calendar meetings, board items, PCO guest workflow", async () => {
  const posted: string[] = [];
  const h2 = makeHandler(sql, { pcoCreds: { appId: "a", secret: "b" }, pcoFetch: async (url: string, init: RequestInit) => {
    posted.push(url + " " + init.body); return new Response(JSON.stringify({ data: { id: "card1" } }), { status: 201 }); } });
  const call2 = async (name: string, args: Record<string, unknown>) => {
    const res = await h2(new Request("http://x/functions/v1/mcp", { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${tok.roy}` },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }) }));
    const r = (await res.json()).result; return { isError: !!r.isError, text: r.content[0].text, data: r.isError ? null : JSON.parse(r.content[0].text) };
  };
  try {
    const iso = (h: number) => new Date(Date.now() + h * 3600000).toISOString();
    const s = await call("roy", "sync_calendar_meetings", { events: [
      { id: "g1", title: "Coffee with Mark Mockup", start: iso(-26), end: iso(-25) },
      { id: "g2", title: "Lunch w/ Frank", start: iso(48), end: iso(49) },
      { id: "g3", title: "Dentist", start: iso(-5) }] });
    assert(!s.isError, s.text);
    assertEquals(s.data.held.length, 1, s.text); assertEquals(s.data.planned.length, 1, s.text); assertEquals(s.data.unmatched_events, 1);
    const again = await call("roy", "sync_calendar_meetings", { events: [{ id: "g1", title: "Coffee with Mark Mockup", start: iso(-26), end: iso(-25) }] });
    assertEquals(again.data.held.length, 0, "already synced");
    const [sn] = await sql`select reason from snoozes where person_id = '00000000-0000-0000-0000-000000000011'`;
    assertEquals(sn?.reason, "meeting planned", "planned meeting quiets picks");
    const b = await call("roy", "board_items");
    assert(!b.isError && Array.isArray(b.data), b.text);

    await sql`update people set first_visit_on = current_date - 50, pco_id = 'pco-sally' where id = '00000000-0000-0000-0000-000000000009'`;
    const dry = await call2("pco_guest_workflow", { workflow_id: "123", dry_run: true });
    assert(dry.data.would_add.some((g: { name: string }) => g.name === "Sally Sample"), dry.text);
    const run = await call2("pco_guest_workflow", {});
    assert(run.data.added.includes("Sally Sample") && posted[0].includes("/workflows/123/cards") && posted[0].includes("pco-sally"), run.text);
    assertEquals((await call2("pco_guest_workflow", {})).data.added.length, 0, "each guest once");
  } finally {
    await sql`delete from meetings where source = 'calendar'`; await sql`delete from snoozes`; await sql`delete from pco_workflow_cards`;
    await sql`delete from contact_events where source = 'manual' and channel = 'in_person'`;
    await sql`update people set first_visit_on = current_date - 10, pco_id = null where id = '00000000-0000-0000-0000-000000000009'`;
    await sql`update churches set pco_guest_workflow_id = null`;
  }
});

Deno.test("Muse token: only add_signal, write-only; admin confirms", async () => {
  const [{ t }] = await sql`select issue_muse_token('Muse test', '00000000-0000-0000-0000-00000000c001') as t`;
  try {
    const list = (await rpc(t, "tools/list")).body.result.tools;
    assertEquals(list.map((x: { name: string }) => x.name), ["add_signal"]);
    const bad = await rpc(t, "tools/call", { name: "add_signal", arguments: { name: "Pete Practice", event_type: "new_job", post_text: "secret stuff" } });
    assert(bad.body.result.isError, "extra fields refused");
    assertEquals((await rpc(t, "tools/call", { name: "search_people", arguments: { query: "Pete" } })).body.error.code, -32602);
    const ok = await rpc(t, "tools/call", { name: "add_signal", arguments: { name: "Pete Practice", event_type: "new_job", event_date: "2026-12-01", source_url: "https://example.test/p/1" } });
    assert(!ok.body.result.isError, JSON.stringify(ok.body));
    const p = await call("roy", "list_pending_signals");
    assertEquals(p.data[0].suggested_person, "Pete Practice", p.text);
    assert((await call("elissa", "list_pending_signals")).data.length === 0, "admin only");
    const c = await call("roy", "confirm_signal", { signal_id: p.data[0].id });
    assert(!c.isError, c.text);
    const [le] = await sql`select source, source_url from life_events where id = ${c.data.life_event}`;
    assertEquals(le.source, "muse");
    // Photos: saved through the store, carried to the life event on confirm, swept after dismiss.
    const saved: string[] = [], removed: string[] = [];
    const hp = makeHandler(sql, { photos: { save: async (ch, u) => { assert(u.startsWith("https://")); const p = `${ch}/x${saved.length}.jpg`; saved.push(p); return p; },
                                            remove: async (ps) => { removed.push(...ps); } } });
    const callP = (args: Record<string, unknown>) => hp(new Request("http://x/mcp", { method: "POST", headers: { authorization: `Bearer ${t}` },
      body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "add_signal", arguments: args } }) })).then((r) => r.json());
    const ph = await callP({ name: "Pete Practice", event_type: "baby", photo_url: "https://cdn.example.test/a.jpg" });
    assert(ph.result.content[0].text.includes("Photo saved"), JSON.stringify(ph));
    const [ps] = await sql`select id, photo_path from pending_signals where event_type = 'baby'`;
    assertEquals(ps.photo_path, saved[0]);
    await callP({ name: "Pete Practice", event_type: "move", photo_url: "https://cdn.example.test/b.jpg" });
    const p2 = (await call("roy", "list_pending_signals")).data;
    const baby = p2.find((x: { event_type: string }) => x.event_type === "baby"), move = p2.find((x: { event_type: string }) => x.event_type === "move");
    const cb = await call("roy", "confirm_signal", { signal_id: baby.id });
    assertEquals((await sql`select photo_path from life_events where id = ${cb.data.life_event}`)[0].photo_path, saved[0]);
    assert(!(await call("roy", "dismiss_signal", { signal_id: move.id })).isError);
    await sql`insert into storage.objects (bucket_id, name, created_at) values ('signal-photos', ${saved[1]}, now() - interval '1 hour'),
                                                                        ('signal-photos', ${saved[0]}, now() - interval '1 hour')`;
    assertEquals((await sql`select orphan_signal_photos() as p`).map((r) => r.p), [saved[1]], "only the dismissed one is orphaned");
    await sql.begin(async (tx) => { await tx`set local storage.allow_delete_query = 'true'`; await tx`delete from storage.objects where bucket_id = 'signal-photos'`; });
  } finally {
    await sql`delete from life_events where source = 'muse'`; await sql`delete from pending_signals`;
    await sql`delete from mcp_tokens where kind = 'muse'`;
  }
});

Deno.test("Data requests: Claude logs, admin lists, summary never has ratings, Claude cannot delete", async () => {
  const r = await call("elissa", "log_data_request", { person: "Paula Practice", kind: "view" });
  assert(!r.isError, r.text);
  assert((await call("elissa", "list_data_requests")).isError, "admin only");
  const l = await call("roy", "list_data_requests");
  assert(l.data.some((x: { id: string }) => x.id === r.data.request_id));
  const s = await call("roy", "data_request_summary", { request_id: r.data.request_id });
  assert(!s.isError, s.text);
  assert(!/care_level|thriving|ring/i.test(JSON.stringify(s.data)), "no ratings");
  const a = await call("roy", "audit_log", { days: 1, sensitive_only: true });
  assert(a.data.some((x: { what: string }) => x.what === "data request summary"));
  assert(!tools.some((t) => /delete|complete_data/.test(t.name)), "no tool deletes a person");
  await sql`delete from data_requests where id = ${r.data.request_id}`;
});

Deno.test("Muse photo links: public https hosts only", async () => {
  const { allowedPhotoUrl } = await import("./photos.ts");
  assert(allowedPhotoUrl("https://scontent.xx.fbcdn.net/v/t1/abc.jpg?x=1"));
  for (const bad of ["http://cdn.example.com/a.jpg", "https://127.0.0.1/a.jpg", "https://localhost/a.jpg", "https://[::1]/a.jpg",
                     "https://user:pw@cdn.example.com/a.jpg", "https://cdn.example.com:8443/a.jpg", "https://x.supabase.co/a.jpg", "https://intranet/a.jpg"]) {
    assert(!allowedPhotoUrl(bad), bad);
  }
});

Deno.test("Attendance pattern feeds the ring; contact log mistakes can be removed (audited)", async () => {
  const set = await call("roy", "set_attendance_pattern", { person: "Pete Practice", pattern: "weekly" });
  assert(!set.isError, set.text);
  assertEquals(set.data.comes, "weekly");
  const [c] = await sql`select reasons from connectedness c join people p on p.id = c.person_id where p.first_name = 'Pete' and p.last_name = 'Practice'`;
  assert(c && c.reasons.some((r: string) => r.startsWith("comes weekly")), JSON.stringify(c));
  assert(!(await call("roy", "set_attendance_pattern", { person: "Pete Practice", pattern: "clear" })).isError);
  assert((await call("roy", "set_attendance_pattern", { person: "Pete Practice", pattern: "daily" })).isError, "bad pattern");

  assert(!(await call("roy", "log_contact", { person: "Pete Practice", channel: "call", direction: "out" })).isError);
  const before = (await sql`select count(*)::int as n from contact_events ce join people p on p.id = ce.person_id where p.first_name = 'Pete' and ce.channel = 'call'`)[0].n;
  assert((await call("elissa", "undo_contact_log", { person: "Pete Practice", channel: "call" })).isError, "not Elissa's log");
  const r = await call("roy", "undo_contact_log", { person: "Pete Practice", channel: "call" });
  assert(!r.isError, r.text);
  assertEquals((await sql`select count(*)::int as n from contact_events ce join people p on p.id = ce.person_id where p.first_name = 'Pete' and ce.channel = 'call'`)[0].n, before - 1);
  assert((await sql`select count(*)::int as n from audit_log where table_name = 'contact_events' and action = 'delete' and via = 'claude'`)[0].n >= 1, "audited");
});

Deno.test("Muse key works from an API Key field; a new key revokes the old one", async () => {
  const [{ t: k1 }] = await sql`select issue_muse_token('Muse', '00000000-0000-0000-0000-00000000c001') as t`;
  const list = (h: Record<string, string>) => handler(new Request("http://x/functions/v1/mcp", { method: "POST", headers: h,
    body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/list" }) })).then((r) => r.status);
  assertEquals(await list({ "x-api-key": k1 }), 200);
  assertEquals(await list({ authorization: k1 }), 200);
  const [{ t: k2 }] = await sql`select issue_muse_token('Muse', '00000000-0000-0000-0000-00000000c001') as t`;
  assertEquals(await list({ "x-api-key": k1 }), 401, "old key off");
  assertEquals(await list({ authorization: `Bearer ${k2}` }), 200);
  await sql`delete from mcp_tokens where kind = 'muse'`;
});

Deno.test("People clean-up: bulk archive inactive, sort the rest, archived leave the pool", async () => {
  const [old] = await sql`insert into people (church_id, pco_id, first_name, last_name, status, first_visit_on)
    values ('00000000-0000-0000-0000-00000000c001', 'OLD1', 'Olden', 'Days', 'guest', '2015-03-01') returning id`;
  const [dup] = await sql`insert into people (church_id, pco_id, first_name, last_name, status, first_visit_on)
    values ('00000000-0000-0000-0000-00000000c001', 'DUP1', 'Pete', 'Practice', 'guest', current_date - 30) returning id`;
  try {
    const pre = await call("roy", "archive_inactive", { years: 3 });
    assert(!pre.isError && pre.data.archived === false && pre.data.count >= 1, pre.text);
    assert((await sql`select archived_at from people where id = ${old.id}`)[0].archived_at === null, "preview doesn't archive");
    assert((await call("elissa", "archive_inactive", { years: 3, confirmed: true })).isError, "admin only");
    const go = await call("roy", "archive_inactive", { years: 3, confirmed: true });
    assert(go.data.archived && go.data.count === pre.data.count, go.text);
    assertEquals((await sql`select in_care_pool(p) as v, archived_at is not null as a from people p where id = ${old.id}`)[0], { v: false, a: true });
    assert((await sql`select archived_at from people where id = ${dup.id}`)[0].archived_at === null, "recent visitor kept");

    const q = await call("roy", "cleanup_queue", { limit: 50 });
    const d = q.data.next.find((x: { id: string }) => x.id === dup.id);
    assert(d && d.reasons.includes("possible duplicate (same name)"), JSON.stringify(q.data.next.slice(0, 3)));
    assert(!(await call("roy", "sort_people", { decisions: [{ person: dup.id, choice: "archive" }, { person: old.id, choice: "undo" }] })).isError);
    assert((await sql`select archived_at from people where id = ${dup.id}`)[0].archived_at !== null);
    assert((await sql`select archived_at from people where id = ${old.id}`)[0].archived_at === null, "undo restores");
    const no = await call("roy", "mark_not_ours", { person: old.id, reason: "other_church", note: "First Baptist" });
    assert(!no.isError, no.text);
    const [h] = await sql`select archived_at, archive_reason, archive_note, in_care_pool(p) as pool from people p where id = ${old.id}`;
    assert(h.archived_at !== null && h.archive_reason === "other_church" && h.archive_note === "First Baptist" && !h.pool, JSON.stringify(h));
    assert((await call("elissa", "mark_not_ours", { person: old.id, reason: "donor" })).isError, "admin only");
    await call("roy", "sort_people", { decisions: [{ person: old.id, choice: "undo" }] });
    assert((await sql`select archive_reason from people where id = ${old.id}`)[0].archive_reason === null, "undo clears the reason");
  } finally {
    await sql`delete from people where pco_id in ('OLD1','DUP1')`;
    await sql`update people set archived_at = null, triage = null, triaged_at = null, triaged_by = null`;
  }
});
