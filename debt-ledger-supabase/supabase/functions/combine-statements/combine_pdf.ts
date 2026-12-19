// Binds several statement PDFs into one file and numbers its pages across
// the bundle, over each statement's own «صفحة x من y».

import { type PDFFont, PDFDocument, rgb, StandardFonts } from "npm:pdf-lib@1.17.1";
import fontkit from "npm:@pdf-lib/fontkit@1.1.1";
import { placeLine } from "../_shared/pdf_text.ts";
import {
  FOOTER_RULE_Y,
  INK_RGB,
  PAGE_LABEL_BASELINE,
  PAGE_LABEL_SIZE,
  pageLabel,
  STATEMENT_LAYOUT_KEYWORD,
} from "../_shared/statement_layout.ts";

// The page numbers are written in the statements' own Arabic font, which
// ships with the function (static_files in config.toml); the network copy
// is a fallback for a deployment made without it.
const pageFontUrl =
  "https://raw.githubusercontent.com/google/fonts/main/ofl/tajawal/Tajawal-Medium.ttf";
let pageFontBytes: Uint8Array | null = null;

async function loadPageFont(): Promise<Uint8Array | null> {
  if (pageFontBytes) return pageFontBytes;
  try {
    pageFontBytes = await Deno.readFile(new URL("./fonts/Tajawal-Medium.ttf", import.meta.url));
  } catch (bundledError) {
    console.warn("Bundled page-number font unavailable, using network copy", String(bundledError));
    try {
      const response = await fetch(pageFontUrl);
      if (response.ok) pageFontBytes = new Uint8Array(await response.arrayBuffer());
    } catch (networkError) {
      console.warn("Page-number font unavailable", String(networkError));
    }
  }
  return pageFontBytes;
}

export async function combineStatementPdfs(sources: ArrayBuffer[]): Promise<Uint8Array> {
  const combined = await PDFDocument.create();
  combined.registerFontkit(fontkit);
  // Whether each page carries the official-document footer, or the footer
  // of a statement generated before it (such PDFs stay in storage).
  const officialLayout: boolean[] = [];
  for (const bytes of sources) {
    const source = await PDFDocument.load(bytes);
    const official = (source.getKeywords() ?? "").includes(STATEMENT_LAYOUT_KEYWORD);
    const pages = await combined.copyPages(source, source.getPageIndices());
    pages.forEach((page) => {
      combined.addPage(page);
      officialLayout.push(official);
    });
  }

  // Without the Arabic font, fall back to plain digits.
  const arabicBytes = await loadPageFont();
  const pageFont: PDFFont = arabicBytes
    ? await combined.embedFont(arabicBytes, { subset: false })
    : await combined.embedFont(StandardFonts.Helvetica);
  const ink = rgb(...INK_RGB);
  const pages = combined.getPages();
  pages.forEach((page, index) => {
    const official = officialLayout[index];
    const centre = page.getWidth() / 2;
    if (official) {
      // Clear the label up to, not over, the footer rule above it.
      const bottom = PAGE_LABEL_BASELINE - 4.5;
      page.drawRectangle({ x: centre - 40, y: bottom, width: 80, height: FOOTER_RULE_Y - 1.5 - bottom, color: rgb(1, 1, 1) });
    } else {
      page.drawRectangle({ x: centre - 34, y: 8, width: 68, height: 13, color: rgb(1, 1, 1) });
    }
    const size = official ? PAGE_LABEL_SIZE : 7;
    const baseline = official ? PAGE_LABEL_BASELINE : 14;
    const label = arabicBytes ? pageLabel(index + 1, pages.length) : `${index + 1} / ${pages.length}`;
    const line = placeLine(label, size, pageFont);
    for (const piece of line.pieces) {
      page.drawText(piece.text, { x: centre - line.width / 2 + piece.x, y: baseline, size, font: pageFont, color: ink });
    }
  });

  return await combined.save();
}
