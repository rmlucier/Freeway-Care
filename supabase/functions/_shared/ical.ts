// Minimal iCalendar (RFC 5545) reader for a church calendar feed: VEVENTs with simple RRULEs
// (DAILY / WEEKLY with BYDAY / MONTHLY by month-day or nth weekday; INTERVAL, COUNT, UNTIL),
// EXDATE, all-day dates, UTC times and TZID local times (interpreted in the church's time zone).

export type CalEvent = { uid: string; title: string; starts: Date; ends: Date | null; location: string | null; url: string | null; allDay: boolean };

const DAYS = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"];

function unfold(text: string): string[] {
  return text.replace(/\r\n/g, "\n").replace(/\n[ \t]/g, "").split("\n");
}

function unescape(v: string) {
  return v.replace(/\\n/gi, " ").replace(/\\,/g, ",").replace(/\;/g, ";").replace(/\\\\/g, "\\").trim();
}

/** Offset (minutes) of a time zone at a given UTC instant. */
function tzOffset(tz: string, at: Date): number {
  const parts = new Intl.DateTimeFormat("en-US", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" })
    .formatToParts(at).reduce((m, p) => (m[p.type] = p.value, m), {} as Record<string, string>);
  const asUtc = Date.UTC(+parts.year, +parts.month - 1, +parts.day, +parts.hour, +parts.minute, +parts.second);
  return (asUtc - at.getTime()) / 60000;
}

/** Wall-clock time in tz → UTC Date. */
export function localToUtc(y: number, mo: number, d: number, h: number, mi: number, s: number, tz: string): Date {
  const guess = new Date(Date.UTC(y, mo - 1, d, h, mi, s));
  const off1 = tzOffset(tz, guess);
  const first = new Date(guess.getTime() - off1 * 60000);
  const off2 = tzOffset(tz, first);
  return off2 === off1 ? first : new Date(guess.getTime() - off2 * 60000);
}

function parseDate(value: string, params: string, tz: string): { d: Date; allDay: boolean } | null {
  const m = value.match(/^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$/);
  if (!m) return null;
  const [, y, mo, d, h, mi, s, z] = m;
  if (!h) return { d: localToUtc(+y, +mo, +d, 0, 0, 0, tz), allDay: true };
  if (z) return { d: new Date(Date.UTC(+y, +mo - 1, +d, +h, +mi, +s)), allDay: false };
  const tzid = params.match(/TZID=([^;:]+)/)?.[1];
  let zone = tz;
  if (tzid) { try { new Intl.DateTimeFormat("en-US", { timeZone: tzid }); zone = tzid; } catch { /* unknown TZID: church zone */ } }
  return { d: localToUtc(+y, +mo, +d, +h, +mi, +s, zone), allDay: false };
}

type Raw = Record<string, { value: string; params: string }[]>;

function* occurrences(start: Date, rrule: string | null, tz: string, from: Date, to: Date): Generator<Date> {
  if (!rrule) { yield start; return; }
  const r = Object.fromEntries(rrule.split(";").map((kv) => kv.split("=") as [string, string]));
  const interval = Math.max(1, Number(r.INTERVAL ?? 1));
  const count = r.COUNT ? Number(r.COUNT) : Infinity;
  const until = r.UNTIL ? parseDate(r.UNTIL, "", tz)?.d ?? null : null;
  // Work in the church's wall clock so DST doesn't shift the hour.
  const off = tzOffset(tz, start);
  const local = new Date(start.getTime() + off * 60000);
  const hh = local.getUTCHours(), mm = local.getUTCMinutes();
  const mk = (y: number, mo: number, d: number) => localToUtc(y, mo + 1, d, hh, mm, 0, tz);
  let n = 0;
  const emit = function* (d: Date) {
    if (d < start) return;
    if (until && d > until) return;
    n++;
    if (d >= from && d <= to) yield d;
  };
  const freq = r.FREQ;
  const byday = r.BYDAY ? r.BYDAY.split(",") : null;
  for (let i = 0; i < 1000 && n < count; i++) {
    let batch: Date[] = [];
    if (freq === "DAILY") {
      const base = new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate() + i * interval));
      batch = [mk(base.getUTCFullYear(), base.getUTCMonth(), base.getUTCDate())];
    } else if (freq === "WEEKLY") {
      const weekStart = new Date(Date.UTC(local.getUTCFullYear(), local.getUTCMonth(), local.getUTCDate() - local.getUTCDay() + i * 7 * interval));
      const days = byday ? byday.map((b) => DAYS.indexOf(b.slice(-2))) : [local.getUTCDay()];
      batch = days.sort().map((wd) => { const x = new Date(weekStart.getTime() + wd * 86400000); return mk(x.getUTCFullYear(), x.getUTCMonth(), x.getUTCDate()); });
    } else if (freq === "MONTHLY") {
      const y = local.getUTCFullYear(), mo = local.getUTCMonth() + i * interval;
      const first = new Date(Date.UTC(y, mo, 1));
      if (byday) {
        for (const b of byday) {
          const nth = Number(b.slice(0, -2) || "1"), wd = DAYS.indexOf(b.slice(-2));
          const daysInMonth = new Date(Date.UTC(first.getUTCFullYear(), first.getUTCMonth() + 1, 0)).getUTCDate();
          const matches: number[] = [];
          for (let d = 1; d <= daysInMonth; d++) if (new Date(Date.UTC(first.getUTCFullYear(), first.getUTCMonth(), d)).getUTCDay() === wd) matches.push(d);
          const d = nth > 0 ? matches[nth - 1] : matches[matches.length + nth];
          if (d) batch.push(mk(first.getUTCFullYear(), first.getUTCMonth(), d));
        }
      } else {
        const day = Number(r.BYMONTHDAY ?? local.getUTCDate());
        const dim = new Date(Date.UTC(first.getUTCFullYear(), first.getUTCMonth() + 1, 0)).getUTCDate();
        if (day <= dim) batch = [mk(first.getUTCFullYear(), first.getUTCMonth(), day)];
      }
    } else if (freq === "YEARLY") {
      batch = [mk(local.getUTCFullYear() + i * interval, local.getUTCMonth(), local.getUTCDate())];
    } else { yield start; return; }
    for (const d of batch.sort((a, b) => +a - +b)) { if (n >= count) break; yield* emit(d); }
    if (batch.length && batch[0] > to) return;
  }
}

/** Events (recurrences expanded) that start between from and to. Recurring ones get uid "<UID>@<ISO start>". */
export function parseIcal(text: string, tz: string, from: Date, to: Date): CalEvent[] {
  const out: CalEvent[] = [];
  let cur: Raw | null = null;
  const overrides = new Map<string, true>();   // RECURRENCE-ID instances replace the series instance
  const events: Raw[] = [];
  for (const line of unfold(text)) {
    if (line === "BEGIN:VEVENT") { cur = {}; continue; }
    if (line === "END:VEVENT") { if (cur) events.push(cur); cur = null; continue; }
    if (!cur) continue;
    const i = line.indexOf(":");
    if (i < 0) continue;
    const head = line.slice(0, i), value = line.slice(i + 1);
    const [name, ...ps] = head.split(";");
    (cur[name.toUpperCase()] ??= []).push({ value, params: ps.join(";") });
  }
  for (const e of events) {
    const rid = e["RECURRENCE-ID"]?.[0];
    if (rid) { const d = parseDate(rid.value, rid.params, tz); if (d) overrides.set(`${e.UID?.[0]?.value}@${d.d.toISOString()}`, true); }
  }
  for (const e of events) {
    const uid = e.UID?.[0]?.value, s = e.DTSTART?.[0];
    if (!uid || !s || e.STATUS?.[0]?.value === "CANCELLED") continue;
    const start = parseDate(s.value, s.params, tz);
    if (!start) continue;
    const endRaw = e.DTEND?.[0];
    const end = endRaw ? parseDate(endRaw.value, endRaw.params, tz)?.d ?? null : null;
    const dur = end ? end.getTime() - start.d.getTime() : null;
    const ex = new Set((e.EXDATE ?? []).flatMap((x) => x.value.split(",").map((v) => parseDate(v, x.params, tz)?.d.toISOString())).filter(Boolean) as string[]);
    const rrule = e["RECURRENCE-ID"] ? null : e.RRULE?.[0]?.value ?? null;
    for (const d of occurrences(start.d, rrule, tz, from, to)) {
      const key = `${uid}@${d.toISOString()}`;
      if (ex.has(d.toISOString()) || (rrule && overrides.has(key))) continue;
      out.push({
        uid: rrule || e["RECURRENCE-ID"] ? key : uid,
        title: unescape(e.SUMMARY?.[0]?.value ?? "Event"),
        starts: d, ends: dur !== null ? new Date(d.getTime() + dur) : null,
        location: e.LOCATION ? unescape(e.LOCATION[0].value) || null : null,
        url: e.URL?.[0]?.value ?? null, allDay: start.allDay,
      });
    }
  }
  return out.sort((a, b) => +a.starts - +b.starts);
}
