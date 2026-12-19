import { bidiRuns, hasRtl, visualPieces } from "./pdf_text.ts";

function assertEquals<T>(actual: T, expected: T) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

const words = (text: string) =>
  visualPieces(text).map((piece) => (piece.gap ? "_" : piece.text));

Deno.test("text with no Arabic letter is drawn as one left-to-right piece", () => {
  assertEquals(hasRtl("2026/12/19"), false);
  assertEquals(words("1,250.00"), ["1,250.00"]);
  assertEquals(words("AB12-CD"), ["AB12-CD"]);
  assertEquals(words(""), []);
});

Deno.test("numbers inside Arabic keep their digit order", () => {
  // Logical «دفعة رقم 15»: the number is the leftmost piece, unreversed.
  assertEquals(words("دفعة رقم 15"), ["15", "_", "رقم", "_", "دفعة"]);
  assertEquals(words("من 2026/11/01 إلى 2026/12/19"), [
    "2026/12/19",
    "_",
    "إلى",
    "_",
    "2026/11/01",
    "_",
    "من",
  ]);
  assertEquals(words("12,000.00 له"), ["له", "_", "12,000.00"]);
});

Deno.test("Latin text and the number after it read together", () => {
  assertEquals(bidiRuns("ريال يمني (YER)"), [
    { text: "ريال يمني (", rtl: true },
    { text: "YER", rtl: false },
    { text: ")", rtl: true },
  ]);
  assertEquals(bidiRuns("رمز AB 12"), [
    { text: "رمز ", rtl: true },
    { text: "AB 12", rtl: false },
  ]);
});

Deno.test("brackets are mirrored in right-to-left text", () => {
  // fontkit reverses the Arabic word, so the swapped brackets end up
  // facing the right way: «(مدين)» reads correctly.
  assertEquals(words("عليه (مدين)"), [")مدين(", "_", "عليه"]);
  assertEquals(words("ريال يمني (YER)"), ["(", "YER", ")", "_", "يمني", "_", "ريال"]);
});
