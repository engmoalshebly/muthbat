import { preferenceCategory, pushAllowed, workspacePreferences } from "../../_shared/notification-preferences.ts";

function assertEquals(actual: unknown, expected: unknown, message: string) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`${message}: got ${JSON.stringify(actual)}`);
  }
}

Deno.test("workspace switches override the shared ones only for that workspace", () => {
  const stored = {
    push_enabled: true,
    financial_enabled: true,
    disputes_enabled: true,
    reminders_enabled: true,
    by_workspace: { merchant: { push_enabled: false } },
  };
  assertEquals(workspacePreferences(stored, "merchant")?.push_enabled, false, "merchant push");
  assertEquals(workspacePreferences(stored, "merchant")?.financial_enabled, true, "unset key falls back");
  assertEquals(workspacePreferences(stored, "customer")?.push_enabled, true, "customer keeps shared value");
  assertEquals(workspacePreferences(stored, undefined)?.push_enabled, true, "no workspace keeps shared value");
  assertEquals(workspacePreferences(null, "customer"), null, "no stored preferences");
});

Deno.test("merchant notifications fall under switches the merchant can see", () => {
  const merchant = (type: string, entity?: string) => ({
    type,
    data: { workspace: "merchant", entity_type: entity },
  });
  assertEquals(preferenceCategory(merchant("system", "business_customer")), "financial_enabled", "credit limit");
  assertEquals(preferenceCategory(merchant("system", "payment_notice")), "financial_enabled", "payment notice");
  assertEquals(preferenceCategory(merchant("system", "shop_request")), "reminders_enabled", "shop request");
  assertEquals(preferenceCategory(merchant("link_request", "link_request")), "reminders_enabled", "link answer");
  assertEquals(preferenceCategory(merchant("ledger_disputed", "dispute")), "disputes_enabled", "dispute");
  assertEquals(
    preferenceCategory({ type: "system", data: { workspace: "customer", entity_type: "shop_request" } }),
    null,
    "customer system notices keep only the master switch",
  );
  assertEquals(preferenceCategory(merchant("system", "support_request")), null, "support reply");
  assertEquals(preferenceCategory(merchant("system", "support_inbox")), null, "support inbox");
  const prefs = { push_enabled: true, financial_enabled: true, disputes_enabled: true, reminders_enabled: false };
  assertEquals(pushAllowed(prefs, merchant("system", "shop_request")), false, "requests switched off");
  assertEquals(pushAllowed(prefs, merchant("ledger_disputed", "dispute")), true, "disputes still on");
  assertEquals(pushAllowed({ ...prefs, push_enabled: false }, merchant("ledger_confirmed")), false, "master switch");
  assertEquals(pushAllowed(null, merchant("ledger_confirmed")), true, "no preferences");
});
