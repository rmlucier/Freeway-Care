// Push response API (SPEC §10b "built-in response page"). The personal link code is the only key; no login.
// Supabase serves HTML only on a custom domain, so the page itself is static (web/push/index.html) and calls this JSON API.
import type { Sql } from "npm:postgres@3.4.7";

const CORS = { "access-control-allow-origin": "*", "access-control-allow-methods": "GET, POST, OPTIONS",
               "access-control-allow-headers": "content-type" };
const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { "content-type": "application/json", ...CORS } });
const CODE = /^[A-Za-z0-9xyz]{16}$/;

export function makePushHandler(sql: Sql) {
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
    const code = new URL(req.url).pathname.split("/").filter(Boolean).pop() ?? "";
    if (!CODE.test(code)) return json({ error: "not_found" }, 404);
    if (req.method === "GET") {
      const [r] = await sql`select push_page(${code}) as p`;
      return r?.p ? json(r.p) : json({ error: "not_found" }, 404);
    }
    if (req.method === "POST") {
      const text = await req.text();
      if (text.length > 10_000) return json({ error: "too_long" }, 413);
      let answers: Record<string, unknown>;
      try { answers = JSON.parse(text).answers ?? {}; } catch { return json({ error: "bad_json" }, 400); }
      if (typeof answers !== "object" || Array.isArray(answers)) return json({ error: "bad_json" }, 400);
      const clean: Record<string, string> = Object.fromEntries(Object.entries(answers).filter(([k, v]) => /^[a-z0-9_]{1,30}$/.test(k) && typeof v === "string")) as Record<string, string>;
      const [r] = await sql`select push_page_submit(${code}, ${sql.json(clean)}) as s`;
      return r.s === "ok" ? json({ ok: true }) : json({ error: r.s }, r.s === "not_found" ? 404 : 409);
    }
    return json({ error: "method" }, 405);
  };
}
