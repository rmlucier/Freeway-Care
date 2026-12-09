import { assert, assertEquals } from "jsr:@std/assert@1";
import { checkDraft, type Banned } from "./voice.ts";

const banned: Banned[] = [
  { phrase: "just wanted to reach out", is_regex: false, scope: "all" },
  { phrase: "—", is_regex: false, scope: "all" },
  { phrase: ";", is_regex: false, scope: "all" },
  { phrase: "fam", is_regex: false, scope: "opener" },
];
const op = { kind: "opener" as const };

Deno.test("a normal opener passes", () => assertEquals(checkDraft("hey man, how'd the interview go?", banned, op), []));
Deno.test("banned phrase, em dash, semicolon", () => {
  assertEquals(checkDraft("Just wanted to reach out — hope you're ok; praying", banned, op).length, 3);
});
Deno.test("scope: opener-only phrase doesn't apply to batches", () => {
  assertEquals(checkDraft("merry christmas fam", banned, { kind: "batch" }), []);
  assertEquals(checkDraft("merry christmas fam", banned, op).length, 1);
});
Deno.test("more than 2 sentences, unless the profile says long texts", () => {
  const t = "Hey. How are you. Coffee soon?";
  assertEquals(checkDraft(t, banned, op), ["3 sentences (max 2)"]);
  assertEquals(checkDraft(t, banned, { kind: "opener", profileMd: "Sends longer texts, multiple sentences." }), []);
});
Deno.test("exclamations, length, grateful, lowercase, exact dates", () => {
  assertEquals(checkDraft("Great to see you! Loved it!", banned, op), ["exclamation marks on more than one sentence"]);
  assertEquals(checkDraft("a".repeat(161), banned, op), ["161 characters (max 160)"]);
  assertEquals(checkDraft("I'm so grateful for you", banned, { kind: "opener", closeness: "newer" }).length, 1);
  assertEquals(checkDraft("I'm so grateful for you", banned, { kind: "opener", closeness: "close" }), []);
  assertEquals(checkDraft("Hey how was it", banned, { kind: "opener", profileMd: "texts in all lowercase" }).length, 1);
  assertEquals(checkDraft("how did your March 3rd interview go?", banned, op), ["exact date (say it the way people remember it)"]);
});

import { checkBatchVariation } from "./voice.ts";
Deno.test("batch: same first 4 words rejected", () => {
  const v = checkBatchVariation(["hey man you coming thursday?", "Hey man, you coming thursday night?"]);
  assertEquals(v.length, 1);
});
Deno.test("batch: one shape over 20% rejected; a varied batch passes", () => {
  const same = ["hey bob coming?", "hey sue coming?", "hey al coming?", "hey jo coming?", "hey kim coming?"];
  assert(checkBatchVariation(same).some((p) => /share one pattern/.test(p)));
  const varied = [
    "you coming christmas eve?",
    "save you a seat thursday at 5. would love to have you guys there",
    "christmas eve service is thursday, bring the kids",
    "merry christmas man. hope to see you thursday",
    "thinking about you this week, you around for christmas eve?",
  ];
  assertEquals(checkBatchVariation(varied), []);
});
