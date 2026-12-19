// Right-to-left text for pdf-lib, which draws one glyph run left to right.
//
// fontkit shapes an Arabic run (joining forms) and reverses it for display,
// but it reverses the whole string: digits and Latin inside Arabic come out
// backwards ("رقم 15" prints as "رقم 51") and brackets are not mirrored.
// This module splits a line into its directional runs (a reduced form of
// the Unicode bidi algorithm for a right-to-left paragraph with one level
// of embedded left-to-right text) and returns the pieces in visual order,
// left to right, so each can be drawn on its own.

type CharType = "R" | "L" | "EN" | "ES" | "CS" | "ET" | "N";

const rtlLetter = /[֐-ࣿיִ-﷿ﹰ-﻿]/;
const digit = /[0-9٠-٩۰-۹]/;
const letter = /\p{L}/u;

function charType(ch: string): CharType {
  if (rtlLetter.test(ch)) return digit.test(ch) ? "EN" : "R";
  if (digit.test(ch)) return "EN";
  if (letter.test(ch)) return "L";
  if (ch === "+" || ch === "-") return "ES";
  if (ch === "," || ch === "." || ch === "/" || ch === ":") return "CS";
  if ("%$€£¥#".includes(ch)) return "ET";
  return "N";
}

/** True when the text has a right-to-left letter (Arabic, Hebrew). */
export function hasRtl(text: string): boolean {
  for (const ch of text) {
    if (charType(ch) === "R") return true;
  }
  return false;
}

export type BidiRun = { text: string; rtl: boolean };

/**
 * The directional runs of a right-to-left line, in logical order. Numbers
 * keep their separators (1,250.00 • 2026/12/19), and Latin text keeps the
 * numbers that follow it, as the Unicode algorithm does.
 */
export function bidiRuns(text: string): BidiRun[] {
  const chars = Array.from(text);
  const types = chars.map(charType);
  const n = types.length;

  // W4: a single separator between two digits belongs to the number.
  for (let i = 1; i < n - 1; i++) {
    if ((types[i] === "CS" || types[i] === "ES") && types[i - 1] === "EN" && types[i + 1] === "EN") {
      types[i] = "EN";
    }
  }
  // W5: percent and currency signs next to a number belong to it.
  for (let i = 0; i < n; i++) {
    if (types[i] !== "ET") continue;
    let j = i;
    while (j < n && types[j] === "ET") j++;
    if ((i > 0 && types[i - 1] === "EN") || (j < n && types[j] === "EN")) {
      for (let k = i; k < j; k++) types[k] = "EN";
    }
    i = j - 1;
  }
  // W6: any separator left over is neutral.
  for (let i = 0; i < n; i++) {
    if (types[i] === "CS" || types[i] === "ES" || types[i] === "ET") types[i] = "N";
  }
  // W7: a number after Latin text reads with it, left to right.
  let lastStrong: CharType = "R";
  for (let i = 0; i < n; i++) {
    if (types[i] === "L" || types[i] === "R") lastStrong = types[i];
    else if (types[i] === "EN" && lastStrong === "L") types[i] = "L";
  }
  // N1/N2: neutrals take the direction of their neighbours when both
  // agree (numbers count as right-to-left), else the paragraph's.
  const side = (t: CharType | undefined): "L" | "R" => (t === "L" ? "L" : "R");
  for (let i = 0; i < n; i++) {
    if (types[i] !== "N") continue;
    let j = i;
    while (j < n && types[j] === "N") j++;
    const before = side(i > 0 ? types[i - 1] : undefined);
    const after = side(j < n ? types[j] : undefined);
    const resolved: CharType = before === "L" && after === "L" ? "L" : "R";
    for (let k = i; k < j; k++) types[k] = resolved;
    i = j - 1;
  }

  const runs: BidiRun[] = [];
  for (let i = 0; i < n; i++) {
    const rtl = types[i] === "R";
    const last = runs[runs.length - 1];
    if (last && last.rtl === rtl) last.text += chars[i];
    else runs.push({ text: chars[i], rtl });
  }
  return runs;
}

const mirrored: Record<string, string> = {
  "(": ")",
  ")": "(",
  "[": "]",
  "]": "[",
  "{": "}",
  "}": "{",
  "<": ">",
  ">": "<",
  "«": "»",
  "»": "«",
};

function mirror(text: string): string {
  return Array.from(text, (ch) => mirrored[ch] ?? ch).join("");
}

/**
 * One piece of a line in visual order: text to draw as is (fontkit still
 * shapes and reverses an Arabic word), or a word gap.
 */
export type VisualPiece = { text: string; gap: false } | { text: " "; gap: true };

/**
 * The pieces of [text] in visual order, left to right. Text with no
 * right-to-left letter is one left-to-right piece. Gaps between Arabic
 * words are separate pieces so the caller can widen them: the engine has
 * no kerning, and the tails of ر ز و otherwise run into the next word.
 */
export function visualPieces(text: string): VisualPiece[] {
  if (!hasRtl(text)) return text ? [{ text, gap: false }] : [];
  const pieces: VisualPiece[] = [];
  for (const run of bidiRuns(text).reverse()) {
    if (!run.rtl) {
      pieces.push({ text: run.text, gap: false });
      continue;
    }
    const tokens = mirror(run.text).split(/( )/).filter((t) => t.length > 0);
    for (const token of tokens.reverse()) {
      if (token === " ") pieces.push({ text: " ", gap: true });
      else if (hasRtl(token)) pieces.push({ text: token, gap: false });
      // Brackets and dashes alone have no script for fontkit to reverse.
      else pieces.push({ text: Array.from(token).reverse().join(""), gap: false });
    }
  }
  return pieces;
}

/** What placeLine needs of a font: pdf-lib's PDFFont satisfies it. */
export type MeasuringFont = { widthOfTextAtSize(text: string, size: number): number };

/** Extra space between Arabic words, as a share of the font size. */
const WORD_SPACING = 0.2;

/**
 * A line laid out for drawing: its width and each piece with its offset
 * from the line's left edge. Draw every piece with the same font and size.
 */
export function placeLine(
  text: string,
  size: number,
  font: MeasuringFont,
): { width: number; pieces: Array<{ text: string; x: number }> } {
  const gap = font.widthOfTextAtSize(" ", size) + size * WORD_SPACING;
  const pieces: Array<{ text: string; x: number }> = [];
  let x = 0;
  for (const piece of visualPieces(text)) {
    if (piece.gap) {
      x += gap;
      continue;
    }
    pieces.push({ text: piece.text, x });
    x += font.widthOfTextAtSize(piece.text, size);
  }
  return { width: x, pieces };
}
