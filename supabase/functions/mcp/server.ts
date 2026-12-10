// Freeway Care · Claude connector (MCP, streamable HTTP, stateless JSON responses).
// SPEC.md §11. Each request authenticates a per-pastor token, then runs every
// query inside a transaction as that pastor (role authenticated + JWT claims),
// so Postgres RLS decides what Claude can see — exactly what the pastor can see.
import type { Sql, TransactionSql } from "npm:postgres@3.4.7";
import { canUse, FAMILY_ROLES, PASTOR_ROLES, tools, ToolError, type Deps, type PhotoStore } from "./tools.ts";

// Changes whenever the tool set changes, so Claude sees a new server version and reloads the list.
export const SERVER_VERSION = `0.2.${tools.length}-${[...tools.map((t) => t.name).join(",")].reduce((h, c) => (h * 31 + c.charCodeAt(0)) >>> 0, 7).toString(36)}`;

export const SUPPORTED_VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];

export const INSTRUCTIONS = `Freeway Care: pastoral care data for Freeway Church. You act as one pastor and see only what they can see.
Rules (SPEC §11):
- Confirm with the pastor before any write that changes more than one person, or changes status, needs_care, or anything that removes data.
- You can never send texts, approve drafts, or mark batches ready. Those happen only in the app.
- Never put prayer, pressure-point, private-note, or quick-note content into drafts or openers.
- When a name is ambiguous, ask which person they mean. Tools return candidates instead of guessing.
- Never invent dates. "Friday" means the next Friday.
- There are no giving records and there never will be. Don't ask for or store amounts.
- Every read of care items and every write is logged in the audit log as you, acting for this pastor.`;

export const FAMILY_NOTE = `
Family ministry: you help a kids/youth pastor disciple children by helping parents lead them. You see only their families.
- Never text a child. Every text goes to a parent.
- A parent's Care Level label is shown only so you can be gentle. Never mention it, or that their pastor is involved, in anything you write.`;

type Json = Record<string, unknown>;
interface Caller { pastorId: string; churchId: string; name: string; role: string }

const enc = new TextEncoder();
export async function sha256Hex(s: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", enc.encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function tokenFrom(req: Request): string | null {
  const auth = req.headers.get("authorization");
  if (auth?.toLowerCase().startsWith("bearer ")) return auth.slice(7).trim();
  // Apps with an "API Key" field (e.g. Meta Muse) may send the bare key or an x-api-key / api-key header.
  for (const v of [auth, req.headers.get("x-api-key"), req.headers.get("api-key")]) {
    const t = v?.trim();
    if (t && (t.startsWith("fwc_") || t.startsWith("fwm_"))) return t;
  }
  // Claude custom connectors take a URL, so also accept .../mcp/<token>
  const parts = new URL(req.url).pathname.split("/").filter(Boolean);
  const last = parts[parts.length - 1];
  if (last && (last.startsWith("fwc_") || last.startsWith("fwm_"))) return last;
  return null;
}

async function authenticate(sql: Sql, token: string | null): Promise<Caller | null> {
  if (token && /^fwm_[0-9a-f]{64}$/.test(token)) {
    // Muse: no pastor, write-only into pending_signals.
    const rows = await sql`update mcp_tokens set last_used_at = now()
      where token_hash = ${await sha256Hex(token)} and kind = 'muse' and revoked_at is null returning church_id`;
    return rows.length === 1 ? { pastorId: "", churchId: rows[0].church_id, name: "Muse", role: "muse" } : null;
  }
  if (!token || !/^fwc_[0-9a-f]{64}$/.test(token)) return null;
  const hash = await sha256Hex(token);
  const rows = await sql`
    update mcp_tokens t set last_used_at = now()
    from pastors p
    where t.token_hash = ${hash} and t.kind = 'claude' and t.revoked_at is null
      and p.id = t.pastor_id and p.active and p.church_id = t.church_id
    returning p.id as pastor_id, p.church_id, p.name, p.role`;
  if (rows.length !== 1) return null;
  const r = rows[0];
  return { pastorId: r.pastor_id, churchId: r.church_id, name: r.name, role: r.role };
}

/** Run fn inside a transaction impersonating the pastor, so RLS applies. */
export async function asPastor<T>(sql: Sql, caller: Caller, fn: (tx: TransactionSql) => Promise<T>): Promise<T> {
  return await sql.begin(async (tx) => {
    const claims = JSON.stringify({ sub: caller.pastorId, role: "authenticated" });
    await tx`select set_config('request.jwt.claims', ${claims}, true),
                    set_config('app.via', 'claude', true),
                    set_config('role', 'authenticated', true)`;
    return await fn(tx);
  }) as T;
}

function rpcResult(id: unknown, result: unknown) { return { jsonrpc: "2.0", id, result }; }
function rpcError(id: unknown, code: number, message: string) { return { jsonrpc: "2.0", id: id ?? null, error: { code, message } }; }

function json(body: unknown, status = 200, extra: Record<string, string> = {}): Response {
  return new Response(body === null ? null : JSON.stringify(body), {
    status, headers: { "content-type": "application/json", ...extra },
  });
}

export function makeHandler(sql: Sql, deps: Deps = {}) {
  return async (req: Request): Promise<Response> => {
    if (req.method === "GET" || req.method === "DELETE") {
      return json(rpcError(null, -32000, "Method not allowed: stateless server, POST only"), 405, { allow: "POST" });
    }
    if (req.method !== "POST") return json(rpcError(null, -32000, "Method not allowed"), 405);

    const caller = await authenticate(sql, tokenFrom(req));
    if (!caller) return json(rpcError(null, -32001, "Unauthorized"), 401, { "www-authenticate": "Bearer" });
    if (deps.photos) sweepPhotos(sql, deps.photos);   // background: deletes photos of dismissed signals / deleted people
    if (caller.role === "muse") return await museRequest(sql, caller, req, deps);
    if (![...PASTOR_ROLES, ...FAMILY_ROLES].includes(caller.role)) {
      return json(rpcError(null, -32001, "This connector is for pastors only"), 403);
    }
    const mine = tools.filter((t) => canUse(t, caller.role));

    let msg: Json;
    try { msg = await req.json(); } catch { return json(rpcError(null, -32700, "Parse error"), 400); }
    if (Array.isArray(msg)) return json(rpcError(null, -32600, "Batching not supported"), 400);

    const { id, method, params } = msg as { id?: unknown; method?: string; params?: Json };
    if (id === undefined) return new Response(null, { status: 202 });   // notification

    switch (method) {
      case "initialize": {
        const asked = String(params?.protocolVersion ?? "");
        return json(rpcResult(id, {
          protocolVersion: SUPPORTED_VERSIONS.includes(asked) ? asked : SUPPORTED_VERSIONS[0],
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: "freeway-care", version: SERVER_VERSION },
          instructions: `${INSTRUCTIONS}${FAMILY_ROLES.includes(caller.role) ? FAMILY_NOTE : ""}\nYou are acting for ${caller.name}.`,
        }));
      }
      case "ping":
        return json(rpcResult(id, {}));
      case "tools/list":
        return json(rpcResult(id, {
          tools: mine.map((t) => ({ name: t.name, description: t.description, inputSchema: t.inputSchema,
                                     annotations: t.annotations })),
        }));
      case "tools/call": {
        const name = String(params?.name ?? "");
        const tool = mine.find((t) => t.name === name);
        if (!tool) return json(rpcError(id, -32602, `Unknown tool: ${name}`));
        const args = (params?.arguments ?? {}) as Json;
        try {
          let out: unknown;
          if (tool.runSystem) {
            // System tools (e.g. PCO sync) touch every row, so they're admin-only and run as the DB owner.
            if (caller.role !== "admin") throw new ToolError("Only the admin can run this.");
            out = await tool.runSystem(sql, args, caller, deps);
          } else {
            out = await asPastor(sql, caller, (tx) => tool.run!(tx, args, caller));
          }
          return json(rpcResult(id, { content: [{ type: "text", text: JSON.stringify(out, null, 1) }] }));
        } catch (e) {
          const text = e instanceof ToolError ? e.message
            : (e as { code?: string }).code === "42501" ? "Not allowed: you can't see or change that."
            : `Database error: ${(e as Error).message}`;
          return json(rpcResult(id, { content: [{ type: "text", text }], isError: true }));
        }
      }
      default:
        return json(rpcError(id, -32601, `Method not found: ${method}`));
    }
  };
}

// ── Muse token: one tool, add_signal, write-only into pending_signals (SPEC §11) ──
const SIGNAL_TYPES = ["baby", "engagement", "wedding", "hospital", "surgery", "death_in_family", "move", "new_job", "job_loss",
  "graduation", "retirement", "baptism", "salvation", "other"];
export const MUSE_TOOL = {
  name: "add_signal",
  description: "Tell Freeway Care's pastors about a life event someone shared publicly: who, what kind, when, and a link. Never send post text or messages. A pastor confirms the person before it's used.",
  inputSchema: { type: "object", additionalProperties: false, required: ["name", "event_type"], properties: {
    name: { type: "string", description: "Full name as shown" }, event_type: { type: "string", enum: SIGNAL_TYPES },
    event_date: { type: "string", description: "YYYY-MM-DD" }, source_url: { type: "string", description: "https link to the post" },
    photo_url: { type: "string", description: "Optional https link to ONE photo from the post (jpeg/png/webp, max 5 MB). It is copied privately for the pastors." } } },
};

let sweeping = false;
async function sweepPhotos(sql: Sql, photos: PhotoStore) {
  if (sweeping) return;
  sweeping = true;
  try {
    const rows = await sql`select orphan_signal_photos() as p`;
    if (rows.length) await photos.remove(rows.map((r) => r.p as string));
  } catch (e) { console.error("photo sweep", (e as Error).message); }
  finally { sweeping = false; }
}

async function museRequest(sql: Sql, caller: Caller, req: Request, deps: Deps): Promise<Response> {
  let msg: Json;
  try { msg = await req.json(); } catch { return json(rpcError(null, -32700, "Parse error"), 400); }
  const { id, method, params } = msg as { id?: unknown; method?: string; params?: Json };
  if (id === undefined) return new Response(null, { status: 202 });
  if (method === "initialize") {
    return json(rpcResult(id, { protocolVersion: SUPPORTED_VERSIONS.includes(String(params?.protocolVersion)) ? String(params?.protocolVersion) : SUPPORTED_VERSIONS[0],
      capabilities: { tools: { listChanged: false } }, serverInfo: { name: "freeway-care-signals", version: "1" },
      instructions: "Write-only. Send who, event type, date and a link. No post text, no DMs." }));
  }
  if (method === "ping") return json(rpcResult(id, {}));
  if (method === "tools/list") return json(rpcResult(id, { tools: [MUSE_TOOL] }));
  if (method !== "tools/call") return json(rpcError(id, -32601, `Method not found: ${method}`));
  if (params?.name !== MUSE_TOOL.name) return json(rpcError(id, -32602, `Unknown tool: ${params?.name}`));
  const a = (params?.arguments ?? {}) as Record<string, unknown>;
  const name = typeof a.name === "string" ? a.name.trim() : "";
  const type = String(a.event_type ?? "");
  const date = typeof a.event_date === "string" && /^\d{4}-\d{2}-\d{2}$/.test(a.event_date) ? a.event_date : null;
  const url = typeof a.source_url === "string" && /^https:\/\//.test(a.source_url) ? a.source_url.slice(0, 500) : null;
  const photoUrl = typeof a.photo_url === "string" && /^https:\/\//.test(a.photo_url) ? a.photo_url : null;
  const extra = Object.keys(a).filter((k) => !["name", "event_type", "event_date", "source_url", "photo_url"].includes(k));
  const err = (t: string) => json(rpcResult(id, { content: [{ type: "text", text: t }], isError: true }));
  if (extra.length) return err(`Only name, event_type, event_date, source_url, photo_url are accepted (got ${extra.join(", ")}).`);
  if (name.length < 2 || name.length > 80) return err("name: 2–80 characters.");
  if (!SIGNAL_TYPES.includes(type)) return err(`event_type must be one of: ${SIGNAL_TYPES.join(", ")}`);
  let photo: string | null = null, photoNote = "";
  if (photoUrl && deps.photos) {
    try { photo = await deps.photos.save(caller.churchId, photoUrl); }
    catch (e) { photoNote = ` Photo not saved: ${(e as Error).message}`; }
  }
  try {
    await sql`select muse_add_signal(${caller.churchId}, ${name}, ${type}, ${date}::date, ${url}, ${photo})`;
  } catch (e) {
    if (photo && deps.photos) await deps.photos.remove([photo]).catch(() => {});
    return err(`Not saved: ${(e as Error).message}`);
  }
  return json(rpcResult(id, { content: [{ type: "text", text: `Saved for a pastor to confirm.${photo ? " Photo saved." : ""}${photoNote}` }] }));
}
