// "Invite a pastor" (SPEC §13b, admin). Makes the sign-in account and the pastors row, and hands the admin
// a one-time sign-in code to text from their own phone. The code is never stored; the invitee must pick
// their own password on first sign-in (user_metadata.must_set_password).
import type { Sql } from "npm:postgres@3.4.7";

export type AuthDeps = {
  /** The signed-in caller's user id from their access token, or null. */
  callerId(token: string): Promise<string | null>;
  /** Create a confirmed email+password account. Returns its id, or "exists" if the email is taken. */
  createUser(email: string, password: string): Promise<string | "exists">;
  /** A short-lived download link for the app, if one is published. */
  downloadUrl?(): Promise<string | null>;
};

const CORS = { "access-control-allow-origin": "*", "access-control-allow-methods": "POST, OPTIONS",
               "access-control-allow-headers": "authorization, content-type, apikey, x-client-info" };
const json = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status, headers: { "content-type": "application/json", ...CORS } });
const ROLES = ["pastor", "staff", "children_pastor", "youth_pastor", "leader"];
const ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789";   // no 0/o/1/l/i

export function signInCode(len = 10): string {
  const b = crypto.getRandomValues(new Uint8Array(len));
  return Array.from(b, (x) => ALPHABET[x % ALPHABET.length]).join("");
}

export function inviteText(name: string, code: string, email: string, url: string | null): string {
  const first = name.trim().split(/\s+/)[0];
  const get = url ? `Get the app here: ${url}` : "I'll send you the app to install.";
  return `Hi ${first}! You're set up on Freeway Care. ${get} Sign in with ${email} and this one-time code: ${code}. ` +
    `It walks you through everything, one step at a time. Text me if you get stuck.`;
}

export function makeInviteHandler(sql: Sql, auth: AuthDeps) {
  return async (req: Request): Promise<Response> => {
    if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
    if (req.method !== "POST") return json({ error: "method" }, 405);
    const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
    const caller = token ? await auth.callerId(token) : null;
    if (!caller) return json({ error: "sign_in" }, 401);
    let b: Record<string, unknown>;
    try { b = await req.json(); } catch { return json({ error: "bad_json" }, 400); }
    const s = (k: string) => (typeof b[k] === "string" ? (b[k] as string).trim() : "");
    const email = s("email").toLowerCase(), name = s("name"), phone = s("phone"), gender = s("gender"), role = s("role");
    if (!ROLES.includes(role)) return json({ error: "bad_role" }, 400);
    if (gender && !["m", "f"].includes(gender)) return json({ error: "bad_gender" }, 400);
    if (phone && !/^\+1\d{10}$/.test(phone)) return json({ error: "bad_phone" }, 400);
    let inviteId: string;
    try {
      const [r] = await sql`select begin_invite(${caller}, ${email}, ${name}, ${phone || null}, ${gender || null}, ${role}) as id`;
      inviteId = r.id;
    } catch (e) {
      const code = (e as { code?: string }).code;
      return code === "42501" ? json({ error: "admin_only" }, 403) : json({ error: "bad_input" }, 400);
    }
    const code = signInCode();
    const uid = await auth.createUser(email, code);
    if (uid === "exists") {
      await sql`delete from pastor_invites where id = ${inviteId}`;
      return json({ error: "already_has_account" }, 409);
    }
    const [f] = await sql`select finish_invite(${inviteId}, ${uid}) as f`;
    const url = f.f.download_url ?? (await auth.downloadUrl?.().catch(() => null)) ?? null;
    return json({ ok: true, phone: f.f.phone, code, text: inviteText(name, code, email, url) });
  };
}
