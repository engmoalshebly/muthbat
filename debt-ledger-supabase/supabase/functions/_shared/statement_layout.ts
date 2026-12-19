// Footer geometry of the server-verified statement PDF, shared by
// generate-statement (which draws it) and combine-statements (which
// renumbers the pages of several statements bound into one file).

/** Keyword written into every statement PDF drawn with this layout. */
export const STATEMENT_LAYOUT_KEYWORD = "muthbat-official-document-v2";

/** «صفحة x من y», centred on the page. */
export const PAGE_LABEL_BASELINE = 28;
export const PAGE_LABEL_SIZE = 7.5;

/** The hairline above the footer, in PDF points from the bottom edge. */
export const FOOTER_RULE_Y = 38;

/** Ink colour of body text (#182E2C) as 0–1 RGB components. */
export const INK_RGB = [0x18 / 255, 0x2e / 255, 0x2c / 255] as const;

export function pageLabel(pageNumber: number, pageCount: number): string {
  return `صفحة ${pageNumber} من ${pageCount}`;
}
