import { useCallback, useState } from 'react';
import { api, type Batch, type BatchCode } from './api';
import { Icon } from './Icon';
import { countText, dateText, dayText, endOfDay, numberOf, planNames, soldPlans } from './logic';
import { Empty, Problem, ReasonField, Sheet, Title, useLoad, useNotice, type Fail, type ScreenProps } from './ui';

type Made = { agent: string; codes: string[] };
type Revoking = { batch: Batch; code: BatchCode | null };

export function CodesScreen({ active, fail }: ScreenProps) {
  const { data, error, load } = useLoad(api.batches, active, fail);
  const [adding, setAdding] = useState(false);
  const [made, setMade] = useState<Made | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [revoking, setRevoking] = useState<Revoking | null>(null);
  const [notice, notify] = useNotice();

  return (
    <>
      <Title title="أكواد التفعيل" note="دفعات الأكواد التي يبيعها الوكلاء.">
        <button className="primary" disabled={!!made} onClick={() => setAdding(true)}>
          <Icon name="ticket" /> دفعة جديدة
        </button>
      </Title>
      {made && <NewCodes made={made} onHide={() => setMade(null)} notify={notify} />}
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.length === 0 && <Empty icon="ticket" title="لا توجد دفعات بعد" note="أنشئ أول دفعة وسلّمها لوكيل." />}
      {!!data?.length && (
        <div className="card list">
          <table>
            <thead>
              <tr>
                <th>الوكيل</th><th>الخطة</th><th>المتاح</th><th>المستخدم</th><th>الملغى</th><th>تاريخ الإنشاء</th>
                <th><span className="hidden">إجراء</span></th>
              </tr>
            </thead>
            <tbody>
              {data.map((b) => (
                <tr key={b.id}>
                  <td className="person">
                    <span className="box" aria-hidden="true"><Icon name="ticket" /></span>
                    <div>
                      <strong>{b.agent ?? 'دون وكيل'}</strong>
                      <small>{countText(b.count, 'كود', 'كودان', 'أكواد')}{b.note ? `، ${b.note}` : ''}</small>
                    </div>
                  </td>
                  <td data-label="الخطة">
                    {planNames[b.plan] ?? b.plan}، {countText(b.days, 'يوم', 'يومان', 'أيام')}
                    {b.redeem_before && <small>للاستخدام حتى {dayText(b.redeem_before)}</small>}
                  </td>
                  <td data-label="المتاح">{b.available}</td>
                  <td data-label="المستخدم">{b.redeemed}</td>
                  <td data-label="الملغى">{b.revoked}</td>
                  <td data-label="تاريخ الإنشاء" className="date">{dateText(b.created_at)}</td>
                  <td className="do">
                    <button className="soft" aria-label={`أكواد ${b.agent ?? 'الدفعة'}`} onClick={() => setOpen(b.id)}>الأكواد</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      {(() => {
        const batch = data?.find((b) => b.id === open);
        return batch && !revoking ? (
          <BatchCodes key={batch.id} batch={batch} fail={fail} onHide={() => setOpen(null)} revoke={(code) => setRevoking({ batch, code })} />
        ) : null;
      })()}
      {notice}
      {adding && (
        <NewBatch
          fail={fail} onMade={setMade}
          onClose={(done) => {
            setAdding(false);
            if (done) void load();
          }}
        />
      )}
      {revoking && (
        <RevokeSheet
          {...revoking} fail={fail}
          onClose={(done) => {
            setRevoking(null);
            if (!done) return;
            notify(revoking.code ? 'أُلغي الكود' : 'أُلغيت الأكواد غير المستخدمة');
            void load();
          }}
        />
      )}
    </>
  );
}

function NewBatch({ fail, onMade, onClose }: { fail: Fail; onMade: (made: Made) => void; onClose: (done: boolean) => void }) {
  const [plan, setPlan] = useState<string>(soldPlans[0]);
  const [days, setDays] = useState('30');
  const [count, setCount] = useState('20');
  const [agent, setAgent] = useState('');
  const [note, setNote] = useState('');
  const [before, setBefore] = useState('');
  return (
    <Sheet
      icon="ticket" title="دفعة أكواد جديدة" note="تظهر الأكواد مرة واحدة فقط بعد الإنشاء." submit="إنشاء الأكواد"
      fail={fail} onClose={onClose}
      work={async () => {
        if (agent.trim().length < 2) throw 'اكتب اسم الوكيل.';
        const made = await api.createCodes({
          plan, days: numberOf(days), count: numberOf(count), agent, note, before: before ? endOfDay(before) : null,
        });
        onMade({ agent: agent.trim(), codes: made.codes });
      }}
    >
      <label htmlFor="agent">الوكيل</label>
      <input id="agent" maxLength={120} value={agent} onChange={(e) => setAgent(e.target.value)} />
      <label htmlFor="plan">الخطة</label>
      <select id="plan" value={plan} onChange={(e) => setPlan(e.target.value)}>
        {soldPlans.map((p) => <option key={p} value={p}>{planNames[p]}</option>)}
      </select>
      <div className="pair">
        <div>
          <label htmlFor="days">مدة الكود بالأيام</label>
          <input id="days" dir="ltr" inputMode="numeric" maxLength={4} value={days} onChange={(e) => setDays(e.target.value)} />
        </div>
        <div>
          <label htmlFor="count">عدد الأكواد (حتى 500)</label>
          <input id="count" dir="ltr" inputMode="numeric" maxLength={3} value={count} onChange={(e) => setCount(e.target.value)} />
        </div>
      </div>
      <label htmlFor="before">آخر يوم للاستخدام (اختياري)</label>
      <input id="before" type="date" value={before} onChange={(e) => setBefore(e.target.value)} />
      <label htmlFor="note">ملاحظة (اختياري)</label>
      <input id="note" maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} />
    </Sheet>
  );
}

/** Shown once: the server keeps only a fingerprint of each code. */
function NewCodes({ made, onHide, notify }: { made: Made; onHide: () => void; notify: (text: string) => void }) {
  const [kept, setKept] = useState(false);
  const text = made.codes.join('\r\n');
  const save = () => {
    const url = URL.createObjectURL(new Blob([text], { type: 'text/plain;charset=utf-8' }));
    const link = Object.assign(document.createElement('a'), { href: url, download: `muthbat-codes-${dayStamp()}.txt` });
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 10_000);
    setKept(true);
  };
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(text);
      setKept(true);
      notify('نُسخت الأكواد');
    } catch {
      notify('تعذر النسخ، فنزّل الملف');
    }
  };
  return (
    <section className="card fresh" aria-label="الأكواد الجديدة">
      <h2>أكواد {made.agent}</h2>
      <p>احفظها الآن. لن تظهر مرة أخرى بعد إخفائها أو الخروج من المنصة.</p>
      <ol dir="ltr">{made.codes.map((c) => <li key={c}>{c}</li>)}</ol>
      <footer>
        <button className="primary" onClick={save}><Icon name="download" /> تنزيل ملف</button>
        <button onClick={() => void copy()}><Icon name="copy" /> نسخ الكل</button>
        <button className="quiet" disabled={!kept} onClick={onHide}>حفظتها، أخفِها</button>
      </footer>
    </section>
  );
}
const dayStamp = () => new Date().toISOString().slice(0, 16).replace(/[-:]/g, '').replace('T', '-');

const statusNames = { available: 'متاح', redeemed: 'مستخدم', revoked: 'ملغى' };

function BatchCodes({ batch, fail, revoke, onHide }: {
  batch: Batch;
  fail: Fail;
  revoke: (code: BatchCode | null) => void;
  onHide: () => void;
}) {
  const read = useCallback(() => api.batchCodes(batch.id), [batch.id]);
  const { data, error, load } = useLoad(read, true, fail);
  return (
    <section className="day">
      <h2 ref={(e) => e?.scrollIntoView({ block: 'nearest' })}>أكواد {batch.agent ?? 'الدفعة'}</h2>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data && (
        <div className="card codes">
          <ul>
            {data.map((c) => (
              <li key={c.id}>
                <bdi dir="ltr">…{c.last4}</bdi>
                <span className={`tag ${c.status === 'available' ? 'good' : c.status === 'revoked' ? 'bad' : ''}`}>{statusNames[c.status]}</span>
                {c.status === 'redeemed' && <small>{c.redeemed_by ?? 'حساب محذوف'}، {dateText(c.redeemed_at)}</small>}
                {c.status === 'available' && (
                  <button className="quiet" aria-label={`إلغاء الكود المنتهي بـ ${c.last4}`} onClick={() => revoke(c)}>إلغاء</button>
                )}
              </li>
            ))}
          </ul>
          <footer>
            {batch.available > 0 && <button className="danger" onClick={() => revoke(null)}>إلغاء كل المتاح ({batch.available})</button>}
            <button onClick={onHide}>إخفاء</button>
          </footer>
        </div>
      )}
    </section>
  );
}

function RevokeSheet({ batch, code, fail, onClose }: Revoking & { fail: Fail; onClose: (done: boolean) => void }) {
  const [reason, setReason] = useState('');
  return (
    <Sheet
      icon="close" danger fail={fail} onClose={onClose}
      title={code ? `إلغاء الكود …${code.last4}` : `إلغاء ${countText(batch.available, 'كود', 'كودين', 'أكواد')}`}
      note={`${batch.agent ?? 'دون وكيل'}. لا يمكن التراجع، ولا تتأثر الأكواد المستخدمة.`}
      submit="إلغاء نهائي"
      work={async () => void (await api.revokeCodes(batch.id, code?.id ?? null, reason))}
    >
      <ReasonField value={reason} onChange={setReason} />
    </Sheet>
  );
}
