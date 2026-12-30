import { afterEach, expect, test, vi } from 'vitest';
import { newPasswordProblem, passwordOf, recoveryErrorText } from './logic';

vi.mock('./config', () => ({ targetName: 'production', target: { publishableKey: 'public-key' } }));
const { checkRecoveryCode, RecoveryError, sendRecoveryCode, setNewPassword } = await import('./recovery');

const answer = (status: number, body: unknown) => {
  const fetch = vi.fn(async () => new Response(JSON.stringify(body), { status }));
  vi.stubGlobal('fetch', fetch);
  return fetch as unknown as ReturnType<typeof vi.fn>;
};
const sentBody = (fetch: ReturnType<typeof vi.fn>) => JSON.parse(fetch.mock.calls[0][1].body);
afterEach(() => vi.unstubAllGlobals());

test('the recovery calls go to the project the panel was built for', async () => {
  const fetch = answer(201, { success: true, challengeId: 'c1' });
  expect(await sendRecoveryCode('+967771234567')).toBe('c1');
  expect(fetch.mock.calls[0][0]).toBe('/fn/production/send-whatsapp-otp');
});

test('checking the code sends no password, saving does', async () => {
  const proof = { phone: '+967771234567', challengeId: 'c1', code: '123456' };
  let fetch = answer(200, { success: true });
  await checkRecoveryCode(proof);
  expect(sentBody(fetch)).toEqual({ ...proof, action: 'check_recovery' });
  fetch = answer(200, { success: true });
  await setNewPassword({ ...proof, password: 'new-pass-1' });
  expect(sentBody(fetch)).toEqual({ ...proof, password: 'new-pass-1', action: 'recovery' });
});

test('a refusal keeps its code and explains itself', async () => {
  answer(400, { error: { code: 'invalid_otp', message: 'x' } });
  const refusal = await sendRecoveryCode('+967771234567').catch((e) => e);
  expect(refusal).toBeInstanceOf(RecoveryError);
  expect(refusal.code).toBe('invalid_otp');
  expect(refusal.message).toMatch('انتهت صلاحيته');
});

test('a page in place of an answer is a failure, not a success', async () => {
  vi.stubGlobal('fetch', async () => new Response('<!doctype html>', { status: 200 }));
  await expect(sendRecoveryCode('+967771234567')).rejects.toBeInstanceOf(RecoveryError);
});

test('a block says how long it lasts', () => {
  const blocked = (retryAfterSeconds?: number) => recoveryErrorText({ code: 'rate_limited', status: 429, retryAfterSeconds });
  expect(blocked(60)).toMatch('60 ثانية');
  expect(blocked(600)).toMatch('10 دقائق');
  expect(blocked(7200)).toMatch('ساعتين');
  expect(blocked()).toMatch('انتظر قليلًا');
});

test('a new password follows the rules of the app', () => {
  expect(newPasswordProblem('1234567', '1234567')).toMatch('8');
  expect(newPasswordProblem('12345678', '12345679')).toMatch('متطابقتين');
  expect(newPasswordProblem('١٢٣٤٥٦٧٨', '12345678')).toBeNull();
  expect(passwordOf('سر١٢۳x')).toBe('سر123x');
});
