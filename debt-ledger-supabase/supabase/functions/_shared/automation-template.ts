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
