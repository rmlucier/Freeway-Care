// Whole-church comms checks (SPEC §10c). Pure functions, tested in comms_test.ts.

const WEEKDAY = /\b(mon|tue|wed|thu|fri|sat|sun)(day|s|\.)?\b|\b\d{1,2}\/\d{1,2}\b|\b\d{1,2}(:\d{2})?\s?(am|pm)\b/i;

export function wordCount(s: string): number {
  return s.replace(/[#*_>`\[\]\(\)]/g, " ").split(/\s+/).filter((w) => /\w/.test(w)).length;
}

/** Thursday email: 150–250 words, one specific subject, a story not an event list, one next step, calendar link. */
export function checkEmail(subject: string, body: string): string[] {
  const v: string[] = [];
  const n = wordCount(body);
  if (n < 150 || n > 250) v.push(`${n} words (aim for 150–250)`);
  if (/\b(weekly|newsletter|update|announcements?|this week at)\b/i.test(subject)) v.push(`subject "${subject}" is generic: name the one specific thing`);
  if (subject.length > 80) v.push("subject over 80 characters");
  const lines = body.split("\n").filter((l) => l.trim());
  const datey = lines.filter((l) => WEEKDAY.test(l)).length;
  if (datey > 3) v.push(`${datey} lines read like an event list: link the calendar instead`);
  if (!/calendar|\{calendar\}|freeway\.church\/events/i.test(body)) v.push("no calendar link (add {calendar} where it goes)");
  return v;
}

/** Saturday stage line: one sentence, one action. */
export function checkStageLine(line: string): string[] {
  const v: string[] = [];
  const s = line.trim().split(/(?<=[.!?])\s+/).filter(Boolean);
  if (s.length > 2) v.push(`${s.length} sentences (one, maybe two)`);
  if (wordCount(line) > 40) v.push(`${wordCount(line)} words (keep it under 40)`);
  if ((line.match(/\band\b/gi) ?? []).length > 3 || /;/.test(line)) v.push("sounds like a list: one thing only");
  return v;
}
