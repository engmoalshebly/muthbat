import type { Summary } from './api';
import type { IconName } from './Icon';
import { alertNames, countText, screensFor, waitText, type Role, type Screen } from './logic';

/** One request has no «oldest» among it. */
const since = (count: number, oldest: string | null) => `${count > 1 ? 'أقدمها ' : ''}${waitText(oldest)}`;

export type Task = { icon: IconName; title: string; note: string; to?: Screen; warning?: boolean };

/** What needs someone now, for this role only. */
export function tasksOf(s: Summary, role: Role): Task[] {
  const mine = screensFor(role);
  const tasks: Task[] = [];
  if (s.integrity_issues > 0) {
    tasks.push({
      icon: 'alert', to: mine.includes('health') ? 'health' : undefined, warning: true, title: `كشف فحص الأرصدة ${countText(s.integrity_issues, 'خلل', 'خللان', 'أخطاء')}`,
      note: 'يحتاج مراجعة تقنية.',
    });
  }
  // The other alerts are already tasks of their own below.
  for (const kind of s.alerts.filter((a) => (a === 'jobs' || a === 'push') && mine.includes('health'))) {
    tasks.push({ icon: 'pulse', to: 'health', warning: true, title: alertNames[kind], note: 'التفاصيل في «صحة النظام».' });
  }
  if (s.open_cases > 0 && mine.includes('cases')) {
    tasks.push({
      icon: 'flag', to: 'cases', title: `${countText(s.open_cases, 'بلاغ', 'بلاغان', 'بلاغات')} بانتظار المراجعة`,
      note: since(s.open_cases, s.oldest_case_at),
    });
  }
  if (s.pending_payments > 0 && mine.includes('payments')) {
    tasks.push({
      icon: 'card', to: 'payments', title: `${countText(s.pending_payments, 'تحويل', 'تحويلان', 'تحويلات')} بانتظار المراجعة`,
      note: since(s.pending_payments, s.oldest_payment_at),
    });
  }
  if (s.open_support > 0 && mine.includes('support')) {
    tasks.push({
      icon: 'support', to: 'support', title: `${countText(s.open_support, 'طلب دعم', 'طلبا دعم', 'طلبات دعم')} دون إغلاق`,
      note: since(s.open_support, s.oldest_support_at),
    });
  }
  if (s.active_wallets === 0 && mine.includes('payments')) {
    tasks.push({
      icon: 'finance', to: 'payments', warning: true, title: 'لا توجد محفظة مفعّلة',
      note: 'لا يستطيع أي تاجر الدفع حتى يضيف المالك رقم محفظة ويفعّلها.',
    });
  }
  if (s.failed_notifications > 0) {
    tasks.push({
      icon: 'bell', to: mine.includes('health') ? 'health' : undefined, warning: true, title: `${countText(s.failed_notifications, 'إشعار', 'إشعاران', 'إشعارات')} تعذر إرسالها`,
      note: 'توقفت بعد 8 محاولات.',
    });
  }
  return tasks;
}
