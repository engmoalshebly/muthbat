import { createClient } from '@supabase/supabase-js';
import { target } from './config';
import type { Analytics, Period } from './analytics';
import type { LogEntry, Role } from './logic';

// While developing, the panel can be pointed at a stand-in server on this
// computer. Builds ignore it.
const url = (import.meta.env.DEV && import.meta.env.VITE_LOCAL_API) || target.supabaseUrl;

export const supabase = createClient(url, target.publishableKey, {
  auth: {
    // The sign-in ends with the browser tab.
    storage: window.sessionStorage,
    storageKey: 'muthbat-admin',
    detectSessionInUrl: false,
  },
});

export type Me = { staff: boolean; name?: string; role?: Role; mfa?: boolean };
export type StaffMember = {
  user_id: string;
  name: string;
  role: Role;
  active: boolean;
  phone: string;
  created_at: string;
  last_sign_in_at: string | null;
  mfa: boolean;
  is_me: boolean;
};

export type Summary = Record<
  | 'pending_payments' | 'open_support' | 'failed_notifications' | 'integrity_issues' | 'active_wallets' | 'users'
  | 'new_users' | 'stores' | 'customers' | 'entries_today' | 'paid_subscriptions' | 'open_cases',
  number
> & { oldest_payment_at: string | null; oldest_support_at: string | null; oldest_case_at: string | null; alerts: string[] };
export type SupportRequest = {
  id: string; user_id: string; kind: string; status: string; message: string; response: string | null;
  created_at: string; handled_at: string | null; name: string | null; phone: string | null;
};
export type Payment = {
  id: string; user_id: string; name: string | null; phone: string | null; plan: string; period: string; method: string;
  amount: number; currency: string; expected_usd: number | null; reference: string; payer_note: string | null;
  status: string; review_note: string | null; created_at: string; reviewed_at: string | null; reviewer: string | null;
  current_plan: string | null; approved_before: number; rejected_before: number;
};
export type Wallet = {
  code: string; name: string; account_name: string | null; account_number: string | null;
  instructions: string | null; active: boolean;
};
export type Batch = {
  id: string; plan: string; days: number; count: number; agent: string | null; note: string | null;
  redeem_before: string | null; created_at: string; available: number; redeemed: number; revoked: number;
};
export type BatchCode = {
  id: string; last4: string; status: 'available' | 'redeemed' | 'revoked'; redeemed_at: string | null; redeemed_by: string | null;
};
export type Found = {
  id: string; name: string | null; phone: string | null; plan: string; last_sign_in_at: string | null; stores: string[];
};
export type PeopleSort = 'newest' | 'oldest' | 'name' | 'seen';
export type Listed = Found & { created_at: string; suspended: boolean; kind: 'merchant' | 'worker' | 'customer' };
export type PeoplePage = { total: number; size: number; rows: Listed[] };
export type Person = {
  id: string; name: string | null; phone: string; created_at: string; last_sign_in_at: string | null; sessions: number;
  plan: string; subscribed_plan: string | null; until: string | null; works_in: string[];
  suspension: { reason: string | null; since: string | null } | null;
  stores: {
    id: string; name: string; city: string | null; status: string; created_at: string; customers: number; entries: number;
    suspension: { reason: string; message: string; since: string } | null;
  }[];
  devices: { name: string | null; platform: string; last_seen_at: string | null }[];
  history: { event: string; plan: string | null; until: string | null; created_at: string }[];
};

export type Suspended = { person_id: string; store: string | null; name: string | null; reason: string | null; since: string | null };
export type Case = {
  id: string; kind: 'escalation' | 'report' | 'rating'; reason: string | null; message: string; opener_id: string; opener_name: string | null;
  opener_workspace: 'customer' | 'merchant'; store_id: string; store_name: string; store_owner_id: string;
  reported_id: string | null; reported_name: string | null; dispute_id: string | null; dispute_status: string | null;
  created_at: string; outcome: string | null; handled_at: string | null; handled_by: string | null;
};
export type CaseRating = {
  id: string; customer_id: string; customer: string | null; conduct: number; accuracy: number; dispute_response: number | null;
  created_at: string; updated_at: string; excluded_at: string | null; entries: number; since: string;
};
export type CaseRatings = { current: { average: number; count: number } | null; ratings: CaseRating[] };
export type Access = { store_id: string; store_name: string; reason: string; until: string };
export type StoreCustomer = {
  id: string; name: string; linked: boolean; balances: { currency: string; amount: number; entries: number }[];
};
export type Entry = {
  id: string; type: string; direction: 'debit' | 'credit'; amount: number; currency: string; description: string; occurred_at: string;
  by: string | null; reversed: boolean; confirmation: string | null; dispute_id: string | null; dispute_status: string | null;
};
export type Dispute = {
  id: string; reason: string; description: string; created_at: string; status: string; resolution_note: string | null;
  resolved_at: string | null; customer: string; store: string; attachments: number;
  entry: Pick<Entry, 'type' | 'direction' | 'amount' | 'currency' | 'description' | 'occurred_at' | 'by'>;
  messages: { from: 'customer' | 'merchant'; text: string; at: string }[];
};
export type Health = {
  checked_at: string;
  alerts: { kind: string; since: string }[];
  integrity: { check: string; open: number }[];
  notifications: { waiting: number; oldest_waiting_at: string | null; later: number; sent_today: number };
  failed: { count: number; recent: number; latest_at: string | null; last_error: string | null };
  jobs: { name: string; status: string | null; at: string | null; failures: number; late: boolean }[];
  database_bytes: number; storage_bytes: number; files: number;
};
export type Audience = 'all' | 'merchants' | 'customers';
export type Broadcasts = {
  counts: Record<Audience, number>;
  next_at: string | null;
  sent: { id: string; audience: Audience; title: string; body: string; recipients: number; read: number; created_at: string }[];
};
export type Limits = Record<string, number | boolean | null>;
export type Prices = { USD?: Record<string, number> };
export type Plan = { code: string; name: string; public: boolean; limits: Limits; prices: Prices; people: number };
export type Settings = {
  enforce_limits: boolean; signup_plan: string; signup_days: number | null; open_founders: number; founders_until: string | null;
  plans: Plan[];
};

async function call<T>(name: string, args?: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.rpc(name, args);
  if (error) throw error;
  return data as T;
}

export const api = {
  me: () => call<Me>('admin_me'),
  startSession: () => call<void>('admin_start_session'),
  staff: () => call<StaffMember[]>('admin_list_staff'),
  setStaff: (m: { phone: string; name: string; role: Role; active: boolean; reason: string }) =>
    call<void>('admin_set_staff', {
      p_phone: m.phone, p_name: m.name, p_role: m.role, p_active: m.active, p_reason: m.reason,
    }),
  log: (before: number | null, limit: number) =>
    call<LogEntry[]>('admin_action_log', { p_before: before, p_limit: limit }),
  summary: () => call<Summary>('admin_summary'),
  analytics: (days: Period) => call<Analytics>('admin_analytics', { p_days: days }),
  support: (closed: boolean) => call<SupportRequest[]>('admin_support', { p_closed: closed }),
  answerSupport: (id: string, text: string, close: boolean) =>
    call<void>('admin_support_answer', { p_request_id: id, p_response: text, p_close: close }),
  payments: (pending: boolean, before: string | null) =>
    call<Payment[]>('admin_payments', { p_pending: pending, p_before: before }),
  reviewPayment: (id: string, approve: boolean, rate: number | null, note: string) =>
    call<unknown>('admin_review_payment', { p_request_id: id, p_approve: approve, p_rate: rate, p_note: note }),
  wallets: () => call<Wallet[]>('admin_wallets'),
  /** Asks for the second factor again; the server wants a recent one for sensitive changes. */
  confirmCode: async (code: string) => {
    const factors = await supabase.auth.mfa.listFactors();
    if (factors.error) throw factors.error;
    const { error } = await supabase.auth.mfa.challengeAndVerify({ factorId: factors.data.totp[0].id, code });
    if (error) throw error;
  },
  setWallet: (w: { code: string; name: string; number: string; instructions: string; active: boolean; reason: string }) =>
    call<void>('admin_set_wallet', {
      p_code: w.code, p_account_name: w.name, p_account_number: w.number, p_instructions: w.instructions,
      p_active: w.active, p_reason: w.reason,
    }),
  batches: () => call<Batch[]>('admin_code_batches'),
  batchCodes: (id: string) => call<BatchCode[]>('admin_batch_codes', { p_batch_id: id }),
  createCodes: (b: { plan: string; days: number | null; count: number | null; agent: string; note: string; before: string | null }) =>
    call<{ codes: string[] }>('admin_create_codes', {
      p_plan: b.plan, p_days: b.days, p_count: b.count, p_agent: b.agent, p_note: b.note, p_redeem_before: b.before,
    }),
  revokeCodes: (batch: string, code: string | null, reason: string) =>
    call<number>('admin_revoke_codes', { p_batch_id: batch, p_code_id: code, p_reason: reason }),
  search: (query: string) => call<Found[]>('admin_search', { p_query: query }),
  people: (sort: PeopleSort, page: number) => call<PeoplePage>('admin_people', { p_sort: sort, p_page: page }),
  person: (id: string) => call<Person>('admin_person', { p_user_id: id }),
  signOutPerson: (id: string, reason: string) => call<number>('admin_sign_out_person', { p_user_id: id, p_reason: reason }),
  grant: (id: string, plan: string, until: string, reason: string) =>
    call<void>('admin_grant_subscription', { p_user_id: id, p_plan: plan, p_until: until, p_reason: reason }),
  suspended: () => call<Suspended[]>('admin_suspended'),
  suspendStore: (id: string, reason: string, message: string) =>
    call<void>('admin_suspend_store', { p_business_id: id, p_reason: reason, p_public_message: message }),
  resumeStore: (id: string, reason: string) => call<void>('admin_lift_store_suspension', { p_business_id: id, p_reason: reason }),
  suspendPerson: (id: string, reason: string) => call<void>('admin_suspend_person', { p_user_id: id, p_reason: reason }),
  resumePerson: (id: string, reason: string) => call<void>('admin_lift_person_suspension', { p_user_id: id, p_reason: reason }),
  cases: (closed: boolean) => call<Case[]>('admin_cases', { p_closed: closed }),
  closeCase: (id: string, outcome: string) => call<void>('admin_close_case', { p_case_id: id, p_outcome: outcome }),
  caseRatings: (id: string) => call<CaseRatings>('admin_case_ratings', { p_case_id: id }),
  excludeRating: (caseId: string, rating: string, excluded: boolean, reason: string) =>
    call<void>('admin_exclude_rating', { p_case_id: caseId, p_rating_id: rating, p_excluded: excluded, p_reason: reason }),
  access: () => call<Access[]>('admin_my_access'),
  openAccess: (store: string, reason: string, caseId: string | null) =>
    call<string>('admin_open_access', { p_business_id: store, p_reason: reason, p_case_id: caseId }),
  endAccess: (store: string) => call<void>('admin_end_access', { p_business_id: store }),
  storeCustomers: (store: string, query: string) =>
    call<StoreCustomer[]>('admin_store_customers', { p_business_id: store, p_query: query }),
  customerEntries: (id: string) => call<Entry[]>('admin_customer_entries', { p_business_customer_id: id }),
  dispute: (id: string) => call<Dispute>('admin_dispute', { p_dispute_id: id }),
  health: () => call<Health>('admin_health'),
  retryNotifications: () => call<{ retried: number; closed: number }>('admin_retry_notifications'),
  broadcasts: () => call<Broadcasts>('admin_broadcasts'),
  sendBroadcast: (audience: Audience, title: string, body: string) =>
    call<number>('admin_send_broadcast', { p_audience: audience, p_title: title, p_body: body }),
  settings: () => call<Settings>('admin_settings'),
  updateSignup: (enforce: boolean, plan: string, days: number | null, reason: string) =>
    call<void>('admin_update_signup', { p_enforce: enforce, p_signup_plan: plan, p_signup_days: days, p_reason: reason }),
  updatePlan: (code: string, limits: Limits, prices: Prices, reason: string) =>
    call<void>('admin_update_plan', { p_code: code, p_limits: limits, p_prices: prices, p_reason: reason }),
  endFounders: (until: string, reason: string) => call<number>('admin_end_founders', { p_until: until, p_reason: reason }),
  signOut: () => supabase.auth.signOut({ scope: 'local' }),
};
