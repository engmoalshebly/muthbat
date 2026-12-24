import { assertEquals } from "https://deno.land/std@0.224.0/assert/mod.ts";
import { directoryRefusal } from "../../_shared/directory-error.ts";

Deno.test("a refusal by the database is answered with a 4xx", () => {
  assertEquals(directoryRefusal({ code: "P0001", message: "Customer not found" })?.status, 422);
  assertEquals(directoryRefusal({ code: "P0001", message: "Business is not active" })?.code, "business_inactive");
  assertEquals(directoryRefusal({ code: "55000", message: "store_suspended" })?.code, "store_suspended");
  assertEquals(directoryRefusal({ code: "42501", message: "Not authorized" })?.status, 403);
  for (const code of ["22023", "22P02", "23505", "23503", "23514"]) {
    assertEquals(directoryRefusal({ code })?.status, 422, code);
  }
});

Deno.test("a temporary or unknown failure is left to be retried", () => {
  for (const code of ["40001", "40P01", "55P03", "57014", "53300", "08006", "PGRST202", "PLN01", ""]) {
    assertEquals(directoryRefusal({ code }), null, code);
  }
  assertEquals(directoryRefusal({ code: "P0001", message: "customer_exists" }), null);
  assertEquals(directoryRefusal(new Error("fetch failed")), null);
  assertEquals(directoryRefusal(null), null);
});
