// Push response API against LOCAL Supabase. Run: ops/test-mcp.sh
import postgres from "npm:postgres@3.4.7";
import { assert, assertEquals } from "jsr:@std/assert@1";
import { makePushHandler } from "./handler.ts";

const DB = Deno.env.get("LOCAL_DB_URL") ?? "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
if (!/127\.0\.0\.1|localhost/.test(DB)) throw new Error("Refusing to run tests against a non-local database");
const sql = postgres(DB, { max: 2, onnotice: () => {} });
const h = makePushHandler(sql);
const PETE = "00000000-0000-0000-0000-000000000001";

Deno.test("push page: read, submit, prayer goes to prayer_requests", async () => {
  const [p] = await sql`insert into pushes (church_id, name, slug, starts_on, ends_on, ask, response_kind, form, status, created_by)
    values ('00000000-0000-0000-0000-00000000c001', 'Breakthrough', 'bt-test', current_date, current_date + 30, 'Your prayer?', 'prayer',
            '[{"id":"prayer","type":"prayer","label":"Prayer"}]', 'live', '00000000-0000-0000-0000-0000000000a1') returning id`;
  try {
    const [pp] = await sql`insert into push_participation (push_id, person_id, church_id, pastor_id)
      values (${p.id}, ${PETE}, '00000000-0000-0000-0000-00000000c001', '00000000-0000-0000-0000-0000000000a1') returning link_code`;
    assertEquals((await h(new Request("http://x/functions/v1/push/short"))).status, 404);
    const g = await h(new Request(`http://x/functions/v1/push/${pp.link_code}`));
    assertEquals(g.status, 200);
    assertEquals((await g.json()).first_name, "Pete");
    const s = await h(new Request(`http://x/functions/v1/push/${pp.link_code}`, { method: "POST", body: JSON.stringify({ answers: { prayer: "Healing for my mom" } }) }));
    assertEquals(s.status, 200, await s.clone().text());
    const [r] = await sql`select count(*)::int as n from prayer_requests where push_id = ${p.id}`;
    assertEquals(r.n, 1);
    assert((await h(new Request(`http://x/functions/v1/push/${pp.link_code}`, { method: "POST", body: "x".repeat(20000) }))).status === 413);
  } finally {
    await sql`delete from prayer_requests where push_id = ${p.id}`; await sql`delete from pushes where id = ${p.id}`;
  }
});
Deno.test.afterAll(async () => { await sql.end(); });
