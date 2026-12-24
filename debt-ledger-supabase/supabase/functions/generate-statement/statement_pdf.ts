// The server-verified customer statement, drawn in Muthbat's one house
// style for documents (the app's OfficialDocument): brand strip, letterhead
// with the Muthbat logo, info panel, headline figures, a ledger table with
// an opening-balance row and a totals row, a framed closing balance, the
// verification code and a footer on every page.
//
// pdf-lib has no layout engine, so everything is placed by hand. Positions
// are worked in "top" coordinates (points down from the top edge) and
// turned into PDF coordinates only when drawn. Right-to-left lines go
// through placeLine (_shared/pdf_text.ts), which fixes numbers and Latin
// inside Arabic and mirrors brackets.

import {
  type Color,
  PDFDocument,
  type PDFFont,
  type PDFImage,
  type PDFPage,
  rgb,
} from "npm:pdf-lib@1.17.1";
import fontkit from "npm:@pdf-lib/fontkit@1.1.1";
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
import { placeLine } from "../_shared/pdf_text.ts";
import {
  FOOTER_RULE_Y,
  PAGE_LABEL_BASELINE,
  PAGE_LABEL_SIZE,
  pageLabel,
  STATEMENT_LAYOUT_KEYWORD,
} from "../_shared/statement_layout.ts";

export type StatementHeader = {
  id: string;
  scope: "business_customer" | "customer_consolidated";
  business_id: string | null;
  business_customer_id: string | null;
  customer_id: string;
  period_from: string;
  period_to: string;
  currency_code: string;
  opening_balance: number;
  total_debits: number;
  total_credits: number;
  closing_balance: number;
  verification_code: string;
  snapshot_sha256_hex: string | null;
  pdf_object_path: string | null;
  created_at: string;
};

export type StatementItem = {
  item_order: number;
  occurred_at: string;
  description_snapshot: string;
  debit_amount: number;
  credit_amount: number;
  running_balance: number;
  confirmation_status: string;
};

export type BusinessInfo = {
  name: string;
  businessType?: string | null;
  city?: string | null;
  address?: string | null;
  contactPhone?: string | null;
  timezone?: string | null;
};

export type CustomerInfo = {
  name: string;
  phoneLast4?: string | null;
  globalCode?: string | null;
  note?: string | null;
};

// ---------------------------------------------------------------------------
// Bundled files.

// The fonts and logos ship with the function (static_files in config.toml),
// so a statement never depends on a third-party host being reachable. The
// network copy of a font is only a fallback for a deployment made without
// the static files; a missing logo is left out rather than failing the PDF.
const tajawalSourceBase =
  "https://raw.githubusercontent.com/google/fonts/main/ofl/tajawal/";
const fileCache = new Map<string, Uint8Array>();

async function readBundled(path: string): Promise<Uint8Array> {
  const cached = fileCache.get(path);
  if (cached) return cached;
  const bytes = await Deno.readFile(new URL(`./${path}`, import.meta.url));
  fileCache.set(path, bytes);
  return bytes;
}

async function loadFont(fileName: string): Promise<Uint8Array> {
  try {
    return await readBundled(`fonts/${fileName}`);
  } catch (bundledError) {
    console.warn("Bundled statement font unavailable, using network copy", {
      fileName,
      error: String(bundledError),
    });
    const response = await fetch(`${tajawalSourceBase}${fileName}`);
    if (!response.ok) throw new Error("statement_font_unavailable");
    const bytes = new Uint8Array(await response.arrayBuffer());
    fileCache.set(`fonts/${fileName}`, bytes);
    return bytes;
  }
}

async function loadAsset(fileName: string): Promise<Uint8Array | null> {
  try {
    return await readBundled(`assets/${fileName}`);
  } catch (error) {
    console.warn("Bundled statement asset unavailable", { fileName, error: String(error) });
    return null;
  }
}

// ---------------------------------------------------------------------------
// Palette (the app's AppDocumentColors) and page geometry.

function hex(value: string): Color {
  const n = parseInt(value.slice(1), 16);
  return rgb(((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255);
}

const brand = hex("#086452");
const brandDark = hex("#05483D");
const brandSoft = hex("#E3F4EE");
const gold = hex("#E69A23");
const ink = hex("#182E2C");
const muted = hex("#334B49");
const line = hex("#E2E8F0");
const zebra = hex("#F5F8F7");
const debtColor = hex("#B63743");
const creditColor = hex("#16845B");
const white = rgb(1, 1, 1);

// A4, with the app's margins (34 at the sides, 30 at the top).
const PAGE_W = 595.28;
const PAGE_H = 841.89;
const LEFT = 34;
const RIGHT = PAGE_W - 34;
const CONTENT_W = RIGHT - LEFT;
const TOP = 30;
/** Lowest top-coordinate body content may reach before the footer. */
const CONTENT_BOTTOM = PAGE_H - FOOTER_RULE_Y - 10;
const RADIUS = 5;

type Align = "right" | "left" | "center";
type Fonts = { regular: PDFFont; medium: PDFFont; bold: PDFFont };

/** A rounded rectangle as an SVG path in top coordinates. */
function roundedPath(
  x: number,
  top: number,
  w: number,
  h: number,
  r: number,
  corners = { tl: true, tr: true, br: true, bl: true },
): string {
  const k = 0.5523 * r;
  const p = (v: number) => v.toFixed(2);
  let d = `M ${p(x + (corners.tl ? r : 0))} ${p(top)} H ${p(x + w - (corners.tr ? r : 0))}`;
  if (corners.tr) d += ` C ${p(x + w - r + k)} ${p(top)} ${p(x + w)} ${p(top + r - k)} ${p(x + w)} ${p(top + r)}`;
  d += ` V ${p(top + h - (corners.br ? r : 0))}`;
  if (corners.br) d += ` C ${p(x + w)} ${p(top + h - r + k)} ${p(x + w - r + k)} ${p(top + h)} ${p(x + w - r)} ${p(top + h)}`;
  d += ` H ${p(x + (corners.bl ? r : 0))}`;
  if (corners.bl) d += ` C ${p(x + r - k)} ${p(top + h)} ${p(x)} ${p(top + h - r + k)} ${p(x)} ${p(top + h - r)}`;
  d += ` V ${p(top + (corners.tl ? r : 0))}`;
  if (corners.tl) d += ` C ${p(x)} ${p(top + r - k)} ${p(x + r - k)} ${p(top)} ${p(x + r)} ${p(top)}`;
  return `${d} Z`;
}

function confirmationNote(status: string): string | null {
  const labels: Record<string, string> = {
    pending: "بانتظار التأكيد",
    rejected: "مرفوض",
  };
  return labels[status] ?? null;
}

// ---------------------------------------------------------------------------

/**
 * The faint Muthbat mark behind each page. "brand" is the usual mark, "free"
 * is the free plan's stronger mark with a footer line, and "none" is for paid
 * plans once limits are enforced.
 */
export type StatementWatermark = "brand" | "free" | "none";

export async function buildStatementPdf(
  header: StatementHeader,
  items: StatementItem[],
  business: BusinessInfo,
  customer: CustomerInfo,
  businessLogo?: { bytes: Uint8Array; extension: string } | null,
  platformLogoBytes?: Uint8Array | null,
  watermark: StatementWatermark = "brand",
): Promise<Uint8Array> {
  const pdfDoc = await PDFDocument.create();
  pdfDoc.registerFontkit(fontkit);
  const [regularBytes, mediumBytes, boldBytes, logoBytes, markBytes] = await Promise.all([
    loadFont("Tajawal-Regular.ttf"),
    loadFont("Tajawal-Medium.ttf"),
    loadFont("Tajawal-Bold.ttf"),
    loadAsset("brand_horizontal_ar.png"),
    loadAsset("brand_mark.png"),
  ]);
  const fonts: Fonts = {
    regular: await pdfDoc.embedFont(regularBytes, { subset: false }),
    medium: await pdfDoc.embedFont(mediumBytes, { subset: false }),
    bold: await pdfDoc.embedFont(boldBytes, { subset: false }),
  };

  async function embedPng(bytes: Uint8Array | null | undefined, what: string): Promise<PDFImage | null> {
    if (!bytes) return null;
    try {
      return await pdfDoc.embedPng(bytes);
    } catch (error) {
      console.warn(`Unable to embed ${what} in statement:`, error);
      return null;
    }
  }
  const muthbatLogo = await embedPng(logoBytes, "Muthbat logo");
  const muthbatMark = await embedPng(markBytes, "Muthbat mark") ??
    await embedPng(platformLogoBytes, "Muthbat watermark");
  let issuerLogo: PDFImage | null = null;
  if (businessLogo) {
    try {
      issuerLogo = businessLogo.extension === "png"
        ? await pdfDoc.embedPng(businessLogo.bytes)
        : await pdfDoc.embedJpg(businessLogo.bytes);
    } catch (error) {
      console.warn("Unable to embed business logo in statement:", error);
    }
  }

  // ---- Text -------------------------------------------------------------

  const measure = (value: string, size: number, font: PDFFont) =>
    placeLine(value, size, font).width;

  /** Draws one line; [x] is its right edge, left edge or centre. */
  function text(
    target: PDFPage,
    value: string,
    x: number,
    baseline: number,
    size: number,
    font: PDFFont = fonts.regular,
    color: Color = ink,
    align: Align = "right",
  ) {
    const line = placeLine(value, size, font);
    const left = align === "right" ? x - line.width : align === "center" ? x - line.width / 2 : x;
    for (const piece of line.pieces) {
      target.drawText(piece.text, { x: left + piece.x, y: PAGE_H - baseline, size, font, color });
    }
  }

  /** [value] cut to [maxWidth], ending in an ellipsis when cut. */
  function fit(value: string, maxWidth: number, size: number, font: PDFFont): string {
    if (measure(value, size, font) <= maxWidth) return value;
    let chars = Array.from(value);
    while (chars.length > 1 && measure(`${chars.join("").trimEnd()}…`, size, font) > maxWidth) {
      chars = chars.slice(0, -1);
    }
    return `${chars.join("").trimEnd()}…`;
  }

  /** Word-wrapped lines of [value], at most [maxLines]. */
  function wrap(value: string, maxWidth: number, size: number, font: PDFFont, maxLines: number): string[] {
    const words = value.split(/\s+/).filter(Boolean);
    const lines: string[] = [];
    let current = "";
    for (const word of words) {
      const candidate = current ? `${current} ${word}` : word;
      if (!current || measure(candidate, size, font) <= maxWidth) {
        current = candidate;
      } else {
        lines.push(current);
        current = word;
      }
    }
    if (current) lines.push(current);
    if (lines.length > maxLines) {
      const rest = lines.slice(maxLines - 1).join(" ");
      lines.length = maxLines - 1;
      lines.push(fit(rest, maxWidth, size, font));
    }
    return lines.map((l) => fit(l, maxWidth, size, font));
  }

  // ---- Shapes -------------------------------------------------------------

  function box(
    target: PDFPage,
    x: number,
    top: number,
    w: number,
    h: number,
    options: { fill?: Color; border?: Color; borderWidth?: number; corners?: { tl: boolean; tr: boolean; br: boolean; bl: boolean } },
  ) {
    target.drawSvgPath(roundedPath(x, top, w, h, RADIUS, options.corners), {
      x: 0,
      y: PAGE_H,
      color: options.fill,
      borderColor: options.border,
      borderWidth: options.border ? options.borderWidth ?? 0.8 : 0,
    });
  }

  function rect(target: PDFPage, x: number, top: number, w: number, h: number, color: Color) {
    target.drawRectangle({ x, y: PAGE_H - top - h, width: w, height: h, color });
  }

  function hLine(target: PDFPage, top: number, color: Color, thickness: number, x1 = LEFT, x2 = RIGHT) {
    target.drawLine({ start: { x: x1, y: PAGE_H - top }, end: { x: x2, y: PAGE_H - top }, thickness, color });
  }

  // ---- What the statement says ------------------------------------------

  const zone = business.timezone;
  const currency = currencyLabel(header.currency_code);
  const from = slashDate(formatDateInZone(header.period_from, zone));
  const to = slashDate(formatPeriodEnd(header.period_to, zone));
  const issuedAt = formatDateTimeInZone(header.created_at, zone).replace(/^(\S+) /, (_, d) => `${slashDate(d)}  `);
  const issuer = business.name?.trim() || "مُثبَت";
  const consolidated = header.scope === "customer_consolidated";
  const issuerDetail = consolidated && !header.business_id
    ? "كشف موحد من جميع المتاجر"
    : [
      business.businessType,
      [business.city, business.address].filter((v) => v && v.trim()).join(" - "),
      business.contactPhone,
    ].filter((v) => v && v.trim()).join("  •  ");
  const title = "كشف حساب عميل";
  const subtitle = [
    customer.globalCode ? `رمز العميل ${customer.globalCode}` : null,
    consolidated && header.business_id ? "كشف موحد" : null,
  ].filter(Boolean).join("  •  ");
  const notice = `كشف موثق من خادم مُثبَت  •  رمز التحقق ${header.verification_code}`;
  const runningTitle = `${customer.name} • ${header.currency_code}`;

  pdfDoc.setTitle(`كشف حساب ${customer.name}`);
  pdfDoc.setAuthor(issuer);
  pdfDoc.setCreator("مُثبَت");
  pdfDoc.setProducer("مُثبَت");
  pdfDoc.setKeywords([STATEMENT_LAYOUT_KEYWORD]);

  // ---- Pages --------------------------------------------------------------

  function addPage(): PDFPage {
    const target = pdfDoc.addPage([PAGE_W, PAGE_H]);
    if (muthbatMark && watermark !== "none") {
      const size = muthbatMark.scaleToFit(230, 230);
      target.drawImage(muthbatMark, {
        x: (PAGE_W - size.width) / 2,
        y: (PAGE_H - size.height) / 2,
        width: size.width,
        height: size.height,
        opacity: watermark === "free" ? 0.08 : 0.035,
      });
    }
    rect(target, 0, 0, PAGE_W, 5, brand);
    rect(target, 0, 5, PAGE_W, 1.4, gold);
    return target;
  }

  /** The full letterhead of the first page; returns where the body starts. */
  function letterhead(target: PDFPage): number {
    const rowH = 38;
    let logoW = 0;
    if (muthbatLogo) {
      const size = muthbatLogo.scaleToFit(160, rowH);
      logoW = size.width;
      target.drawImage(muthbatLogo, { x: LEFT, y: PAGE_H - TOP - rowH, width: size.width, height: size.height });
    } else {
      logoW = measure("مُثبَت", 20, fonts.bold);
      text(target, "مُثبَت", LEFT, TOP + 26, 20, fonts.bold, brand, "left");
    }
    let nameRight = RIGHT;
    if (issuerLogo) {
      const size = issuerLogo.scaleToFit(rowH, rowH);
      target.drawImage(issuerLogo, {
        x: RIGHT - size.width,
        y: PAGE_H - TOP - (rowH + size.height) / 2,
        width: size.width,
        height: size.height,
      });
      nameRight = RIGHT - size.width - 8;
    }
    const nameWidth = nameRight - LEFT - logoW - 20;
    if (issuerDetail) {
      text(target, fit(issuer, nameWidth, 16, fonts.bold), nameRight, TOP + 17, 16, fonts.bold, brandDark);
      text(target, fit(issuerDetail, nameWidth, 8.5, fonts.regular), nameRight, TOP + 31, 8.5, fonts.regular, muted);
    } else {
      text(target, fit(issuer, nameWidth, 16, fonts.bold), nameRight, TOP + 24, 16, fonts.bold, brandDark);
    }

    let y = TOP + rowH + 10;
    rect(target, LEFT, y, CONTENT_W, 1.2, brand);
    y += 1.2 + 14;

    // Title on the right, issue date on the left.
    const titleBaseline = y + 15;
    text(target, title, RIGHT, titleBaseline, 19, fonts.bold, ink);
    text(target, "تاريخ الإصدار", LEFT, titleBaseline - 10, 7.5, fonts.regular, muted, "left");
    text(target, issuedAt, LEFT, titleBaseline, 9, fonts.medium, ink, "left");
    y = titleBaseline + 4;
    if (subtitle) {
      text(target, fit(subtitle, CONTENT_W - 120, 9, fonts.regular), RIGHT, y + 10, 9, fonts.regular, muted);
      y += 13;
    }

    // Info panel.
    y += 10;
    const panelH = 33;
    box(target, LEFT, y, CONTENT_W, panelH, { fill: white, border: line });
    const info: Array<[string, string, number]> = [
      ["العميل", customer.name, 2],
      ["العملة", `${currency.name} (${header.currency_code})`, 1.5],
      ["الفترة", `من ${from} إلى ${to}`, 2],
      ["عدد الحركات", `${items.length}`, 0.85],
    ];
    const flexTotal = info.reduce((sum, [, , flex]) => sum + flex, 0);
    let cellRight = RIGHT;
    info.forEach(([label, value, flex], i) => {
      const w = (CONTENT_W * flex) / flexTotal;
      if (i > 0) {
        target.drawLine({
          start: { x: cellRight, y: PAGE_H - y },
          end: { x: cellRight, y: PAGE_H - y - panelH },
          thickness: 0.8,
          color: line,
        });
      }
      text(target, label, cellRight - 9, y + 13, 7.5, fonts.regular, muted);
      text(target, fit(value, w - 18, 9.5, fonts.bold), cellRight - 9, y + 26, 9.5, fonts.bold, ink);
      cellRight -= w;
    });
    y += panelH + 14;

    // Headline figures, each a card with a coloured top edge.
    const closing = closingSummary(header.closing_balance);
    const figures: Array<[string, string, Color]> = [
      ["رصيد أول المدة", signedDocumentAmount(header.opening_balance), ink],
      ["إجمالي عليه (مدين)", documentAmount(header.total_debits), debtColor],
      ["إجمالي له (دائن)", documentAmount(header.total_credits), creditColor],
      [closing.label, documentAmount(closing.value), closing.owedByCustomer ? brand : creditColor],
    ];
    const gap = 7;
    const cardW = (CONTENT_W - gap * 3) / 4;
    const cardH = 39;
    figures.forEach(([label, value, color], i) => {
      const x = RIGHT - (i + 1) * cardW - i * gap;
      const edge = color === ink ? brand : color;
      box(target, x, y, cardW, cardH, { fill: edge });
      box(target, x, y + 2.4, cardW, cardH - 2.4, { fill: white, corners: { tl: false, tr: false, br: true, bl: true } });
      box(target, x, y, cardW, cardH, { border: line });
      text(target, label, x + cardW - 9, y + 15, 7.5, fonts.regular, muted);
      text(target, fit(value, cardW - 18, 12, fonts.bold), x + cardW - 9, y + 30, 12, fonts.bold, color);
    });
    y += cardH;

    // Section heading.
    y += 16;
    rect(target, RIGHT - 3, y, 3, 13, gold);
    text(target, "تفاصيل الحركات", RIGHT - 9, y + 10.5, 11.5, fonts.bold, brandDark);
    text(target, `المبالغ بـ${currency.name}`, LEFT, y + 10, 8, fonts.regular, muted, "left");
    return y + 13 + 7;
  }

  /** The slim header of every later page; returns where the body starts. */
  function runningHeader(target: PDFPage): number {
    const baseline = TOP + 10;
    text(target, fit(`${issuer}  •  ${title}`, CONTENT_W * 0.6, 9, fonts.bold), RIGHT, baseline, 9, fonts.bold, brandDark);
    let x = LEFT;
    if (muthbatMark) {
      const size = muthbatMark.scaleToFit(16, 16);
      target.drawImage(muthbatMark, { x, y: PAGE_H - baseline - 4, width: size.width, height: size.height });
      x += size.width + 10;
    }
    text(target, fit(runningTitle, CONTENT_W * 0.35, 8, fonts.regular), x, baseline, 8, fonts.regular, muted, "left");
    hLine(target, baseline + 7, brand, 0.8);
    return baseline + 7 + 10;
  }

  // ---- Table ----------------------------------------------------------------

  type Column = { title: string; flex: number; kind: "center" | "text" | "numeric"; left: number; right: number };
  const columns: Column[] = [
    { title: "التاريخ", flex: 1.25, kind: "center", left: 0, right: 0 },
    { title: "البيان", flex: 3.3, kind: "text", left: 0, right: 0 },
    { title: "عليه (مدين)", flex: 1.3, kind: "numeric", left: 0, right: 0 },
    { title: "له (دائن)", flex: 1.3, kind: "numeric", left: 0, right: 0 },
    { title: "الرصيد", flex: 1.45, kind: "numeric", left: 0, right: 0 },
  ];
  {
    const total = columns.reduce((sum, c) => sum + c.flex, 0);
    let right = RIGHT;
    for (const column of columns) {
      column.right = right;
      column.left = right - (CONTENT_W * column.flex) / total;
      right = column.left;
    }
  }
  const PAD = 6;
  const BODY = 8.4;
  const BODY_LINE = 10.5;
  const DETAIL = 7;
  const DETAIL_LINE = 9;

  type Cell = { text: string; color?: Color; bold?: boolean };
  type Row = { cells: Cell[]; lines: string[]; details: string[]; fill?: Color; total?: boolean };

  function cellText(target: PDFPage, column: Column, cell: Cell, baseline: number, size: number, font: PDFFont, color: Color) {
    if (!cell.text) return;
    const width = column.right - column.left - PAD * 2;
    const value = fit(cell.text, width, size, font);
    if (column.kind === "numeric") text(target, value, column.left + PAD, baseline, size, font, color, "left");
    else if (column.kind === "center") text(target, value, (column.left + column.right) / 2, baseline, size, font, color, "center");
    else text(target, value, column.right - PAD, baseline, size, font, color, "right");
  }

  function tableHeader(target: PDFPage, top: number): number {
    const h = 19;
    rect(target, LEFT, top, CONTENT_W, h, brand);
    for (const column of columns) {
      cellText(target, column, { text: column.title }, top + h / 2 + 2.9, 8.2, fonts.bold, white);
    }
    return top + h;
  }

  function rowHeight(row: Row): number {
    const block = row.lines.length * BODY_LINE + row.details.length * DETAIL_LINE;
    return Math.max(19, block + 8);
  }

  function drawRow(target: PDFPage, row: Row, top: number, h: number) {
    if (row.fill) rect(target, LEFT, top, CONTENT_W, h, row.fill);
    if (row.total) hLine(target, top + 0.5, brand, 1);
    hLine(target, top + h, line, 0.6);
    const size = row.total ? 8.6 : BODY;
    const middle = top + h / 2 + size * 0.35;
    columns.forEach((column, i) => {
      const cell = row.cells[i] ?? { text: "" };
      const font = cell.bold || row.total ? fonts.bold : fonts.regular;
      const color = cell.color ?? ink;
      if (column.kind !== "text") {
        cellText(target, column, cell, middle, size, font, color);
        return;
      }
      // The description: wrapped lines, then smaller detail lines.
      const block = row.lines.length * BODY_LINE + row.details.length * DETAIL_LINE;
      let baseline = top + (h - block) / 2 + BODY_LINE * 0.74;
      for (const value of row.lines) {
        text(target, value, column.right - PAD, baseline, size, font, color);
        baseline += BODY_LINE;
      }
      baseline += (DETAIL_LINE - BODY_LINE) * 0.6;
      for (const value of row.details) {
        text(target, value, column.right - PAD, baseline, DETAIL, fonts.regular, muted);
        baseline += DETAIL_LINE;
      }
    });
  }

  const descWidth = columns[1].right - columns[1].left - PAD * 2;
  const rows: Row[] = [{
    cells: [
      { text: from, color: muted },
      { text: "", bold: true }, // the description below is set in bold
      { text: "" },
      { text: "" },
      { text: signedDocumentAmount(header.opening_balance), bold: true },
    ],
    lines: ["رصيد أول المدة"],
    details: [],
  }];
  for (const item of items) {
    const description = readableEntryDescription(item.description_snapshot) || "حركة مالية";
    const note = confirmationNote(item.confirmation_status);
    rows.push({
      cells: [
        { text: slashDate(formatDateInZone(item.occurred_at, zone)) },
        { text: "" },
        { text: item.debit_amount > 0 ? documentAmount(item.debit_amount) : "", color: debtColor },
        { text: item.credit_amount > 0 ? documentAmount(item.credit_amount) : "", color: creditColor },
        { text: signedDocumentAmount(item.running_balance) },
      ],
      lines: wrap(description, descWidth, BODY, fonts.regular, 3),
      details: note ? [note] : [],
    });
  }
  rows.forEach((row, i) => {
    if (i % 2 === 1) row.fill = zebra;
  });
  if (items.length > 0) {
    rows.push({
      cells: [
        { text: "" },
        { text: "" },
        { text: documentAmount(header.total_debits), color: debtColor },
        { text: documentAmount(header.total_credits), color: creditColor },
        { text: signedDocumentAmount(header.closing_balance) },
      ],
      lines: ["الإجمالي ورصيد آخر المدة"],
      details: [],
      fill: brandSoft,
      total: true,
    });
  }

  // ---- Lay the body out ---------------------------------------------------

  let page = addPage();
  let y = letterhead(page);
  y = tableHeader(page, y);

  /** Moves to a new page when [height] does not fit; returns the top. */
  function ensure(height: number, withTableHeader: boolean): number {
    if (y + height <= CONTENT_BOTTOM) return y;
    page = addPage();
    y = runningHeader(page);
    if (withTableHeader) y = tableHeader(page, y);
    return y;
  }

  for (const row of rows) {
    const h = rowHeight(row);
    ensure(h, true);
    drawRow(page, row, y, h);
    y += h;
  }

  function note(value: string) {
    const lines = wrap(value, CONTENT_W - 10, 7.5, fonts.regular, 3);
    ensure(6 + lines.length * 10, false);
    y += 6;
    for (const l of lines) {
      page.drawCircle({ x: RIGHT - 1.5, y: PAGE_H - y - 4.5, size: 1.5, color: muted });
      text(page, l, RIGHT - 8, y + 7.5, 7.5, fonts.regular, muted);
      y += 10;
    }
  }
  if (items.length === 0) note("لا توجد حركات خلال الفترة المحددة.");

  // Closing balance: a framed band, label on the right, amount on the left.
  {
    const balance = Number(header.closing_balance) || 0;
    const owed = balance >= 0;
    const tone = owed ? (balance === 0 ? brand : debtColor) : creditColor;
    const label = owed
      ? (balance === 0 ? "الحساب مسدد بالكامل" : "الرصيد المستحق على العميل")
      : "رصيد دائن لصالح العميل";
    const caption = `رصيد النهاية: ${signedDocumentAmount(balance)}  •  حتى ${to}`;
    const h = 46;
    ensure(12 + h, false);
    y += 12;
    box(page, LEFT, y, CONTENT_W, h, { fill: white, border: tone, borderWidth: 1 });
    box(page, RIGHT - 5, y, 5, h, { fill: tone, corners: { tl: false, tr: true, br: true, bl: false } });
    text(page, label, RIGHT - 5 - 12, y + 20.5, 10.5, fonts.bold, ink);
    text(page, caption, RIGHT - 5 - 12, y + 33, 7.5, fonts.regular, muted);
    const amount = documentAmount(balance);
    const unitWidth = measure(currency.symbol, 10, fonts.medium);
    text(page, currency.symbol, LEFT + 14, y + 29, 10, fonts.medium, tone, "left");
    text(page, amount, LEFT + 14 + unitWidth + 5, y + 29, 16, fonts.bold, tone, "left");
    y += h;
  }

  // Verification: the code a reader checks this copy against.
  {
    const h = 44;
    ensure(10 + h, false);
    y += 10;
    box(page, LEFT, y, CONTENT_W, h, { fill: zebra, border: line });
    rect(page, RIGHT - 3 - 9, y + 10, 3, 13, gold);
    text(page, "التحقق من صحة الكشف", RIGHT - 18, y + 20, 9.5, fonts.bold, brandDark);
    text(
      page,
      "هذا الكشف محفوظ ببصمة رقمية على خادم مُثبَت، ويمكن التحقق من صحته برمز التحقق عبر مُثبَت.",
      RIGHT - 18,
      y + 34,
      7.5,
      fonts.regular,
      muted,
    );
    text(page, "رمز التحقق", LEFT + 14, y + 17, 7.5, fonts.regular, muted, "left");
    text(page, header.verification_code, LEFT + 14, y + 33, 12, fonts.bold, brand, "left");
    y += h;
  }

  // ---- Footer on every page -------------------------------------------------

  const pages = pdfDoc.getPages();
  pages.forEach((target, index) => {
    target.drawLine({
      start: { x: LEFT, y: FOOTER_RULE_Y },
      end: { x: RIGHT, y: FOOTER_RULE_Y },
      thickness: 0.8,
      color: line,
    });
    const baseline = PAGE_H - PAGE_LABEL_BASELINE;
    text(target, fit(notice, CONTENT_W * 0.42, 7, fonts.regular), RIGHT, baseline, 7, fonts.regular, muted);
    text(target, pageLabel(index + 1, pages.length), PAGE_W / 2, baseline, PAGE_LABEL_SIZE, fonts.medium, ink, "center");
    text(
      target,
      watermark === "free" ? "صدر بالخطة المجانية من تطبيق مُثبَت" : "صدر عبر تطبيق مُثبَت",
      LEFT, baseline, 7, fonts.medium, brand, "left",
    );
  });

  return await pdfDoc.save();
}
