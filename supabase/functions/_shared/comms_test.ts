import { assert, assertEquals } from "jsr:@std/assert@1";
import { checkEmail, checkStageLine, wordCount } from "./comms.ts";

const story = Array(180).fill("word").join(" ") + "\nSee everything on the calendar: {calendar}";

Deno.test("email: good story-led email passes", () => assertEquals(checkEmail("What 40 of you are praying for", story), []));
Deno.test("email: too short, generic subject, no calendar", () => {
  const v = checkEmail("Freeway Weekly", "Short note.");
  assert(v.some((x) => x.includes("words")) && v.some((x) => x.includes("generic")) && v.some((x) => x.includes("calendar")));
});
Deno.test("email: event list is refused", () => {
  const list = story + "\nMen's breakfast Sat 8am\nKids night Fri 6pm\nPrayer Tue 7pm\nWomen's study Wed 9:30am";
  assert(checkEmail("Breakthrough", list).some((x) => x.includes("event list")));
});
Deno.test("stage line: one thing", () => {
  assertEquals(checkStageLine("If you want to be part of Breakthrough Month, you'll get a text from me this week, just reply."), []);
  assert(checkStageLine("Join us Friday; also sign up for camp and the men's breakfast and serve team and kids. Third. Fourth.").length >= 2);
});
Deno.test("word count ignores markdown", () => assertEquals(wordCount("## Hello **there** friend"), 3));
