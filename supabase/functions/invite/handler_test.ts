// Invite API against LOCAL Supabase with a fake auth service. Run: ops/test-mcp.sh
import postgres from "npm:postgres@3.4.7";
import { assert, assertEquals, assertMatch } from "jsr:@std/assert@1";
import { inviteText, makeInviteHandler, signInCode } from "./handler.ts";

const DB = Deno.env.get("LOCAL_DB_URL") ?? "postgresql://postgres:postgres@127.0.0.1:54322/postgres";
if (!/127\.0\.0\.1|localhost/.test(DB)) throw new Error("Refusing to run tests against a non-local database");
const sql = postgres(DB, { max: 2, onnotice: () => {} });
const ROY = "00000000-0000-0000-0000-0000000000a1", ELISSA = "00000000-0000-0000-0000-0000000000a2";
const NEW = "00000000-0000-0000-0000-0000000000a8";
const created: string[] = [];
const h = makeInviteHandler(sql, {
  callerId: async (t) => ({ "roy-token": ROY, "elissa-token": ELISSA } as Record<string, string>)[t] ?? null,
  createUser: async (email) => {
    if (email === "taken@example.test") return "exists";
    await sql`insert into auth.users (id, instance_id, aud, role, email)
              values (${NEW}, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', ${email})`;
    created.push(NEW);
    return NEW;
  },
});
const post = (token: string | null, body: unknown) => h(new Request("http://x/functions/v1/invite", {
  method: "POST", body: JSON.stringify(body), headers: token ? { authorization: `Bearer ${token}` } : {},
}));

Deno.test("invite: admin only, makes account + pastor row, code is texted not stored", async () => {
  try {
    const body = { email: "Ellie@Example.test", name: "Ellie Leader", phone: "+15550000008", gender: "f", role: "leader" };
    assertEquals((await post(null, body)).status, 401);
    assertEquals((await post("elissa-token", body)).status, 403);
    assertEquals((await post("roy-token", { ...body, role: "admin" })).status, 400);
    assertEquals((await post("roy-token", { ...body, email: "taken@example.test" })).status, 409);
    const r = await post("roy-token", body);
    assertEquals(r.status, 200, await r.clone().text());
    const j = await r.json();
    assertMatch(j.code, /^[a-z2-9]{10}$/);
    assert(j.text.includes(j.code) && j.text.startsWith("Hi Ellie!"));
    const [p] = await sql`select role, name from pastors where id = ${NEW}`;
    assertEquals([p.role, p.name], ["leader", "Ellie Leader"]);
    const [i] = await sql`select count(*)::int as n from pastor_invites where email = 'ellie@example.test' and user_id = ${NEW}`;
    assertEquals(i.n, 1);
    const [leak] = await sql`select count(*)::int as n from pastor_invites where row_to_json(pastor_invites)::text like ${"%" + j.code + "%"}`;
    assertEquals(leak.n, 0, "the code is never stored");
  } finally {
    await sql`delete from pastor_invites where email in ('ellie@example.test', 'taken@example.test')`;
    await sql`delete from orientation_progress where pastor_id = ${NEW}`;
    await sql`delete from pastors where id = ${NEW}`;
    await sql`delete from auth.users where id = ${NEW}`;
  }
});

Deno.test("invite text and code", () => {
  assert(new Set(Array.from({ length: 20 }, () => signInCode())).size === 20);
  assert(inviteText("Ellie Leader", "abc", "e@x.test", null).includes("I'll send you the app"));
  assert(inviteText("Ellie", "abc", "e@x.test", "https://x.test/app").includes("https://x.test/app"));
});
Deno.test.afterAll(async () => { await sql.end(); });
