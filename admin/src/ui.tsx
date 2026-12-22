import { createContext, useCallback, useContext, useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react';
import { createPortal } from 'react-dom';
import { api } from './api';
import { Icon, IconBox, type IconName } from './Icon';
import { digitsOf } from './logic';

/** Turns an error into the text to show, and ends the sign-in when it is over. */
export type Fail = (error: unknown) => string;
export type ScreenProps = { active: boolean; fail: Fail };

/** Loads once at the start, then again each time the section is opened. */
export function useLoad<T>(read: () => Promise<T>, active: boolean, fail: Fail) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(true);
  const latest = useRef(0);
  const started = useRef(false);
  const load = useCallback(async () => {
    const turn = ++latest.current;
    setBusy(true);
    setError('');
    try {
      const result = await read();
      // A slower, older answer must not replace a newer one.
      if (turn === latest.current) setData(result);
    } catch (e) {
      if (turn === latest.current) setError(fail(e));
    } finally {
      if (turn === latest.current) setBusy(false);
    }
  }, [read, fail]);
  useEffect(() => {
    if (active || !started.current) void load();
    started.current = true;
  }, [active, load]);
  return { data, setData, error, busy, load };
}

/** The place in the top bar for the open section's own buttons. */
export const BarSlot = createContext<HTMLElement | null>(null);

export function Actions({ active, children }: { active: boolean; children: ReactNode }) {
  const slot = useContext(BarSlot);
  if (!active) return null;
  // Without the bar's place the buttons still show, at the top of the page.
  return slot ? createPortal(children, slot) : <div className="tools end">{children}</div>;
}

/** The heading of a page opened inside a section: a person or a store. */
export function Title({ title, note, children }: { title: string; note: string; children?: ReactNode }) {
  return (
    <header className="title">
      <div>
        <h1 tabIndex={-1}>{title}</h1>
        <p>{note}</p>
      </div>
      {children}
    </header>
  );
}

export const Refresh = ({ busy, onClick }: { busy: boolean; onClick: () => void }) => (
  <button className="soft" disabled={busy} onClick={onClick}>
    <Icon name="refresh" /> <span>تحديث</span>
  </button>
);

export const Problem = ({ text, retry }: { text: string; retry?: () => void }) =>
  text ? (
    <p className="problem" role="alert">
      {text} {retry && <button onClick={retry}>إعادة المحاولة</button>}
    </p>
  ) : null;

export const Empty = ({ icon, title, note, children }: { icon: IconName; title: string; note?: string; children?: ReactNode }) => (
  <div className="card empty">
    <IconBox name={icon} />
    <h2>{title}</h2>
    {note && <p>{note}</p>}
    {children}
  </div>
);

export function Pills<T extends string>({ label, options, value, onChange }: {
  label: string;
  options: [T, string, (number | string)?][];
  value: T;
  onChange: (value: T) => void;
}) {
  return (
    <div className="pills" role="group" aria-label={label}>
      {options.map(([key, text, count]) => (
        <button key={key} aria-pressed={value === key} onClick={() => onChange(key)}>
          {text} {count !== undefined && <span>{count}</span>}
        </button>
      ))}
    </div>
  );
}

/** A short confirmation that leaves by itself. */
export function useNotice() {
  const [text, setText] = useState('');
  useEffect(() => {
    if (!text) return;
    const timer = setTimeout(() => setText(''), 5000);
    return () => clearTimeout(timer);
  }, [text]);
  const notice = (
    <div className="notice" role="status">
      {text && (
        <p>
          <Icon name="done" /> {text}
        </p>
      )}
    </div>
  );
  return [notice, setText] as const;
}

/**
 * The side sheet. `work` runs on submit: a thrown string is shown as it is,
 * any other error is explained by `fail`, and success closes the sheet.
 */
export function Sheet({ icon, title, note, submit, danger, fail, work, onClose, children }: {
  icon: IconName;
  title: string;
  note?: string;
  submit: string;
  danger?: boolean;
  fail: Fail;
  work: () => Promise<void>;
  onClose: (done: boolean) => void;
  children: ReactNode;
}) {
  const dialog = useRef<HTMLDialogElement>(null);
  const done = useRef(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => {
    const element = dialog.current!;
    if (!element.open) element.showModal();
    element.querySelector<HTMLElement>('.fields :is(input, textarea, select)')?.focus();
  }, []);

  /** Lets the sheet slide away before it leaves the page. */
  const close = async () => {
    const element = dialog.current;
    if (!element || element.dataset.closing) return;
    element.dataset.closing = 'true';
    // A paused or hidden page may never finish the animation.
    await Promise.race([
      Promise.allSettled(element.getAnimations({ subtree: true }).map((a) => a.finished)),
      new Promise((after) => setTimeout(after, 450)),
    ]);
    element.close();
  };

  const run = async (event: FormEvent) => {
    event.preventDefault();
    if (busy) return;
    setBusy(true);
    setError('');
    try {
      await work();
      done.current = true;
      void close();
    } catch (e) {
      setError(typeof e === 'string' ? e : fail(e));
      setBusy(false);
    }
  };

  return (
    <dialog
      ref={dialog}
      aria-labelledby="sheet-title"
      onCancel={(e) => {
        e.preventDefault();
        if (!busy) void close();
      }}
      onClose={() => onClose(done.current)}
    >
      <form onSubmit={(e) => void run(e)} noValidate>
        <header>
          <IconBox name={icon} />
          <div>
            <h2 id="sheet-title">{title}</h2>
            {note && <p>{note}</p>}
          </div>
          <button type="button" className="soft square" aria-label="إغلاق" disabled={busy} onClick={() => void close()}>
            <Icon name="close" />
          </button>
        </header>
        <div className="fields">
          {children}
          <Problem text={error} />
        </div>
        <div className="actions">
          <button className={danger ? 'danger' : 'primary'} disabled={busy}>
            {busy ? 'جارٍ التنفيذ…' : submit}
          </button>
          <button type="button" disabled={busy} onClick={() => void close()}>
            إلغاء
          </button>
        </div>
      </form>
    </dialog>
  );
}

/** The authenticator code a sensitive change asks for. Call `confirm` before the change. */
export function useFreshCode() {
  const [code, setCode] = useState('');
  // An accepted code is good for five minutes, so fixing another field does
  // not ask for a new one.
  const verified = useRef(0);
  const confirm = async () => {
    if (Date.now() - verified.current < 4 * 60_000) return;
    if (code.length !== 6) throw 'اكتب الرمز الظاهر الآن في تطبيق المصادقة.';
    await api.confirmCode(code);
    verified.current = Date.now();
  };
  const field = (
    <>
      <label htmlFor="fresh-code">الرمز من تطبيق المصادقة</label>
      <input
        id="fresh-code" className="code" dir="ltr" inputMode="numeric" autoComplete="one-time-code"
        value={code} onChange={(e) => setCode(digitsOf(e.target.value).slice(0, 6))}
      />
    </>
  );
  return [field, confirm] as const;
}

/** Stops a sheet early, before a code is spent on a form that will be refused. */
export function needReason(reason: string) {
  if (reason.trim().length < 3) throw 'اكتب سببًا من 3 أحرف على الأقل.';
}

export function ReasonField({ value, onChange, label = 'السبب (يُحفظ في السجل)', max = 500 }: {
  value: string;
  onChange: (value: string) => void;
  label?: string;
  max?: number;
}) {
  return (
    <>
      <label htmlFor="reason">{label}</label>
      <input id="reason" maxLength={max} value={value} onChange={(e) => onChange(e.target.value)} />
    </>
  );
}
