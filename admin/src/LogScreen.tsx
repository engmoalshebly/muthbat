import { useCallback, useEffect, useRef, useState } from 'react';
import { api } from './api';
import { Icon, IconBox, type IconName } from './Icon';
import { actionText, byDay, changesOf, roleName, timeText, type LogEntry } from './logic';

const PAGE = 50;
const icons: Record<string, IconName> = {
  'session.start': 'enter', 'staff.add': 'add', 'staff.update': 'edit',
  'support.reply': 'reply', 'support.close': 'support', 'payment.approve': 'done', 'payment.reject': 'close',
  'wallet.update': 'finance', 'codes.create': 'ticket', 'codes.revoke': 'ticket', 'person.view': 'show',
  'person.sign_out': 'leave', 'subscription.grant': 'owner',
  'store.suspend': 'stop', 'store.resume': 'done', 'person.suspend': 'stop', 'person.resume': 'done', 'notifications.retry': 'bell',
  'case.close': 'flag', 'access.open': 'book', 'access.read': 'book', 'access.end': 'book', 'broadcast.send': 'send',
  'settings.signup': 'settings', 'settings.plan': 'settings', 'settings.founders': 'settings',
};

export function LogScreen({ active, fail }: { active: boolean; fail: (error: unknown) => string }) {
  const [entries, setEntries] = useState<LogEntry[]>([]);
  const [more, setMore] = useState(false);
  const [busy, setBusy] = useState(true);
  const [error, setError] = useState('');
  const loaded = useRef(false);

  const load = useCallback(
    async (before: number | null) => {
      setBusy(true);
      setError('');
      try {
        const page = await api.log(before, PAGE);
        setEntries((shown) => (before === null ? page : [...shown, ...page]));
        setMore(page.length === PAGE);
      } catch (e) {
        setError(fail(e));
      } finally {
        setBusy(false);
      }
    },
    [fail],
  );
  useEffect(() => {
    if (active || !loaded.current) void load(null);
    loaded.current = true;
  }, [active, load]);

  return (
    <>
      <header className="title">
        <div>
          <h1 tabIndex={-1}>سجل الإجراءات</h1>
          <p>كل ما نُفّذ من المنصة، الأحدث أولًا. لا يمكن تعديله أو حذفه.</p>
        </div>
        <button className="soft" disabled={busy} onClick={() => void load(null)}>
          <Icon name="refresh" /> تحديث
        </button>
      </header>
      {error && (
        <p className="problem" role="alert">
          {error}
        </p>
      )}
      {byDay(entries).map(({ day, entries: ofDay }) => (
        <section key={day} className="day">
          <h2>{day}</h2>
          <ol className="card">
            {ofDay.map((e) => (
              <li key={e.id}>
                <IconBox name={icons[e.action] ?? 'log'} tone={['session.start', 'person.view', 'access.read'].includes(e.action) ? 'muted' : ''} />
                <div className="what">
                  <strong>{actionText(e)}</strong>
                  <span>
                    {e.actor_name ? `${e.actor_name} (${roleName(e.actor_role)})` : roleName(e.actor_role)}
                  </span>
                </div>
                <div className="changes">
                  {changesOf(e).map((line) => (
                    <span key={line}>{line}</span>
                  ))}
                  {e.reason && <span className="reason">السبب: {e.reason}</span>}
                </div>
                <time dateTime={e.created_at}>{timeText(e.created_at)}</time>
              </li>
            ))}
          </ol>
        </section>
      ))}
      {busy && entries.length === 0 && <p role="status">جارٍ التحميل…</p>}
      {!busy && !error && entries.length === 0 && (
        <div className="card empty">
          <IconBox name="log" />
          <h2>لا توجد إجراءات بعد</h2>
          <p>سيظهر هنا أول دخول أو تعديل.</p>
        </div>
      )}
      {more && (
        <button className="older" disabled={busy} onClick={() => void load(entries[entries.length - 1].id)}>
          {busy ? 'جارٍ التحميل…' : 'عرض الأقدم'}
        </button>
      )}
    </>
  );
}
