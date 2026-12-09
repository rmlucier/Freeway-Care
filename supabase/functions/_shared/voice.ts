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

/** Shape of a text for the batch variation rule: first word, sentence count, question or not. */
function shape(t: string): string {
  const first = (t.trim().toLowerCase().match(/^[a-z']+/)?.[0]) ?? "";
  return `${first}|${sentences(t).length}|${t.trim().endsWith("?") ? "q" : "s"}`;
}

/**
 * Batch variation (§12a.4): no two drafts share their first 4 words; no sentence shape covers more
 * than 20% of a batch (checked once there are 5+ drafts); lengths must vary.
 */
export function checkBatchVariation(bodies: string[]): string[] {
  const v: string[] = [];
  const first4 = new Map<string, number>();
  for (const b of bodies) {
    const k = b.toLowerCase().replace(/[^a-z0-9' ]/g, " ").split(/\s+/).filter(Boolean).slice(0, 4).join(" ");
    first4.set(k, (first4.get(k) ?? 0) + 1);
  }
  for (const [k, n] of first4) if (n > 1) v.push(`${n} drafts start with "${k}"`);
  if (bodies.length >= 5) {
    const shapes = new Map<string, number>();
    for (const b of bodies) shapes.set(shape(b), (shapes.get(shape(b)) ?? 0) + 1);
    for (const [k, n] of shapes) {
      if (n / bodies.length > 0.2) v.push(`${n} of ${bodies.length} drafts share one pattern (${k.split("|")[0] || "no opener"}…, ${k.split("|")[1]} sentence${k.split("|")[1] === "1" ? "" : "s"}, ${k.endsWith("q") ? "question" : "statement"}); max 20%`);
    }
    const words = bodies.map((b) => b.split(/\s+/).length);
    if (Math.max(...words) - Math.min(...words) < 4) v.push("lengths barely vary; mix short (4-6 words) and longer texts");
  }
  return v;
}
