// Pure presentation helpers for the statement PDF, kept apart from the
// handler so they can be unit-tested without network or database.

export const DEFAULT_TIMEZONE = "Asia/Aden";

function validZone(timeZone: string | null | undefined): string {
  if (!timeZone) return DEFAULT_TIMEZONE;
  try {
    new Intl.DateTimeFormat("en-CA", { timeZone });
    return timeZone;
  } catch {
    return DEFAULT_TIMEZONE;
  }
}

/** Calendar date (YYYY-MM-DD) of an instant in the business's time zone. */
export function formatDateInZone(
  isoString: string,
  timeZone?: string | null,
): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: validZone(timeZone),
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(new Date(isoString));
  const part = (type: string) => parts.find((p) => p.type === type)?.value;
  return `${part("year")}-${part("month")}-${part("day")}`;
}

/** Date and time (YYYY-MM-DD HH:mm) of an instant in the business's zone. */
export function formatDateTimeInZone(
  isoString: string,
  timeZone?: string | null,
): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: validZone(timeZone),
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(new Date(isoString));
  const part = (type: string) => parts.find((p) => p.type === type)?.value;
  return `${part("year")}-${part("month")}-${part("day")} ${part("hour")}:${part("minute")}`;
}

/**
 * A statement period is [from, to): `to` is the first instant NOT included.
 * The last day the reader should see is therefore the day of `to - 1ms`.
 */
export function formatPeriodEnd(
  periodToIso: string,
  timeZone?: string | null,
): string {
  const lastIncluded = new Date(new Date(periodToIso).getTime() - 1);
  return formatDateInZone(lastIncluded.toISOString(), timeZone);
}

/** A YYYY-MM-DD date as every Muthbat document prints it: 2026/12/19. */
export function slashDate(isoDate: string): string {
  return isoDate.replaceAll("-", "/");
}

/**
 * The one way amounts are written in documents, as in the app's
 * documentAmount: grouped digits, at least two decimals, and a stored
 * third or fourth decimal digit never dropped. The sign is not printed.
 */
export function documentAmount(amount: number): string {
  return Math.abs(Number(amount) || 0).toLocaleString("en-US", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 4,
  });
}

/**
 * A balance that may be in the customer's favour: a negative balance is
 * printed as the amount followed by «له», as the app's statements do.
 */
export function signedDocumentAmount(amount: number): string {
  const value = Number(amount) || 0;
  return value < 0 ? `${documentAmount(value)} له` : documentAmount(value);
}

const serverCorrection =
  /^قيمة مصححة للعملية [0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

/**
 * An entry's description as people read it. resolve_dispute describes a
 * corrected amount by the id of the disputed entry; statements call it what
 * the app calls it. Anything a person wrote is returned as it is.
 */
export function readableEntryDescription(
  description: string | null | undefined,
): string {
  const text = (description ?? "").trim();
  return serverCorrection.test(text) ? "قيمة مصححة بعد اعتراض" : text;
}

export type CurrencyLabel = { name: string; symbol: string };

const currencyLabels: Record<string, CurrencyLabel> = {
  YER: { name: "ريال يمني", symbol: "ر.ي" },
  SAR: { name: "ريال سعودي", symbol: "ر.س" },
  USD: { name: "دولار أمريكي", symbol: "$" },
  EUR: { name: "يورو", symbol: "€" },
  AED: { name: "درهم إماراتي", symbol: "د.إ" },
  KWD: { name: "دينار كويتي", symbol: "د.ك" },
  QAR: { name: "ريال قطري", symbol: "ر.ق" },
  BHD: { name: "دينار بحريني", symbol: "د.ب" },
  OMR: { name: "ريال عماني", symbol: "ر.ع" },
  GBP: { name: "جنيه إسترليني", symbol: "£" },
  JPY: { name: "ين ياباني", symbol: "¥" },
};

/** Arabic name and symbol of a currency, matching the app's catalog. */
export function currencyLabel(code: string): CurrencyLabel {
  const upper = (code || "").toUpperCase();
  return currencyLabels[upper] ?? { name: upper, symbol: upper };
}

export type ClosingSummary = {
  label: string;
  value: number;
  owedByCustomer: boolean;
};

/**
 * Debit-positive balance: positive means the customer owes the business,
 * negative means the business holds a credit for the customer. The sign must
 * never be dropped, or a credit would be printed as an amount due.
 */
export function closingSummary(closingBalance: number): ClosingSummary {
  const balance = Number(closingBalance) || 0;
  if (balance < 0) {
    return { label: "رصيد دائن للعميل", value: -balance, owedByCustomer: false };
  }
  return { label: "الرصيد المستحق", value: balance, owedByCustomer: true };
}
