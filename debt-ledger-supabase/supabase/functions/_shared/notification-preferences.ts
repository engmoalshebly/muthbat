export type Preferences = {
  push_enabled?: boolean;
  financial_enabled?: boolean;
  disputes_enabled?: boolean;
  reminders_enabled?: boolean;
  by_workspace?: Record<string, Partial<Preferences>>;
};

/// Newer apps keep separate customer and merchant switches in by_workspace;
/// older apps only write the shared columns, which remain the fallback.
export function workspacePreferences(
  stored: Preferences | null,
  workspace: unknown,
): Preferences | null {
  if (!stored) return null;
  const own = typeof workspace === "string"
    ? stored.by_workspace?.[workspace]
    : undefined;
  if (!own || typeof own !== "object") return stored;
  const pick = (key: keyof Omit<Preferences, "by_workspace">) =>
    typeof own[key] === "boolean" ? own[key] : stored[key];
  return {
    push_enabled: pick("push_enabled"),
    financial_enabled: pick("financial_enabled"),
    disputes_enabled: pick("disputes_enabled"),
    reminders_enabled: pick("reminders_enabled"),
  };
}

type Notice = { type: string; data?: Record<string, unknown> | null };

/// Which preference switch governs a notification, by workspace. Merchants
/// get no due reminders, so in the merchant workspace the fourth switch
/// («طلبات العملاء والربط») covers customer requests, link answers and
/// member invites, which otherwise only the master switch could silence.
export function preferenceCategory(
  notice: Notice,
): "financial_enabled" | "disputes_enabled" | "reminders_enabled" | null {
  const { type } = notice;
  const entity = notice.data?.entity_type;
  const merchant = notice.data?.workspace === "merchant";
  // Support replies and requests answer only to the master switch.
  if (entity === "support_request" || entity === "support_inbox") return null;
  if (type.startsWith("dispute") || type === "ledger_disputed" || entity === "dispute") {
    return "disputes_enabled";
  }
  if (["ledger_created", "ledger_confirmed"].includes(type)) return "financial_enabled";
  if (["reminder", "payment_due"].includes(type)) return "reminders_enabled";
  if (merchant) {
    // The credit-limit alert is about a customer's balance.
    if (type === "system" && entity === "business_customer") return "financial_enabled";
    // A customer says they paid: money, like the payment it becomes.
    if (type === "system" && entity === "payment_notice") return "financial_enabled";
    if (type === "link_request" || type === "system") return "reminders_enabled";
  }
  return null;
}

/// Whether [notice] may be pushed to the phone under [prefs].
export function pushAllowed(prefs: Preferences | null, notice: Notice): boolean {
  if (!prefs) return true;
  if (prefs.push_enabled === false) return false;
  const category = preferenceCategory(notice);
  return category === null || prefs[category] !== false;
}
