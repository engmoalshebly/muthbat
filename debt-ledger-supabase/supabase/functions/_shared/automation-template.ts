const symbols: Record<string, string> = { YER: "ر.ي", SAR: "ر.س", USD: "$" };

/** The symbol the app shows for a currency, or its code when it has none. */
export function currencySymbol(code: string): string {
  return symbols[code] ?? code;
}

/** Same shape as private.format_notification_amount: 2,000 or 1,050.50. */
export function formatAmount(amount: number): string {
  return new Intl.NumberFormat("en-US", {
    minimumFractionDigits: Number.isInteger(amount) ? 0 : 2,
    maximumFractionDigits: 2,
  }).format(amount);
}

/// Fills a reminder template. A variable this kind of rule does not fill (or
/// a typo) is dropped, so the customer never reads "{sla_days}" in a message.
export function renderTemplate(
  template: string,
  variables: Record<string, string | number>,
): string {
  return template
    .replace(/\{([A-Za-z_]+)\}/g, (_token, key: string) =>
      Object.hasOwn(variables, key) ? String(variables[key]) : "")
    .replace(/[ \t]{2,}/g, " ")
    .replace(/ ([،,.!؟])/g, "$1")
    .trim();
}
