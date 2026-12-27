import { expect, test } from 'vitest';
import {
  actionText, amountCheck, byDay, changesOf, countText, entryText, inputDay, numberOf, waitText, endsSession, errorText, fullPhone, matchStaff, screensFor, type LogEntry, sizeText, minutesLeft,
} from './logic';
import { groups } from './sections';
import { tasksOf } from './tasks';

test('the same number signs in however it is typed', () => {
  for (const typed of ['771234567', '0771234567', '٠٧٧١ ٢٣٤ ٥٦٧', '+967 771-234-567', '00967771234567']) {
    expect(fullPhone(typed, '967')).toBe('+967771234567');
  }
  expect(fullPhone('0501234567', '966')).toBe('+966501234567');
  expect(fullPhone('12', '967')).toBeNull();
  expect(fullPhone('', '967')).toBeNull();
});

test('a corrected entry is described without the disputed entry id', () => {
  const written = 'قيمة مصححة للعملية c7afb9d8-2624-413f-87e1-4b781d406785';
  expect(entryText(written)).toBe('قيمة مصححة بعد اعتراض');
  for (const own of ['بضاعة', '', 'قيمة مصححة للعملية رقم 12', `${written} حسب الاتفاق`]) expect(entryText(own)).toBe(own);
  expect(entryText(null)).toBe('');
});

test('each role sees only its own screens', () => {
  expect(screensFor('owner')).toHaveLength(10);
  expect(screensFor('auditor')).toEqual(['home', 'health', 'log']);
  expect(screensFor('support')).not.toContain('settings');
  expect(screensFor('finance')).not.toContain('support');
  expect(screensFor('support')).not.toContain('payments');
  for (const role of ['finance', 'support', 'auditor'] as const) expect(screensFor(role)).not.toContain('staff');
});

test('a refused role is not a finished session', () => {
  expect(endsSession('session_expired')).toBe(true);
  expect(endsSession('Not authorized')).toBe(true);
  expect(endsSession('role_denied')).toBe(false);
});

test('errors are explained in Arabic and never leak server text', () => {
  expect(errorText({ message: 'own_role' })).toMatch(/بنفسك/);
  expect(errorText({ code: 'invalid_credentials', message: 'Invalid login credentials' })).toMatch(/غير صحيحة/);
  expect(errorText(new TypeError('Failed to fetch'))).toMatch(/الاتصال/);
  expect(errorText({ message: 'relation "x" does not exist' })).toBe('تعذر إكمال الطلب. حاول مجددًا.');
});

test('the record names the person, and groups by day', () => {
  const old_data = { name: 'سالم' };
  expect(actionText({ action: 'staff.update', old_data, new_data: { name: 'سالم أحمد' } })).toBe('عدّل بيانات سالم');
  expect(actionText({ action: 'session.start', old_data: null, new_data: null })).toBe('دخل إلى المنصة');
  const at = (id: number, created_at: string) => ({ id, created_at }) as LogEntry;
  const days = byDay([at(3, '2026-12-22T12:00:00'), at(2, '2026-12-22T09:00:00'), at(1, '2026-12-21T09:00:00')]);
  expect(days.map((d) => d.entries.map((e) => e.id))).toEqual([[3, 2], [1]]);
});

test('the record shows only what changed', () => {
  const before = { name: 'سالم', role: 'support', active: true };
  expect(changesOf({ old_data: before, new_data: { ...before, active: false } })).toEqual([
    'الحالة: من «فعّال» إلى «موقوف»',
  ]);
  expect(changesOf({ old_data: null, new_data: before })).toHaveLength(3);
  expect(changesOf({ old_data: null, new_data: null })).toEqual([]);
});

test('staff are found by name or by any way of typing the number', () => {
  const staff = [
    { name: 'سالم', phone: '967771234567', active: true, mfa: true },
    { name: 'هدى', phone: '967700000001', active: true, mfa: false },
    { name: 'ماجد', phone: '967700000002', active: false, mfa: false },
  ];
  const names = (...args: [Parameters<typeof matchStaff>[1], string]) => matchStaff(staff, ...args).map((m) => m.name);
  expect(names('all', '')).toHaveLength(3);
  expect(names('all', 'هد')).toEqual(['هدى']);
  expect(names('all', '٠٧٧١')).toEqual(['سالم']);
  expect(names('all', 'لا أحد')).toEqual([]);
  expect(names('unprotected', '')).toEqual(['هدى']);
  expect(names('stopped', '')).toEqual(['ماجد']);
});

test('a transfer is compared with the price in dollars', () => {
  expect(amountCheck(530, 'YER', 530, 1)).toEqual({ usd: 1, short: false });
  expect(amountCheck(400, 'YER', 530, 1)).toEqual({ usd: 0.75, short: true });
  expect(amountCheck(3, 'USD', null, 3)).toEqual({ usd: 3, short: false });
  expect(amountCheck(400, 'YER', null, 1)).toBeNull();
  expect(amountCheck(400, 'YER', 530, null)?.short).toBe(false);
});

test('numbers are read as people type them', () => {
  expect(numberOf('١٬٥٣٠٫٥')).toBe(1530.5);
  expect(numberOf(' 1,530 ')).toBe(1530);
  for (const bad of ['', '-5', '1.2.3', 'abc']) expect(numberOf(bad)).toBeNull();
});

test('counts and waiting times read as Arabic', () => {
  const count = (n: number) => countText(n, 'طلب', 'طلبان', 'طلبات');
  expect([1, 2, 3, 10, 11, 100, 103].map(count)).toEqual(['طلب', 'طلبان', '3 طلبات', '10 طلبات', '11 طلبًا', '100 طلب', '103 طلبات']);
  const people = (n: number) => countText(n, 'مشترك واحد', 'مشتركان', 'مشتركين');
  expect([0, 1, 2, 3, 11].map(people)).toEqual(['0 مشترك', 'مشترك واحد', 'مشتركان', '3 مشتركين', '11 مشتركًا']);
  const now = Date.parse('2026-12-22T12:00:00Z');
  expect(waitText('2026-12-22T11:59:40Z', now)).toBe('وصل الآن');
  expect(waitText('2026-12-22T09:00:00Z', now)).toBe('منذ 3 ساعات');
  expect(waitText('2026-12-20T11:00:00Z', now)).toBe('منذ يومين');
  expect(inputDay(10, new Date(2026, 11, 25))).toBe('2027-01-04');
});

test('the record says who an action was about', () => {
  expect(actionText({ action: 'payment.approve', old_data: null, new_data: {}, target_name: 'سالم' })).toBe('وافق على تحويل: سالم');
  expect(actionText({ action: 'wallet.update', old_data: {}, new_data: { wallet: 'جيب' } })).toBe('عدّل محفظة: جيب');
  expect(changesOf({ old_data: { wallet: 'جيب', account_number: '1' }, new_data: { wallet: 'جيب', account_number: '2' } })).toEqual([
    'الرقم: من «1» إلى «2»',
  ]);
});

test('a failure on the server is not blamed on the internet', () => {
  expect(errorText({ name: 'AuthRetryableFetchError', status: 500, message: 'AccountName must be set' })).toMatch('الخادم');
  expect(errorText({ name: 'AuthRetryableFetchError', status: 500 })).not.toMatch('الإنترنت');
  expect(errorText({ name: 'AuthRetryableFetchError', status: 0 })).toMatch('الإنترنت');
});

test('settings and readings are explained in the log', () => {
  const plan = { old_data: { limits: { customers: 300, automation: true }, prices: { USD: { month: 1 } } }, new_data: { limits: { customers: null, automation: true }, prices: { USD: { month: 1 } } } };
  expect(changesOf(plan)).toEqual(['الحدود: من «العملاء 300، التذكيرات التلقائية نعم» إلى «العملاء بلا حد، التذكيرات التلقائية نعم»']);
  expect(changesOf({ action: 'access.read', old_data: null, new_data: { view: 'entries', customer: 'some-id' } })).toEqual(['ما قُرئ: قيود عميل']);
  expect(actionText({ action: 'settings.plan', target_id: 'pro', old_data: null, new_data: null })).toBe('عدّل خطة: محترف');
});

test('a closed objection to an average is not called an escalation', () => {
  expect(changesOf({ old_data: null, new_data: { kind: 'rating' } })).toEqual(['النوع: اعتراض على متوسط']);
  expect(changesOf({ action: 'rating.exclude', old_data: null, new_data: { rating: 'some-id' } })).toEqual([]);
});

test('sizes and the time left', () => {
  expect(sizeText(81_942_195)).toBe('78 م.ب');
  expect(sizeText(2 * 1024 ** 3)).toBe('2.0 غ.ب');
  expect(minutesLeft('2026-01-01T10:30:00Z', Date.parse('2026-01-01T10:00:30Z'))).toBe(30);
  expect(minutesLeft('2026-01-01T10:00:00Z', Date.parse('2026-01-01T11:00:00Z'))).toBe(0);
});

test('every section has one place in the side list, and each role gets only its own tasks', () => {
  expect(groups.flatMap((g) => g.screens).sort()).toEqual(screensFor('owner').sort());
  const none = {
    pending_payments: 0, open_support: 0, failed_notifications: 0, integrity_issues: 0, active_wallets: 1, users: 0, new_users: 0, stores: 0,
    customers: 0, entries_today: 0, paid_subscriptions: 0, open_cases: 0, oldest_payment_at: null, oldest_support_at: null, oldest_case_at: null, alerts: [],
  };
  expect(tasksOf(none, 'owner')).toEqual([]);
  const at = new Date(Date.now() - 2 * 3_600_000).toISOString();
  const some = { ...none, pending_payments: 1, oldest_payment_at: at, open_support: 3, oldest_support_at: at };
  expect(tasksOf(some, 'owner').map((t) => [t.to, t.note])).toEqual([['payments', 'منذ ساعتين'], ['support', 'أقدمها منذ ساعتين']]);
  expect(tasksOf(some, 'support').map((t) => t.to)).toEqual(['support']);
  expect(tasksOf(some, 'auditor')).toEqual([]);
});

test('the counted noun from 11 to 99, and at 100', () => {
  const entries = (n: number) => countText(n, 'قيد', 'قيدان', 'قيود');
  expect([10, 11, 58, 99, 100, 101, 111].map(entries)).toEqual(['10 قيود', '11 قيدًا', '58 قيدًا', '99 قيدًا', '100 قيد', '101 قيد', '111 قيدًا']);
  expect(countText(30, 'يومًا', 'يومان', 'أيام')).toBe('30 يومًا');
  expect(countText(31, 'ساعة', 'ساعتان', 'ساعات')).toBe('31 ساعة');
  expect(countText(12, 'طلب دعم', 'طلبا دعم', 'طلبات دعم')).toBe('12 طلب دعم');
  expect(countText(12, 'إشعار قديم', 'إشعاران قديمان', 'إشعارات قديمة', 'إشعارًا قديمًا')).toBe('12 إشعارًا قديمًا');
});
