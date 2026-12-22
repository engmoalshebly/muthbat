import type { ReactNode } from 'react';
import type { Summary } from './api';
import { target } from './config';
import { Icon, IconBox } from './Icon';
import { roleNames, roleNotes, type Role, type Screen } from './logic';
import { sections } from './sections';
import { tasksOf } from './tasks';
import { Problem } from './ui';

const hide = (from: HTMLElement) => from.closest<HTMLElement>('[popover]')?.hidePopover();

/** The top bar: where you are, what this section offers, what is waiting, and who you are. */
export function Bar({ screen, nested, me, idle, summary, error, reload, go, leave, slot }: {
  screen: Screen;
  /** A person or a store is open and carries the page's own heading. */
  nested: boolean;
  me: { name: string; role: Role };
  idle: number;
  summary: Summary | null;
  error: string;
  reload: () => void;
  go: (screen: Screen) => void;
  leave: () => void;
  /** Receives the place where the open section puts its buttons. */
  slot: (element: HTMLElement | null) => void;
}) {
  const { title, note } = sections[screen];
  const tasks = summary ? tasksOf(summary, me.role) : [];
  return (
    <header className="bar">
      <div className="where">
        {nested ? <strong>{title}</strong> : <h1 tabIndex={-1}>{title}</h1>}
        <p>{note}</p>
      </div>
      <span className="env">{target.label}</span>
      <div className="bar-actions" ref={slot} />
      <button className="square bell" popoverTarget="alerts" aria-label={tasks.length ? `التنبيهات، ${tasks.length}` : 'التنبيهات'} title="التنبيهات">
        <Icon name="bell" />
        {tasks.length > 0 && <b className="count" aria-hidden="true">{tasks.length}</b>}
      </button>
      <section id="alerts" className="pop" popover="auto" aria-label="التنبيهات" onToggle={(e) => e.newState === 'open' && reload()}>
        <h2>بانتظار إجراء</h2>
        <Problem text={error} retry={reload} />
        {!summary && !error && <p role="status">جارٍ التحميل…</p>}
        {summary && tasks.length === 0 && <p>لا توجد مهام بانتظارك.</p>}
        {tasks.map((t) => {
          const inside: ReactNode = (
            <>
              <IconBox name={t.icon} tone={t.warning ? 'warning' : ''} />
              <span><strong>{t.title}</strong>{t.note}</span>
            </>
          );
          return t.to ? (
            <button
              key={t.title} className="task"
              onClick={(e) => {
                hide(e.currentTarget);
                go(t.to!);
              }}
            >
              {inside}
              <Icon name="next" />
            </button>
          ) : <div key={t.title} className="task">{inside}</div>;
        })}
      </section>
      <button className="account" popoverTarget="account" aria-label={`الحساب: ${me.name}، ${roleNames[me.role]}`}>
        <span className="box" aria-hidden="true">{me.name.trim().charAt(0)}</span>
        <span className="who"><strong>{me.name}</strong>{roleNames[me.role]}</span>
      </button>
      <section id="account" className="pop" popover="auto" aria-label="الحساب">
        <div className="task">
          <IconBox name={me.role} />
          <span><strong>{me.name}</strong>{roleNames[me.role]}</span>
        </div>
        <p>{roleNotes[me.role]}</p>
        <p>يُسجَّل خروجك تلقائيًا بعد {idle} دقيقة دون استخدام.</p>
        <button className="danger" onClick={leave}><Icon name="leave" /> تسجيل الخروج</button>
      </section>
    </header>
  );
}
