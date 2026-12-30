// Rules with no page and no network, so they can be tested alone.

export type Role = 'owner' | 'finance' | 'support' | 'auditor';
export type Screen = 'home' | 'support' | 'cases' | 'payments' | 'codes' | 'people' | 'health' | 'settings' | 'staff' | 'log';

export const roleNames: Record<Role, string> = {
  owner: 'مالك المنصة',
  finance: 'مالية',
  support: 'دعم',
  auditor: 'مراقب',
};

export const roleNotes: Record<Role, string> = {
  owner: 'كل الأقسام، ومعها الموظفون والمحافظ والإيقاف والإعدادات.',
  finance: 'يراجع المدفوعات، ويصدر الأكواد، ويمنح اشتراكًا حتى 90 يومًا.',
  support: 'يرد على الطلبات والبلاغات، ويبحث عن المستخدمين، ويفتح سجل متجر للقراءة نصف ساعة بسبب مكتوب.',
  auditor: 'يرى الأرقام العامة وصحة النظام والسجل، ولا يغيّر شيئًا.',
};

/** What each role sees. The server refuses the rest whatever this says. */
export function screensFor(role: Role): Screen[] {
  const screens: Record<Role, Screen[]> = {
    owner: ['home', 'support', 'cases', 'payments', 'codes', 'people', 'health', 'settings', 'staff', 'log'],
    finance: ['home', 'payments', 'codes', 'people'],
    support: ['home', 'support', 'cases', 'people'],
    auditor: ['home', 'health', 'log'],
  };
  return screens[role] ?? [];
}

export const soldPlans = ['merchant', 'pro', 'wholesale'] as const;
export const planNames: Record<string, string> = {
  free: 'مجاني', merchant: 'تاجر', pro: 'محترف', wholesale: 'جملة وفروع', founder: 'المؤسسون',
};
export const periodNames: Record<string, string> = { month: 'شهر', quarter: 'ثلاثة أشهر', year: 'سنة' };
export const currencyNames: Record<string, string> = { YER: 'ريال يمني', SAR: 'ريال سعودي', USD: 'دولار' };
export const kindNames: Record<string, string> = {
  support: 'سؤال أو مشكلة', data_export: 'تصدير البيانات', account_deletion: 'حذف الحساب',
};
export const storeStatusNames: Record<string, string> = { suspended: 'موقوف', closed: 'مغلق' };
export const eventNames: Record<string, string> = {
  created: 'بداية الحساب', backfilled: 'بداية الحساب', granted: 'منح يدوي', extended: 'تمديد', changed: 'تغيير الخطة',
  redeemed: 'كود تفعيل', payment_approved: 'دفع بالمحفظة',
};

export const caseReasonNames: Record<string, string> = {
  fake_debt: 'دين وهمي', harassment: 'إساءة أو تهديد', impersonation: 'انتحال شخصية', privacy: 'خصوصية', other: 'سبب آخر',
};
export const sideNames: Record<string, string> = { customer: 'العميل', merchant: 'المتجر' };
export const disputeStatusNames: Record<string, string> = {
  open: 'مفتوح', awaiting_merchant: 'بانتظار المتجر', awaiting_customer: 'بانتظار العميل', escalated: 'قيد المتابعة',
  accepted: 'قبله المتجر', partially_accepted: 'صحّح المتجر المبلغ', rejected: 'رفضه المتجر', closed: 'مغلق',
};
export const disputeReasonNames: Record<string, string> = {
  wrong_amount: 'المبلغ غير صحيح', unknown_transaction: 'عملية غير معروفة', duplicate: 'عملية مكررة', already_paid: 'سبق دفعها',
  wrong_date: 'التاريخ غير صحيح', wrong_description: 'الوصف غير صحيح', other: 'سبب آخر',
};
export const entryNames: Record<string, string> = {
  opening_balance: 'رصيد افتتاحي', debt: 'دين', payment: 'دفعة', discount: 'خصم', reversal: 'عكس قيد',
};
const serverCorrection = /^قيمة مصححة للعملية [0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

/** An entry's description without the raw id that resolve_dispute writes in a corrected amount. */
export const entryText = (description: string | null | undefined) =>
  serverCorrection.test((description ?? '').trim()) ? 'قيمة مصححة بعد اعتراض' : description ?? '';

export const checkNames: Record<string, string> = {
  ar_reconciliation: 'رصيد العميل يطابق الدفتر المحاسبي', balance_drift: 'الرصيد المحفوظ يطابق مجموع القيود',
  journal_unbalanced: 'كل قيد محاسبي متوازن', journal_missing: 'كل عملية لها قيد محاسبي',
};
export const jobNames: Record<string, string> = {
  'expire-customer-link-requests': 'إنهاء طلبات الربط القديمة', 'muthbat-ar-reconciliation-hourly': 'مطابقة أرصدة العملاء',
  'merchant-sync-snapshot-expiry': 'تنظيف نسخ مزامنة التجار', 'customer-read-snapshot-expiry': 'تنظيف نسخ قراءة العملاء',
  'notification-outbox-minute': 'إرسال الإشعارات', 'notification-automation-quarter-hour': 'التذكيرات التلقائية',
  'muthbat-financial-integrity-hourly': 'فحص سلامة الأرصدة', 'auth-throttle-cleanup': 'تنظيف محاولات الدخول',
  'admin-alerts-quarter-hour': 'تنبيهات مالك المنصة',
};
export const alertNames: Record<string, string> = {
  integrity: 'خلل في سلامة الأرصدة', jobs: 'مهمة مجدولة متعطلة', push: 'الإشعارات متأخرة عن الإرسال',
  payments: 'دفعة تنتظر المراجعة منذ أكثر من يوم', support: 'طلب دعم ينتظر الرد منذ أكثر من يوم',
};
export const audienceNames: Record<string, string> = { all: 'الجميع', merchants: 'التجار', customers: 'العملاء' };
/** The limits of a plan, in the order they are shown. */
export const limitNames: Record<string, string> = {
  customers: 'العملاء', businesses: 'المتاجر', currencies: 'العملات', statements_per_month: 'كشوف الحساب شهريًا',
  storage_mb: 'مساحة الملفات (م.ب)', automation: 'التذكيرات التلقائية', advanced_accounting: 'المحاسبة المتقدمة',
  statement_watermark: 'علامة مائية على الكشوف',
};

export const countries = [
  { name: 'اليمن', dial: '967' },
  { name: 'السعودية', dial: '966' },
  { name: 'مصر', dial: '20' },
  { name: 'الإمارات', dial: '971' },
  { name: 'عُمان', dial: '968' },
  { name: 'الكويت', dial: '965' },
  { name: 'قطر', dial: '974' },
  { name: 'البحرين', dial: '973' },
  { name: 'الأردن', dial: '962' },
  { name: 'العراق', dial: '964' },
];

/** Digits only, with Arabic-Indic and Persian digits turned into 0-9. */
export function digitsOf(value: string): string {
  return value
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/\D/g, '');
}

/** A password as the app saves it: Arabic-Indic and Persian digits become 0-9. */
export function passwordOf(value: string): string {
  return value.replace(/[٠-٩۰-۹]/g, (d) => digitsOf(d));
}

/** What is wrong with a new password, or null. Same rules as the app. */
export function newPasswordProblem(password: string, repeated: string): string | null {
  if (password.length < 8) return 'كلمة المرور 8 أحرف أو أرقام على الأقل.';
  if (password.length > 128) return 'كلمة المرور 128 حرفًا على الأكثر.';
  return passwordOf(password) === passwordOf(repeated) ? null : 'كلمتا المرور غير متطابقتين.';
}

/** A typed number, or null when it is not one. Accepts Arabic digits and separators. */
export function numberOf(value: string): number | null {
  const text = value
    .replace(/[٠-٩]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[۰-۹]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/٫/g, '.')
    .replace(/[,٬\s]/g, '');
  return /^\d+(\.\d+)?$/.test(text) ? Number(text) : null;
}

/** The full number, or null when it cannot be one. Same rules as the app. */
export function fullPhone(raw: string, dial: string): string | null {
  let digits = digitsOf(raw);
  if (raw.trim().startsWith('00')) digits = digits.slice(2);
  if (!(digits.startsWith(dial) && digits.length > dial.length + 6)) {
    digits = dial + digits.replace(/^0/, '');
  }
  return digits.length >= 10 && digits.length <= 15 ? `+${digits}` : null;
}

/** These mean the sign-in is over, not that one request failed. */
export function endsSession(message: string): boolean {
  return ['Not authorized', 'mfa_required', 'session_expired', 'JWT expired'].includes(message);
}

const messages: Record<string, string> = {
  'Not authorized': 'هذا الحساب ليس ضمن فريق الإدارة.',
  mfa_required: 'أكمل التحقق الثنائي أولًا.',
  session_expired: 'انتهت الجلسة. سجّل الدخول من جديد.',
  'JWT expired': 'انتهت الجلسة. سجّل الدخول من جديد.',
  role_denied: 'دورك لا يسمح بهذا الإجراء.',
  account_not_found: 'لا يوجد حساب بهذا الرقم. يجب إنشاء الحساب من التطبيق أولًا.',
  personal_account: 'هذا الرقم له متجر أو مرتبط بمتجر. استخدم رقمًا مخصصًا للإدارة.',
  own_role: 'لا يمكنك تغيير دورك أو حالتك بنفسك.',
  last_owner: 'لا يمكن إيقاف آخر مالك للمنصة.',
  reason_required: 'اكتب سببًا من 3 أحرف على الأقل.',
  code_required: 'اكتب رمز التحقق من جديد ثم احفظ.',
  staff_account: 'هذا حساب موظف. يُدار من قسم الموظفين.',
  owner_only: 'هذا التعديل للمالك فقط: مدة تتجاوز 90 يومًا، أو تقليل لما لدى المستخدم.',
  payment_not_found: 'لم يعد هذا الطلب موجودًا.',
  already_reviewed: 'راجع هذا الطلب شخص آخر، أو ألغاه صاحبه.',
  rate_required: 'اكتب سعر الدولار اليوم.',
  amount_short: 'المبلغ أقل من سعر الخطة. اكتب سبب القبول، أو ارفض الطلب.',
  founder_active: 'هذا المستخدم على خطة «المؤسسون» بلا نهاية، فلا يحتاج الدفع. ارفض الطلب مع توضيح السبب.',
  higher_plan_active: 'لدى المستخدم خطة أعلى سارية. ارفض الطلب مع توضيح السبب.',
  wallet_incomplete: 'اكتب اسم الحساب ورقمه قبل التفعيل.',
  text_too_long: 'النص أطول من المسموح.',
  invalid_days: 'المدة من 1 إلى 1100 يوم.',
  invalid_count: 'العدد من 1 إلى 500 كود.',
  agent_required: 'اكتب اسم الوكيل.',
  date_passed: 'اختر يومًا لم يمضِ بعد.',
  invalid_date: 'اختر تاريخًا قادمًا خلال 3 سنوات.',
  invalid_plan: 'هذه الخطة غير متاحة.',
  daily_limit: 'بلغت الحد اليومي. حاول بعد 24 ساعة من آخر مرة.',
  message_required: 'اكتب النص بالطول المطلوب.',
  store_not_found: 'هذا المتجر مغلق أو لم يعد موجودًا.',
  already_suspended: 'الإيقاف مفعّل من قبل. حدّث الصفحة.',
  not_suspended: 'رُفع الإيقاف من قبل. حدّث الصفحة.',
  case_not_found: 'لم يعد هذا البلاغ موجودًا.',
  rating_not_found: 'تغيّر هذا التقييم أو حُذف. حدّث القائمة.',
  own_case: 'أنت طرف في هذا البلاغ. يغلقه موظف آخر.',
  access_required: 'انتهت مدة الاطلاع على هذا المتجر. افتحها من جديد بسبب.',
  audience_required: 'اختر من تصله الرسالة.',
  audience_empty: 'لا يوجد أحد في هذه الفئة الآن.',
  invalid_number: 'راجع الأرقام: يجب أن تكون موجبة وضمن المسموح.',
  wallet_required: 'فعّل محفظة واحدة على الأقل قبل تطبيق الحدود، حتى يستطيع التجار الدفع.',
  nothing_to_revoke: 'لا توجد أكواد متاحة لإلغائها.',
  'Request is already closed': 'أُغلق هذا الطلب من قبل.',
  'Response is required': 'اكتب الرد أولًا.',
  'Response is too long': 'مجموع الردود على هذا الطلب تجاوز 4000 حرف.',
  invalid_name: 'اكتب اسمًا من حرفين على الأقل.',
  invalid_credentials: 'رقم الهاتف أو كلمة المرور غير صحيحة.',
  mfa_verification_failed: 'الرمز غير صحيح أو انتهت صلاحيته. اكتب الرمز الظاهر الآن.',
  invalid_phone: 'اكتب رقم هاتف صحيحًا ومكتملًا.',
  invalid_otp: 'الرمز غير صحيح أو انتهت صلاحيته. اكتب أحدث رمز وصلك، أو اطلب رمزًا جديدًا.',
  recovery_unavailable: 'لا يوجد حساب بهذا الرقم. راجع الرقم ورمز الدولة.',
  otp_request_failed: 'تعذر إنشاء رمز جديد. حاول بعد دقيقة.',
  otp_delivery_failed: 'لم يصل الرمز إلى واتساب. تأكد أن الرقم مسجّل فيه، ثم حاول بعد دقيقة.',
  otp_delivery_unavailable: 'إرسال رموز واتساب غير متاح الآن. حاول بعد قليل.',
  otp_delivery_disabled: 'إرسال رموز واتساب متوقف في هذه البيئة.',
  over_request_rate_limit: 'محاولات كثيرة. انتظر قليلًا ثم حاول مجددًا.',
};

/** The refusal of a recovery call. The server says how long a block lasts. */
export function recoveryErrorText(error: { code?: string; status?: number; retryAfterSeconds?: number }): string {
  const seconds = error.retryAfterSeconds;
  if (error.code !== 'rate_limited' || !seconds) return errorText(error);
  if (seconds <= 60) return `انتظر ${countText(seconds, 'ثانية', 'ثانيتين', 'ثوانٍ')} ثم اطلب رمزًا جديدًا.`;
  const minutes = Math.ceil(seconds / 60);
  const wait = minutes <= 60
    ? countText(minutes, 'دقيقة', 'دقيقتين', 'دقائق')
    : countText(Math.ceil(minutes / 60), 'ساعة', 'ساعتين', 'ساعات');
  return `محاولات كثيرة. حاول بعد ${wait}.`;
}

/** What to tell the person. Known codes come first, then the network. */
export function errorText(error: unknown): string {
  const e = (error ?? {}) as { code?: string; message?: string; status?: number; name?: string };
  const known = (e.code && messages[e.code]) || (e.message && messages[e.message]);
  if (known) return known;
  if (e.status === 429) return messages.over_request_rate_limit;
  // The sign-in library also calls the server's own failures "retryable".
  if (e.status && e.status >= 500) return 'حدث خطأ في الخادم. حاول بعد قليل، وإن تكرر فأبلغ المسؤول التقني.';
  if (e.name === 'AuthRetryableFetchError' || /failed to fetch|networkerror/i.test(e.message ?? '')) {
    return 'تعذر الاتصال بالخادم. تحقق من الإنترنت ثم حاول مجددًا.';
  }
  return 'تعذر إكمال الطلب. حاول مجددًا.';
}

export type LogEntry = {
  id: number;
  actor_name: string | null;
  actor_role: string;
  action: string;
  target_type: string | null;
  target_id: string | null;
  target_name?: string | null;
  reason: string | null;
  old_data: Record<string, unknown> | null;
  new_data: Record<string, unknown> | null;
  created_at: string;
};

const actionNames: Record<string, string> = {
  'session.start': 'دخل إلى المنصة',
  'staff.add': 'أضاف موظفًا',
  'staff.update': 'عدّل موظفًا',
  'support.reply': 'رد على طلب دعم',
  'support.close': 'أغلق طلب دعم',
  'payment.approve': 'وافق على تحويل',
  'payment.reject': 'رفض تحويلًا',
  'wallet.update': 'عدّل محفظة',
  'codes.create': 'أصدر دفعة أكواد',
  'codes.revoke': 'ألغى أكواد تفعيل',
  'person.view': 'فتح صفحة مستخدم',
  'person.sign_out': 'سجّل خروج مستخدم',
  'subscription.grant': 'عدّل اشتراك مستخدم',
  'store.suspend': 'أوقف متجرًا',
  'store.resume': 'رفع الإيقاف عن متجر',
  'person.suspend': 'أوقف حسابًا',
  'person.resume': 'رفع الإيقاف عن حساب',
  'notifications.retry': 'أعاد إرسال الإشعارات الفاشلة',
  'case.close': 'أنهى بلاغًا أو تصعيدًا',
  'case.ratings_read': 'قرأ تقييمات متجر ضمن اعتراض',
  'rating.exclude': 'استبعد تقييمًا من متوسط',
  'rating.restore': 'أعاد تقييمًا إلى متوسط',
  'access.open': 'فتح سجل متجر للقراءة',
  'access.read': 'قرأ من سجل متجر',
  'access.end': 'أنهى الاطلاع على متجر',
  'broadcast.send': 'أرسل رسالة عامة',
  'settings.signup': 'عدّل إعدادات الاشتراك',
  'settings.plan': 'عدّل خطة',
  'settings.founders': 'حدد نهاية خطة المؤسسين',
};

/** What was done, and to whom when the entry says so. */
export function actionText(
  entry: Pick<LogEntry, 'action' | 'old_data' | 'new_data' | 'target_name'> & { target_id?: string | null },
): string {
  const name = entry.old_data?.name ?? entry.new_data?.name;
  if (name && entry.action === 'staff.add') return `أضاف ${name} إلى الموظفين`;
  if (name && entry.action === 'staff.update') return `عدّل بيانات ${name}`;
  const text = actionNames[entry.action] ?? entry.action;
  if (entry.action === 'settings.plan') return `${text}: ${planNames[entry.target_id ?? ''] ?? entry.target_id}`;
  if (entry.action === 'wallet.update') return `${text}: ${String(entry.new_data?.wallet ?? '')}`;
  return entry.target_name ? `${text}: ${entry.target_name}` : text;
}

export const roleName = (role: string) =>
  role === 'operator' ? 'مشغّل قاعدة البيانات' : (roleNames[role as Role] ?? role);

const fieldNames: Record<string, string> = {
  name: 'الاسم', role: 'الدور', active: 'الحالة', plan: 'الخطة', until: 'حتى', period: 'المدة', amount: 'المبلغ',
  currency: 'العملة', reference: 'رقم العملية', rate: 'سعر الدولار', usd: 'يساوي بالدولار', expected_usd: 'السعر بالدولار',
  account_name: 'اسم الحساب', account_number: 'الرقم', instructions: 'التعليمات', days: 'الأيام', count: 'العدد',
  agent: 'الوكيل', redeem_before: 'للاستخدام حتى', last4: 'آخر الكود', closed: 'أُغلق الطلب', phone: 'من التطبيق',
  message: 'الرسالة للمتجر', retried: 'أُعيد إرسالها', kind: 'النوع', view: 'ما قُرئ', audience: 'إلى', title: 'العنوان',
  text: 'النص', enforce: 'تطبيق حدود الخطط', limits: 'الحدود', prices: 'الأسعار بالدولار',
};
const viewNames: Record<string, string> = { customers: 'قائمة العملاء والأرصدة', entries: 'قيود عميل', dispute: 'اعتراض' };

/** A number, «بلا حد» for no limit, or yes and no. */
export const limitText = (value: number | boolean | null) =>
  value === null ? 'بلا حد' : typeof value === 'boolean' ? (value ? 'نعم' : 'لا') : value.toLocaleString('en-US');

const pricesText = (prices: { USD?: Record<string, number> }) =>
  Object.keys(periodNames).filter((p) => prices.USD?.[p]).map((p) => `${periodNames[p]} ${prices.USD![p]}`).join('، ') || 'بلا سعر';
const limitsText = (limits: Record<string, number | boolean | null>) =>
  Object.keys(limitNames).filter((k) => k in limits).map((k) => `${limitNames[k]} ${limitText(limits[k])}`).join('، ');

function shown(field: string, value: unknown): string {
  if (field === 'role') return roleName(String(value));
  if (field === 'active') return value ? 'فعّال' : 'موقوف';
  if (field === 'plan') return planNames[String(value)] ?? String(value ?? '—');
  if (field === 'period') return periodNames[String(value)] ?? String(value);
  if (field === 'currency') return currencyNames[String(value)] ?? String(value);
  if (field === 'closed' && typeof value === 'number') return `${value} قديمة`;
  if (field === 'closed' || field === 'enforce' || field === 'phone') return value ? 'نعم' : 'لا';
  if (field === 'kind') return value === 'report' ? 'بلاغ' : value === 'rating' ? 'اعتراض على متوسط' : 'تصعيد';
  if (field === 'view') return viewNames[String(value)] ?? String(value);
  if (field === 'audience') return audienceNames[String(value)] ?? String(value);
  if (field === 'limits') return limitsText(value as never);
  if (field === 'prices') return pricesText(value as never);
  if (field === 'until') return value ? dayText(String(value)) : 'دون تاريخ';
  if (field === 'redeem_before') return dayText(String(value));
  return String(value ?? '—');
}

/** One line per field: only what changed, or everything for something new. */
export function changesOf(entry: Pick<LogEntry, 'old_data' | 'new_data'> & { action?: string }): string[] {
  const { old_data: before, new_data: after } = entry;
  if (!after) return [];
  return Object.keys(after)
    .filter((key) => key !== 'wallet' && key !== 'rating' && !(entry.action === 'access.read' && key !== 'view'))
    .filter((key) => !before || JSON.stringify(before[key]) !== JSON.stringify(after[key]))
    .map((key) => {
      const name = fieldNames[key] ?? key;
      return before
        ? `${name}: من «${shown(key, before[key])}» إلى «${shown(key, after[key])}»`
        : `${name}: ${shown(key, after[key])}`;
    });
}

const dateFormat = new Intl.DateTimeFormat('ar-u-nu-latn', { dateStyle: 'medium', timeStyle: 'short' });
const dayFormat = new Intl.DateTimeFormat('ar-u-nu-latn', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
const timeFormat = new Intl.DateTimeFormat('ar-u-nu-latn', { timeStyle: 'short' });
export const timeText = (iso: string) => timeFormat.format(new Date(iso));

/** Entries under the day they happened, in the order they came. */
export function byDay(entries: LogEntry[]): { day: string; entries: LogEntry[] }[] {
  const days: { day: string; entries: LogEntry[] }[] = [];
  for (const entry of entries) {
    const day = dayFormat.format(new Date(entry.created_at));
    const last = days[days.length - 1];
    if (last?.day === day) last.entries.push(entry);
    else days.push({ day, entries: [entry] });
  }
  return days;
}

export const dateText = (iso: string | null) => (iso ? dateFormat.format(new Date(iso)) : '—');

export type StaffFilter = 'all' | 'unprotected' | 'stopped';
type Listed = { name: string; phone: string; active: boolean; mfa: boolean };

/** Someone who can sign in but has not turned on the second step. */
export const isUnprotected = (m: Listed) => m.active && !m.mfa;

export function matchStaff<T extends Listed>(staff: T[], filter: StaffFilter, search: string): T[] {
  const text = search.trim().toLowerCase();
  const digits = digitsOf(search).replace(/^0+/, '');
  return staff.filter(
    (m) =>
      (filter === 'all' || (filter === 'stopped' ? !m.active : isUnprotected(m))) &&
      (!text || m.name.toLowerCase().includes(text) || (digits !== '' && m.phone.includes(digits))),
  );
}

const shortDay = new Intl.DateTimeFormat('ar-u-nu-latn', { day: 'numeric', month: 'long', year: 'numeric' });
export const dayText = (iso: string) => shortDay.format(new Date(iso));

/** From 11 to 99 a single noun takes «ًا», except after ة or اء, or when it has it already. */
const counted = (noun: string) => (/\s|ة$|اء$|ًا$/.test(noun) ? noun : `${noun}ًا`);

/** «طلبان», «3 طلبات», «11 طلبًا», «100 طلب»: the counted noun in its right form. A phrase gives its own `many`. */
export function countText(n: number, one: string, two: string, few: string, many?: string): string {
  if (n === 1) return one;
  if (n === 2) return two;
  const last = n % 100;
  // «واحد» belongs to one alone: «مشترك واحد», but «11 مشتركًا».
  const noun = one.replace(/ واحدة?$/, '');
  return `${n.toLocaleString('en-US')} ${last >= 3 && last <= 10 ? few : last > 10 ? many ?? counted(noun) : noun}`;
}

/** How long something has been waiting. */
export function waitText(iso: string | null, now = Date.now()): string {
  if (!iso) return '';
  const minutes = Math.floor((now - Date.parse(iso)) / 60_000);
  if (minutes < 1) return 'وصل الآن';
  if (minutes < 60) return `منذ ${countText(minutes, 'دقيقة', 'دقيقتين', 'دقائق')}`;
  if (minutes < 1440) return `منذ ${countText(Math.floor(minutes / 60), 'ساعة', 'ساعتين', 'ساعات')}`;
  return `منذ ${countText(Math.floor(minutes / 1440), 'يوم', 'يومين', 'أيام')}`;
}

export const moneyText = (amount: number, currency: string) =>
  `${amount.toLocaleString('en-US', { maximumFractionDigits: 2 })} ${currencyNames[currency] ?? currency}`;

/** The transfer in dollars, and whether it is less than the price. Same rule as the server. */
export function amountCheck(amount: number, currency: string, rate: number | null, expected: number | null) {
  const perDollar = currency === 'USD' ? 1 : rate;
  if (!perDollar) return null;
  const usd = Math.round((amount / perDollar) * 100) / 100;
  return { usd, short: expected !== null && usd < expected * 0.97 };
}

export function sizeText(bytes: number): string {
  const mb = bytes / 1_048_576;
  return mb >= 1024 ? `${(mb / 1024).toFixed(1)} غ.ب` : `${mb.toLocaleString('en-US', { maximumFractionDigits: mb < 10 ? 1 : 0 })} م.ب`;
}

/** Whole minutes left before a time, never below zero. */
export const minutesLeft = (iso: string, now = Date.now()) => Math.max(0, Math.ceil((Date.parse(iso) - now) / 60_000));

/** The last moment of a day picked in a date field, on this computer's clock. */
export const endOfDay = (day: string) => new Date(`${day}T23:59:59`).toISOString();

/** A day from today, as a date field writes it. */
export function inputDay(fromToday: number, now = new Date()): string {
  const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + fromToday);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}
