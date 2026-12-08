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
