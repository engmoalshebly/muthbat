// What the home page's numbers say. No page and no network, so it can be tested alone.
import { countText } from './logic';

export type Kind = 'users' | 'stores' | 'customers' | 'disputes' | 'debt' | 'payment';
export type Compared = { now: number; before: number };
export type Analytics = {
  days: number;
  first_day: string;
  read_at: string;
  series: Record<Kind, Compared & { daily: number[] }>;
  working_stores: Compared;
  /** Weekday (0 is Sunday), three-hour part of the day, how many. */
  hours: [number, number, number][];
  journey: { opened: number; customer: number; entry: number; working: number };
  cities: { city: string | null; n: number }[];
  plans: Record<string, number>;
  ending_soon: number;
  dispute_reasons: Record<string, number>;
  disputes_open: number;
  dispute_hours: number | null;
  support_hours: number | null;
  /** The owner only. */
  ledger_money: { currency: string; debts: number; payments: number }[] | null;
  /** The owner and finance. */
  income: { currency: string; amount: number; n: number }[] | null;
  codes_redeemed: number | null;
};

export const periods = [7, 30, 90] as const;
export type Period = (typeof periods)[number];

export const full = (n: number) => n.toLocaleString('en-US');
/** For an axis: 0, 500, 1,500, then 10K. Narrow cells shorten from a thousand. */
export const short = (n: number, from = 10_000) => (n >= from ? `${+(n / 1000).toFixed(1)}K` : full(n));

const dayFormat = new Intl.DateTimeFormat('ar-u-nu-latn', { day: 'numeric', month: 'long', timeZone: 'UTC' });
const weekdayFormat = new Intl.DateTimeFormat('ar', { weekday: 'long', timeZone: 'UTC' });
const dayAt = (first: string, index: number) => new Date(Date.parse(`${first}T00:00:00Z`) + index * 86_400_000);
export const dayName = (first: string, index: number) => dayFormat.format(dayAt(first, index));
export const longDayName = (first: string, index: number) =>
  `${weekdayFormat.format(dayAt(first, index))} ${dayName(first, index)}`;

export type Bucket = { from: number; to: number; n: number };
/** Days as they are, or weeks counted back from today when there are too many to draw. */
export function buckets(daily: number[], size: number): Bucket[] {
  const result: Bucket[] = [];
  for (let end = daily.length; end > 0; end -= size) {
    const from = Math.max(0, end - size);
    result.unshift({ from, to: end - 1, n: daily.slice(from, end).reduce((a, b) => a + b, 0) });
  }
  return result;
}

/** Whole, round steps from zero up to at least the largest value. */
export function ticks(max: number): number[] {
  const rough = Math.max(max, 1) / 4;
  const power = 10 ** Math.floor(Math.log10(rough));
  const step = Math.max(1, [1, 2, 2.5, 5, 10].map((m) => m * power).find((s) => s >= rough && Number.isInteger(Math.max(1, s)))!);
  const count = Math.max(1, Math.ceil(max / step));
  return Array.from({ length: count + 1 }, (_, i) => i * step);
}

/**
 * The change from the period before. A percentage of a handful says nothing,
 * so small numbers show the difference itself.
 */
export function change({ now, before }: Compared): { way: 'up' | 'down' | 'same'; text: string } {
  const way = now > before ? 'up' : now < before ? 'down' : 'same';
  if (way === 'same') return { way, text: 'دون تغيير' };
  if (before < 20) return { way, text: full(Math.abs(now - before)) };
  const percent = (Math.abs(now - before) / before) * 100;
  return { way, text: percent < 1 ? 'أقل من 1%' : `${full(Math.round(percent))}%` };
}

/** A share in whole percent that never rounds up to all or down to nothing. */
export function share(part: number, whole: number): number {
  if (!whole || !part) return 0;
  if (part >= whole) return 100;
  return Math.min(99, Math.max(1, Math.round((part / whole) * 100)));
}

export const weekdays = ['الأحد', 'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت'];
/** The week as it runs in Yemen, from Saturday. */
export const week = [6, 0, 1, 2, 3, 4, 5];
export const dayParts = ['12–3 ص', '3–6 ص', '6–9 ص', '9–12 ص', '12–3 م', '3–6 م', '6–9 م', '9–12 م'];

/** A line through a few scattered days draws a story that is not there. */
export const drawable = (daily: number[]) => daily.filter(Boolean).length >= 4;

/** Entries needed before the hours say anything about habits. */
export const HABIT = 50;
export const inHours = (hours: Analytics['hours']) => hours.reduce((n, h) => n + h[2], 0);

/** Stores that recorded and were closed since are counted, but are not among the active ones. */
export function workingNote(working: number, { working: active, opened }: Analytics['journey']): string {
  const gone = working - active;
  return `من المتاجر النشطة: ${full(active)} من ${full(opened)} (${share(active, opened)}%)${gone > 0 ? `. لم تعد نشطة: ${full(gone)}` : ''}`;
}

/** The busiest time, once there is enough to call it a habit. */
export function busiest(hours: Analytics['hours']): string {
  if (inHours(hours) < HABIT) return '';
  const [day, part] = hours.reduce((best, h) => (h[2] > best[2] ? h : best));
  return `الذروة: ${weekdays[day]} ${dayParts[part]}`;
}

/** Where most stores stop, in words. */
export function journeyNote(j: Analytics['journey']): string {
  if (!j.opened) return 'لا توجد متاجر نشطة بعد.';
  const lost: [number, string][] = [
    [j.opened - j.customer, 'دون أي عميل'],
    [j.customer - j.entry, 'بعملاء دون أي قيد'],
    [j.entry - j.working, 'دون قيود في هذه الفترة'],
  ];
  const [n, text] = lost.reduce((most, l) => (l[0] > most[0] ? l : most));
  return n ? `أكبر توقف: ${countText(n, 'متجر', 'متجران', 'متاجر')} ${text}.` : 'كل المتاجر النشطة تعمل في هذه الفترة.';
}

/** Hours as people say them. */
export function hoursText(hours: number | null): string {
  if (hours === null) return '—';
  if (hours < 1) return 'أقل من ساعة';
  if (hours < 48) return countText(Math.round(hours), 'ساعة', 'ساعتان', 'ساعات');
  return countText(Math.round(hours / 24), 'يوم', 'يومان', 'أيام');
}
