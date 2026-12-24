import {
  closingSummary,
  currencyLabel,
  documentAmount,
  formatDateInZone,
  formatDateTimeInZone,
  formatPeriodEnd,
  readableEntryDescription,
  signedDocumentAmount,
  slashDate,
} from "./format.ts";

function assertEquals<T>(actual: T, expected: T) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`);
  }
}

Deno.test("dates are printed in the business time zone, not UTC", () => {
  // 22:30 UTC is already the next day in Aden (UTC+3).
  assertEquals(formatDateInZone("2026-12-05T22:30:00Z", "Asia/Aden"), "2026-12-06");
  assertEquals(formatDateInZone("2026-12-05T22:30:00Z", "UTC"), "2026-12-05");
  assertEquals(formatDateTimeInZone("2026-12-05T22:30:00Z", "Asia/Aden"), "2026-12-06 01:30");
  // An unknown zone falls back to the default instead of failing the PDF.
  assertEquals(formatDateInZone("2026-12-05T22:30:00Z", "Not/AZone"), "2026-12-06");
  assertEquals(formatDateInZone("2026-12-05T22:30:00Z", null), "2026-12-06");
});

Deno.test("the exclusive period end is shown as the last included day", () => {
  // A period through 6 December (Aden) ends at local midnight of the 7th.
  assertEquals(formatPeriodEnd("2026-12-06T21:00:00Z", "Asia/Aden"), "2026-12-06");
  assertEquals(formatPeriodEnd("2026-12-07T00:00:00+03:00", "Asia/Aden"), "2026-12-06");
});

Deno.test("a customer credit is never printed as an amount due", () => {
  assertEquals(closingSummary(-250.5), {
    label: "رصيد دائن للعميل",
    value: 250.5,
    owedByCustomer: false,
  });
  assertEquals(closingSummary(1200), {
    label: "الرصيد المستحق",
    value: 1200,
    owedByCustomer: true,
  });
  assertEquals(closingSummary(0).owedByCustomer, true);
});

Deno.test("documents print dates with slashes", () => {
  assertEquals(slashDate(formatDateInZone("2026-12-05T22:30:00Z", "Asia/Aden")), "2026/12/06");
});

Deno.test("amounts are grouped with at least two decimals", () => {
  assertEquals(documentAmount(129750), "129,750.00");
  assertEquals(documentAmount(1250.5), "1,250.50");
  // A third stored decimal (KWD, BHD, OMR) is never dropped.
  assertEquals(documentAmount(0.125), "0.125");
  assertEquals(documentAmount(-40), "40.00");
  assertEquals(signedDocumentAmount(-250.5), "250.50 له");
  assertEquals(signedDocumentAmount(1200), "1,200.00");
});

Deno.test("a corrected entry is described without the disputed entry's id", () => {
  const written = "قيمة مصححة للعملية c7afb9d8-2624-413f-87e1-4b781d406785";
  assertEquals(readableEntryDescription(written), "قيمة مصححة بعد اعتراض");
  assertEquals(readableEntryDescription(` ${written} `), "قيمة مصححة بعد اعتراض");
  // What a person wrote stays, however similar.
  for (const own of ["بضاعة", "قيمة مصححة للعملية رقم 12", `${written} حسب الاتفاق`]) {
    assertEquals(readableEntryDescription(own), own);
  }
  assertEquals(readableEntryDescription(null), "");
});

Deno.test("currencies are named in Arabic, unknown codes as themselves", () => {
  assertEquals(currencyLabel("YER"), { name: "ريال يمني", symbol: "ر.ي" });
  assertEquals(currencyLabel("xyz"), { name: "XYZ", symbol: "XYZ" });
});
