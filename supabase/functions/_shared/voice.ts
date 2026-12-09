// Freeway Care · authenticity checks (SPEC §12a). Server-side: a draft that fails goes back to
// Claude to rewrite; the pastor never sees a rejected version.

export interface Banned { phrase: string; is_regex: boolean; scope: string }
export interface DraftContext { kind: "opener" | "batch"; closeness?: string | null; profileMd?: string | null }

const sentences = (t: string) => t.split(/(?<=[.!?])\s+/).map((s) => s.trim()).filter(Boolean);

export function checkDraft(text: string, banned: Banned[], ctx: DraftContext): string[] {
  const v: string[] = [];
  const lower = text.toLowerCase();
  const profile = (ctx.profileMd ?? "").toLowerCase();
  for (const b of banned) {
    if (b.scope !== "all" && b.scope !== ctx.kind) continue;
    const hit = b.is_regex ? new RegExp(b.phrase, "i").test(text) : lower.includes(b.phrase.toLowerCase());
    if (hit) v.push(`uses "${b.phrase}"`);
  }
  if (/i'?m so grateful for you/i.test(text) && ctx.closeness !== "close") v.push(`"I'm so grateful for you" is only for close friends`);
  const s = sentences(text);
  const longOk = /long(er)? texts|multiple sentences|paragraph/.test(profile);
  if (s.length > 2 && !longOk) v.push(`${s.length} sentences (max 2)`);
  if (s.filter((x) => x.endsWith("!")).length > 1) v.push("exclamation marks on more than one sentence");
  if (ctx.kind === "opener" && text.length > 160) v.push(`${text.length} characters (max 160)`);
  if (/\b(\w+),\s+(\w+),?\s+and\s+(\w+)\b/.test(text) && /\b(amazing|wonderful|incredible|beautiful|faithful|strong|kind|gracious|loving)\b.*\b(amazing|wonderful|incredible|beautiful|faithful|strong|kind|gracious|loving)\b/i.test(text)) {
    v.push("three-adjective run");
  }
  if (/all lowercase|lowercase/.test(profile) && /[A-Z]/.test(text.replace(/\bI\b/g, "i"))) v.push("capital letters; this pastor texts in lowercase");
  if (/no emoji|never uses emoji/.test(profile) && /\p{Extended_Pictographic}/u.test(text)) v.push("emoji; this pastor doesn't use them");
  if (/\b(march|april|may|june|july|august|september|october|november|december|january|february) \d{1,2}(st|nd|rd|th)?\b/i.test(text)) {
    v.push("exact date (say it the way people remember it)");
  }
  return v;
}
