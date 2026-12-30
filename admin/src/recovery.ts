import { target, targetName } from './config';
import { recoveryErrorText } from './logic';

/** A refusal, with the text to show as its message. */
export class RecoveryError extends Error {
  code?: string;
  constructor(refusal: { code?: string; status?: number; retryAfterSeconds?: number }) {
    super(recoveryErrorText(refusal));
    this.code = refusal.code;
  }
}

/** Through the local server: see the proxy in vite.config.ts. */
async function call(name: 'send-whatsapp-otp' | 'verify-whatsapp-otp', body: object) {
  const response = await fetch(`/fn/${targetName}/${name}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', apikey: target.publishableKey },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(30_000),
  }).catch(() => {
    throw new TypeError('Failed to fetch');
  });
  const answer = await response.json().catch(() => null);
  if (!response.ok || answer?.success !== true) {
    throw new RecoveryError({ status: response.status, ...answer?.error });
  }
  return answer as { challengeId?: string };
}

type Proof = { phone: string; challengeId: string; code: string };

export async function sendRecoveryCode(phone: string): Promise<string> {
  const { challengeId } = await call('send-whatsapp-otp', { phone });
  if (!challengeId) throw new RecoveryError({});
  return challengeId;
}

/** Proves the code before a new password is asked for. It does not use the code up. */
export const checkRecoveryCode = (proof: Proof) => call('verify-whatsapp-otp', { ...proof, action: 'check_recovery' });

export const setNewPassword = (proof: Proof & { password: string }) =>
  call('verify-whatsapp-otp', { ...proof, action: 'recovery' });
