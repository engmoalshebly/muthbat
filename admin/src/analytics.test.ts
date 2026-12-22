import { expect, test } from 'vitest';
import { buckets, busiest, change, dayName, hoursText, journeyNote, share, short, ticks, drawable, inHours, workingNote } from './analytics';

test('ninety days become weeks that end today and lose nothing', () => {
  const daily = Array.from({ length: 90 }, (_, i) => i);
  const weeks = buckets(daily, 7);
  expect(weeks).toHaveLength(13);
  expect(weeks[0]).toMatchObject({ from: 0, to: 5 });
  expect(weeks[12]).toMatchObject({ from: 83, to: 89 });
  expect(weeks.reduce((n, w) => n + w.n, 0)).toBe(daily.reduce((a, b) => a + b, 0));
  expect(buckets([4, 5], 1).map((b) => b.n)).toEqual([4, 5]);
});

test('the axis has whole round steps and room for the largest value', () => {
  for (const max of [0, 1, 2, 3, 7, 9, 10, 18, 37, 99, 240, 1875, 12_400]) {
    const steps = ticks(max);
    expect(steps.every(Number.isInteger)).toBe(true);
    expect(steps[steps.length - 1]).toBeGreaterThanOrEqual(max);
    expect(steps.length).toBeGreaterThan(1);
    expect(steps.length).toBeLessThan(7);
  }
  expect(ticks(37)).toEqual([0, 10, 20, 30, 40]);
  expect(short(9_500)).toBe('9,500');
  expect(short(12_500)).toBe('12.5K');
});

test('a change is a percentage only when there is enough to compare', () => {
  expect(change({ now: 150, before: 100 })).toEqual({ way: 'up', text: '50%' });
  expect(change({ now: 50, before: 100 })).toEqual({ way: 'down', text: '50%' });
  expect(change({ now: 3, before: 0 })).toEqual({ way: 'up', text: '3' });
  expect(change({ now: 1, before: 4 })).toEqual({ way: 'down', text: '3' });
  expect(change({ now: 0, before: 0 })).toEqual({ way: 'same', text: 'دون تغيير' });
  expect(change({ now: 1001, before: 1000 }).text).toBe('أقل من 1%');
});

test('a share is never rounded to all or to nothing', () => {
  expect(share(999, 1000)).toBe(99);
  expect(share(1, 1000)).toBe(1);
  expect(share(5, 5)).toBe(100);
  expect(share(0, 0)).toBe(0);
});

test('findings are written only when the numbers support them', () => {
  expect(busiest([[4, 6, 3]])).toBe('');
  expect(busiest([[4, 6, 40], [5, 1, 20]])).toBe('الذروة: الخميس 6–9 م');
  expect(journeyNote({ opened: 10, customer: 4, entry: 3, working: 3 })).toBe('أكبر توقف: 6 متاجر دون أي عميل.');
  expect(journeyNote({ opened: 2, customer: 2, entry: 2, working: 2 })).toContain('كل المتاجر');
  expect(journeyNote({ opened: 0, customer: 0, entry: 0, working: 0 })).toContain('لا توجد');
  expect(hoursText(null)).toBe('—');
  expect(hoursText(5)).toBe('5 ساعات');
  expect(hoursText(72)).toBe('3 أيام');
});

test('days follow the first one across a month', () => {
  expect(dayName('2026-11-29', 2)).toBe('1 ديسمبر');
});

test('few numbers are not drawn as a trend or a habit', () => {
  expect(drawable([0, 0, 1, 1, 1])).toBe(false);
  expect(drawable([0, 2, 1, 1, 1])).toBe(true);
  expect(inHours([[0, 1, 3], [6, 7, 4]])).toBe(7);
  const journey = { opened: 2, customer: 1, entry: 1, working: 0 };
  expect(workingNote(1, journey)).toBe('من المتاجر النشطة: 0 من 2 (0%). لم تعد نشطة: 1');
  expect(workingNote(1, { ...journey, working: 1 })).toBe('من المتاجر النشطة: 1 من 2 (50%)');
});
