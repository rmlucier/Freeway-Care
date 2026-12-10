import { assert, assertEquals } from "jsr:@std/assert@1";
import { parseIcal } from "./ical.ts";

const FEED = `BEGIN:VCALENDAR
BEGIN:VEVENT
UID:breakfast
SUMMARY:Men's Breakfast
DTSTART;TZID=America/Detroit:20270102T080000
DTEND;TZID=America/Detroit:20270102T093000
RRULE:FREQ=MONTHLY;BYDAY=1SA
LOCATION:Fellowship Hall\\, Room 2
END:VEVENT
BEGIN:VEVENT
UID:marriage
SUMMARY:Marriage Night
DTSTART:20270212T230000Z
DTEND:20270213T010000Z
URL:https://example.test/signup
END:VEVENT
BEGIN:VEVENT
UID:youth
SUMMARY:Youth Night
DTSTART;TZID=America/Detroit:20270106T183000
RRULE:FREQ=WEEKLY;BYDAY=WE;COUNT=3
EXDATE;TZID=America/Detroit:20270113T183000
END:VEVENT
BEGIN:VEVENT
UID:cancelled
SUMMARY:Old thing
STATUS:CANCELLED
DTSTART:20270110T150000Z
END:VEVENT
BEGIN:VEVENT
UID:easter
SUMMARY:Easter Egg Hunt
DTSTART;VALUE=DATE:20270327
END:VEVENT
END:VCALENDAR`;

Deno.test("parses, expands and skips", () => {
  const ev = parseIcal(FEED, "America/Detroit", new Date("2027-01-01T00:00:00Z"), new Date("2027-03-31T00:00:00Z"));
  const b = ev.filter((e) => e.title === "Men's Breakfast");
  assertEquals(b.length, 3, "Jan, Feb, Mar first Saturdays");
  assertEquals(b[0].starts.toISOString(), "2027-01-02T13:00:00.000Z", "8am EST");
  assertEquals(b[1].starts.toISOString(), "2027-02-06T13:00:00.000Z");
  assertEquals(b[0].location, "Fellowship Hall, Room 2");
  assert(b[0].uid.startsWith("breakfast@"));
  const y = ev.filter((e) => e.title === "Youth Night").map((e) => e.starts.toISOString());
  assertEquals(y, ["2027-01-06T23:30:00.000Z", "2027-01-20T23:30:00.000Z"], "COUNT=3 minus one EXDATE");
  assert(!ev.some((e) => e.title === "Old thing"));
  const m = ev.find((e) => e.uid === "marriage")!;
  assertEquals(m.url, "https://example.test/signup");
  assert(ev.find((e) => e.title === "Easter Egg Hunt")!.allDay);
});

Deno.test("DST: wall clock stays at 8am", () => {
  const ev = parseIcal(FEED, "America/Detroit", new Date("2027-03-01T00:00:00Z"), new Date("2027-04-30T00:00:00Z"));
  const b = ev.filter((e) => e.title === "Men's Breakfast");
  assertEquals(b.map((e) => e.starts.toISOString()), ["2027-03-06T13:00:00.000Z", "2027-04-03T12:00:00.000Z"]);
});
