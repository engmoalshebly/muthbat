import { useCallback, useState } from 'react';
import { periods, type Period } from './analytics';
import { api, type Summary } from './api';
import { Board } from './Board';
import { Icon, IconBox } from './Icon';
import type { Role, Screen } from './logic';
import { tasksOf } from './tasks';
import { Actions, Pills, Problem, Refresh, useLoad, type ScreenProps } from './ui';

export function HomeScreen({ active, fail, role, summary, error, busy, reload, go }: ScreenProps & {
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
      <Actions active={active}>
        <Refresh
          busy={busy || analytics.busy}
          onClick={() => {
            reload();
            void analytics.load();
          }}
        />
      </Actions>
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
        <h2>بانتظار إجراء</h2>
        {summary && tasks.length === 0 && (
          <div className="card task">
            <IconBox name="done" />
            <span><strong>لا توجد مهام بانتظارك</strong>تظهر هنا الطلبات والتنبيهات الجديدة.</span>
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
