import { useCallback, useState } from 'react';
import { periods, type Period } from './analytics';
import { api, type Summary } from './api';
import { Board } from './Board';
import { Icon, IconBox, type IconName } from './Icon';
import { alertNames, countText, screensFor, waitText, type Role, type Screen } from './logic';
import { Pills, Problem, Refresh, Title, useLoad, type ScreenProps } from './ui';

type Task = { icon: IconName; title: string; note: string; to?: Screen; warning?: boolean };

/** What needs someone now, for this role only. */
function tasksOf(s: Summary, role: Role): Task[] {
  const mine = screensFor(role);
  const tasks: Task[] = [];
  if (s.integrity_issues > 0) {
    tasks.push({
      icon: 'alert', to: mine.includes('health') ? 'health' : undefined, warning: true, title: `فحص الأرصدة وجد ${countText(s.integrity_issues, 'خلل', 'خللان', 'أخطاء')}`,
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
      note: `أقدمها ${waitText(s.oldest_case_at)}`,
    });
  }
  if (s.pending_payments > 0 && mine.includes('payments')) {
    tasks.push({
      icon: 'card', to: 'payments', title: `${countText(s.pending_payments, 'تحويل', 'تحويلان', 'تحويلات')} بانتظار المراجعة`,
      note: `أقدمها ${waitText(s.oldest_payment_at)}`,
    });
  }
  if (s.open_support > 0 && mine.includes('support')) {
    tasks.push({
      icon: 'support', to: 'support', title: `${countText(s.open_support, 'طلب دعم', 'طلبا دعم', 'طلبات دعم')} دون إغلاق`,
      note: `أقدمها ${waitText(s.oldest_support_at)}`,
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

export function HomeScreen({ active, fail, name, role, summary, error, busy, reload, go }: ScreenProps & {
  name: string;
  role: Role;
  summary: Summary | null;
  error: string;
  busy: boolean;
  reload: () => void;
  go: (screen: Screen) => void;
}) {
  const [days, setDays] = useState<Period>(30);
  const read = useCallback(() => api.analytics(days), [days]);
  const analytics = useLoad(read, active, fail);
  const tasks = summary ? tasksOf(summary, role) : [];
  const show = (value?: number) => (value === undefined ? '–' : value.toLocaleString('en-US'));
  return (
    <>
      <Title title={`أهلًا ${name}`} note="ما يحتاج إجراءً الآن، ثم حركة التطبيق.">
        <Refresh
          busy={busy || analytics.busy}
          onClick={() => {
            reload();
            void analytics.load();
          }}
        />
      </Title>
      <Problem text={error} />

      <section className="green hero" aria-label="أرقام التطبيق">
        <div className="hero-main">
          <IconBox name="team" />
          <span>المستخدمون</span>
          <strong>{show(summary?.users)}</strong>
        </div>
        <dl>
          {([
            ['جدد هذا الأسبوع', summary?.new_users],
            ['متاجر نشطة', summary?.stores],
            ['عملاء المتاجر', summary?.customers],
            ['قيود آخر 24 ساعة', summary?.entries_today],
            ['اشتراكات سارية', summary?.paid_subscriptions],
          ] as const).map(([label, value]) => (
            <div key={label}>
              <dt>{label}</dt>
              <dd>{show(value)}</dd>
            </div>
          ))}
        </dl>
      </section>

      <section className="day">
        <h2>يحتاج إجراءً</h2>
        {summary && tasks.length === 0 && (
          <div className="card task">
            <IconBox name="done" />
            <span><strong>لا شيء ينتظرك الآن</strong></span>
          </div>
        )}
        <div className="tasks">
          {tasks.map((t) => {
            const inside = (
              <>
                <IconBox name={t.icon} tone={t.warning ? 'warning' : ''} />
                <span>
                  <strong>{t.title}</strong>
                  {t.note}
                </span>
              </>
            );
            return t.to ? (
              <button key={t.title} className="card task" onClick={() => go(t.to!)}>
                {inside}
                <Icon name="next" />
              </button>
            ) : (
              <div key={t.title} className="card task">
                {inside}
              </div>
            );
          })}
        </div>
      </section>

      <section className="day analytics" aria-busy={analytics.busy}>
        <div className="tools">
          <h2>التحليلات</h2>
          <Pills
            label="الفترة" value={String(days)} onChange={(d) => setDays(Number(d) as Period)}
            options={periods.map((d) => [String(d), d === 7 ? 'آخر 7 أيام' : `آخر ${d} يومًا`])}
          />
        </div>
        <p className="compared">الأسهم تقارن بالفترة السابقة: {days} {days === 7 ? 'أيام' : 'يومًا'} قبلها، حتى الساعة نفسها.</p>
        <Problem text={analytics.error} retry={() => void analytics.load()} />
        {!analytics.data && !analytics.error && <p role="status">جارٍ حساب الأرقام…</p>}
        {analytics.data && <Board data={analytics.data} />}
      </section>
    </>
  );
}
