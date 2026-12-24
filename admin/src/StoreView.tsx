import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react';
import { api, type Dispute, type Entry, type StoreCustomer } from './api';
import { Icon } from './Icon';
import {
  countText, dateText, disputeReasonNames, disputeStatusNames, entryNames, entryText, minutesLeft, moneyText, sideNames,
} from './logic';
import { Empty, needReason, Problem, ReasonField, Sheet, Title, useFreshCode, type Fail } from './ui';

export type OpenStore = { id: string; name: string; caseId?: string; disputeId?: string | null };
type View =
  | { step: 'checking' }
  | { step: 'closed' }
  | { step: 'customers'; list: StoreCustomer[] }
  | { step: 'entries'; customer: StoreCustomer; list: Entry[] }
  | { step: 'dispute'; dispute: Dispute; from: View | null };

/** One store's ledger, read-only, while a time-limited access is open. */
export function StoreView({ store, fail, back }: { store: OpenStore; fail: Fail; back: () => void }) {
  const [view, setView] = useState<View>({ step: 'checking' });
  const [until, setUntil] = useState<string | null>(null);
  const [asking, setAsking] = useState(false);
  const [query, setQuery] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [, tick] = useState(0);

  const show = useCallback(async (read: () => Promise<View>) => {
    setBusy(true);
    setError('');
    try {
      setView(await read());
    } catch (e) {
      if ((e as { message?: string })?.message === 'access_required') setView({ step: 'closed' });
      setError(fail(e));
    } finally {
      setBusy(false);
    }
  }, [fail]);
  const customers = useCallback(
    (text: string) => show(async () => ({ step: 'customers', list: await api.storeCustomers(store.id, text) })),
    [show, store.id],
  );
  const start = useCallback(async () => {
    try {
      const open = (await api.access()).find((a) => a.store_id === store.id);
      setUntil(open?.until ?? null);
      if (!open) {
        setView({ step: 'closed' });
        setAsking(true);
      } else if (store.disputeId) {
        await show(async () => ({ step: 'dispute', dispute: await api.dispute(store.disputeId!), from: null }));
      } else await customers('');
    } catch (e) {
      setView({ step: 'closed' });
      setError(fail(e));
    }
  }, [store, show, customers, fail]);
  // Every read is written in the log, so opening the view reads once only,
  // also under React's development double run.
  const started = useRef(false);
  useEffect(() => {
    if (started.current) return;
    started.current = true;
    void start();
  }, [start]);

  // What was read leaves the screen when the time is over.
  useEffect(() => {
    if (!until) return;
    const timer = setInterval(() => {
      if (Date.parse(until) <= Date.now()) {
        setUntil(null);
        setView({ step: 'closed' });
        setError('انتهت مدة القراءة.');
      } else tick((n) => n + 1);
    }, 10_000);
    return () => clearInterval(timer);
  }, [until]);

  const end = async () => {
    setBusy(true);
    try {
      await api.endAccess(store.id);
      back();
    } catch (e) {
      setError(fail(e));
      setBusy(false);
    }
  };

  return (
    <>
      <button className="quiet back" onClick={back}><Icon name="previous" /> البلاغات</button>
      <Title title={store.name} note="سجل المتجر للقراءة فقط.">
        {until && (
          <div className="tools">
            <span className="tag wait">باقي {minutesLeft(until)} دقيقة</span>
            <button disabled={busy} onClick={() => void end()}>إنهاء القراءة</button>
          </div>
        )}
      </Title>
      <Problem text={error} />
      {view.step === 'checking' && !error && <p role="status">جارٍ التحميل…</p>}
      {view.step === 'closed' && (
        <Empty icon="lock" title="السجل مغلق" note="يُفتح 30 دقيقة بسبب مكتوب، ويصل إشعار إلى صاحب المتجر.">
          <button className="primary" onClick={() => setAsking(true)}>فتح للقراءة</button>
        </Empty>
      )}
      {view.step === 'customers' && (
        <>
          <form className="tools" role="search" onSubmit={(e: FormEvent) => { e.preventDefault(); void customers(query); }}>
            <div className="search">
              <Icon name="search" />
              <input type="search" aria-label="بحث عن عميل" placeholder="اسم العميل" maxLength={80} value={query} onChange={(e) => setQuery(e.target.value)} />
            </div>
            <button disabled={busy}>بحث</button>
          </form>
          {view.list.length === 0 ? <Empty icon="team" title="لا يوجد عملاء بهذا الاسم" /> : (
            <div className="card list">
              <table>
                <thead><tr><th>العميل</th><th>الرصيد</th><th>القيود</th><th><span className="hidden">فتح</span></th></tr></thead>
                <tbody>
                  {view.list.map((c) => (
                    <tr key={c.id}>
                      <td className="person">
                        <span className="box" aria-hidden="true">{c.name.trim().charAt(0)}</span>
                        <div><strong>{c.name}</strong><small>{c.linked ? 'مرتبط بحساب' : 'بلا حساب'}</small></div>
                      </td>
                      <td data-label="الرصيد">
                        {c.balances.map((b) => <span key={b.currency} className="line">{balanceText(b.amount, b.currency)}</span>)}
                        {!c.balances.length && '—'}
                      </td>
                      <td data-label="القيود">{countText(c.balances.reduce((n, b) => n + b.entries, 0), 'قيد', 'قيدان', 'قيود')}</td>
                      <td className="do">
                        <button
                          className="soft" disabled={busy} aria-label={`قيود ${c.name}`}
                          onClick={() => void show(async () => ({ step: 'entries', customer: c, list: await api.customerEntries(c.id) }))}
                        >
                          القيود
                        </button>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {view.list.length === 200 && <p>يظهر أول 200 عميل. ابحث بالاسم للوصول إلى غيرهم.</p>}
        </>
      )}
      {view.step === 'entries' && (
        <>
          <div className="tools">
            <h2>{view.customer.name}</h2>
            <button disabled={busy} onClick={() => void customers(query)}><Icon name="previous" /> كل العملاء</button>
          </div>
          {view.list.length === 0 ? <Empty icon="log" title="لا توجد قيود" /> : (
            <div className="card list">
              <table>
                <thead><tr><th>العملية</th><th>المبلغ</th><th>التاريخ</th><th>سجّلها</th><th>الحالة</th></tr></thead>
                <tbody>
                  {view.list.map((e) => (
                    <tr key={e.id}>
                      <td data-label="العملية"><strong>{entryNames[e.type] ?? e.type}</strong><small>{entryText(e.description)}</small></td>
                      <td data-label="المبلغ">{moneyText(e.amount, e.currency)}<small>{e.direction === 'debit' ? 'على العميل' : 'للعميل'}</small></td>
                      <td data-label="التاريخ" className="date">{dateText(e.occurred_at)}</td>
                      <td data-label="سجّلها">{e.by ?? '—'}</td>
                      <td data-label="الحالة">
                        {e.reversed && <span className="tag wait">معكوس</span>}
                        {e.confirmation === 'confirmed' && <span className="tag good">أكده العميل</span>}
                        {e.dispute_id && (
                          <button
                            className="soft" disabled={busy}
                            onClick={() => void show(async () => ({ step: 'dispute', dispute: await api.dispute(e.dispute_id!), from: view }))}
                          >
                            الاعتراض
                          </button>
                        )}
                        {!e.reversed && e.confirmation !== 'confirmed' && !e.dispute_id && '—'}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
          {view.list.length === 200 && <p>تظهر أحدث 200 عملية.</p>}
        </>
      )}
      {view.step === 'dispute' && (
        <DisputeView
          dispute={view.dispute} busy={busy}
          close={() => (view.from ? setView(view.from) : void customers(''))} closeText={view.from ? 'قيود العميل' : 'كل العملاء'}
        />
      )}
      {asking && (
        <AccessSheet
          store={store} fail={fail}
          onClose={(done) => {
            setAsking(false);
            if (done) void start();
          }}
        />
      )}
    </>
  );
}

const balanceText = (amount: number, currency: string) =>
  amount === 0 ? 'لا رصيد' : `${amount > 0 ? 'عليه' : 'له'} ${moneyText(Math.abs(amount), currency)}`;

function DisputeView({ dispute: d, busy, close, closeText }: { dispute: Dispute; busy: boolean; close: () => void; closeText: string }) {
  return (
    <>
      <div className="tools">
        <h2>اعتراض {d.customer}</h2>
        <button disabled={busy} onClick={close}><Icon name="previous" /> {closeText}</button>
      </div>
      <div className="columns">
        <section className="day">
          <h2>القيد المعترض عليه</h2>
          <dl className="card facts pad">
            <div><dt>العملية</dt><dd>{entryNames[d.entry.type] ?? d.entry.type}</dd></div>
            <div><dt>المبلغ</dt><dd>{moneyText(d.entry.amount, d.entry.currency)}</dd></div>
            <div><dt>الوصف</dt><dd>{entryText(d.entry.description)}</dd></div>
            <div><dt>التاريخ</dt><dd>{dateText(d.entry.occurred_at)}</dd></div>
            <div><dt>سجّلها</dt><dd>{d.entry.by ?? '—'}</dd></div>
            <div><dt>المرفقات</dt><dd>{d.attachments ? `${d.attachments}، لا تُعرض هنا` : 'لا توجد'}</dd></div>
          </dl>
        </section>
        <section className="day">
          <h2>ما قاله الطرفان</h2>
          <ol className="card talk">
            <li>
              <small>العميل، {dateText(d.created_at)}</small>
              <p className="said"><strong>{disputeReasonNames[d.reason] ?? d.reason}</strong>{d.description}</p>
            </li>
            {d.messages.map((m, i) => (
              <li key={i}>
                <small>{sideNames[m.from]}، {dateText(m.at)}</small>
                <p className={`said ${m.from === 'merchant' ? 'answer' : ''}`}>{m.text}</p>
              </li>
            ))}
            {d.resolution_note && (
              <li>
                <small>قرار المتجر، {dateText(d.resolved_at)}</small>
                <p className="said answer"><strong>{disputeStatusNames[d.status] ?? d.status}</strong>{d.resolution_note}</p>
              </li>
            )}
          </ol>
        </section>
      </div>
    </>
  );
}

/** Asked before any ledger is shown. */
function AccessSheet({ store, fail, onClose }: { store: OpenStore; fail: Fail; onClose: (done: boolean) => void }) {
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon="book" title="قراءة سجل متجر" note={store.name} submit="فتح السجل 30 دقيقة" fail={fail} onClose={onClose}
      work={async () => {
        needReason(reason);
        await confirm();
        await api.openAccess(store.id, reason, store.caseId ?? null);
      }}
    >
      <p className="said">للقراءة فقط. يصل إشعار إلى صاحب المتجر الآن، ويُسجَّل كل ما تفتحه.</p>
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}
