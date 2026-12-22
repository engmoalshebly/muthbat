import { useCallback, useRef, useState } from 'react';
import { api, type Payment, type Wallet } from './api';
import { IconBox } from './Icon';
import {
  amountCheck, currencyNames, dateText, moneyText, numberOf, periodNames, planNames, waitText, type Role,
} from './logic';
import {
  Actions, Empty, needReason, Pills, Problem, ReasonField, Refresh, Sheet, useFreshCode, useLoad, useNotice, type Fail, type ScreenProps,
} from './ui';

type View = 'pending' | 'reviewed' | 'wallets';

export function PaymentsScreen({ active, fail, role, openPerson, changed }: ScreenProps & {
  role: Role;
  openPerson: (id: string) => void;
  changed: () => void;
}) {
  const [view, setView] = useState<View>('pending');
  const [notice, notify] = useNotice();
  return (
    <>
      <Pills
        label="عرض المدفوعات" value={view} onChange={setView}
        options={[['pending', 'بانتظار المراجعة'], ['reviewed', 'تمت مراجعتها'], ['wallets', 'المحافظ']]}
      />
      {view === 'pending' && <Pending active={active} fail={fail} openPerson={openPerson} changed={changed} notify={notify} />}
      {view === 'reviewed' && <Reviewed active={active} fail={fail} openPerson={openPerson} />}
      {view === 'wallets' && <Wallets active={active} fail={fail} canEdit={role === 'owner'} notify={notify} changed={changed} />}
      {notice}
    </>
  );
}

const readPending = () => api.payments(true, null);

function Pending({ active, fail, openPerson, changed, notify }: ScreenProps & {
  openPerson: (id: string) => void;
  changed: () => void;
  notify: (text: string) => void;
}) {
  const { data, error, busy, load } = useLoad(readPending, active, fail);
  const [review, setReview] = useState<{ payment: Payment; approve: boolean } | null>(null);
  // The rate typed for one transfer is offered for the next one.
  const rates = useRef<Record<string, string>>({});
  return (
    <>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.length === 0 && (
        <Empty icon="card" title="لا توجد تحويلات بانتظار المراجعة" note="تظهر هنا تحويلات التجار لتجديد اشتراكاتهم." />
      )}
      {!!data?.length && (
        <p className="card remark">
          <IconBox name="shield" />
          <span>طابق المبلغ ورقم العملية مع كشف المحفظة قبل الموافقة.</span>
        </p>
      )}
      <div className="requests">
        {data?.map((p) => (
          <article key={p.id} className="card request">
            <header>
              <span className="box" aria-hidden="true">{(p.name ?? '؟').trim().charAt(0)}</span>
              <div>
                <button className="name" onClick={() => openPerson(p.user_id)}>{p.name ?? 'مستخدم بلا اسم'}</button>
                <bdi dir="ltr">{p.phone ? `+${p.phone}` : ''}</bdi>
              </div>
              <span className="tag">{planNames[p.plan] ?? p.plan}، {periodNames[p.period]}</span>
            </header>
            <dl className="facts">
              <div className="big">
                <dt>المبلغ المحوّل</dt>
                <dd>{moneyText(p.amount, p.currency)}</dd>
              </div>
              <div className="big">
                <dt>سعر الخطة</dt>
                <dd>{p.expected_usd === null ? '—' : moneyText(p.expected_usd, 'USD')}</dd>
              </div>
              <div>
                <dt>المحفظة</dt>
                <dd>{p.method}</dd>
              </div>
              <div>
                <dt>رقم العملية</dt>
                <dd><bdi dir="ltr">{p.reference}</bdi></dd>
              </div>
              <div>
                <dt>خطته الآن</dt>
                <dd>{p.current_plan ? planNames[p.current_plan] ?? p.current_plan : '—'}</dd>
              </div>
              <div>
                <dt>طلباته السابقة</dt>
                <dd>{p.approved_before} مقبولة، {p.rejected_before} مرفوضة</dd>
              </div>
            </dl>
            {p.payer_note && <p className="said">{p.payer_note}</p>}
            <footer>
              <time dateTime={p.created_at}>{waitText(p.created_at)}</time>
              <button onClick={() => setReview({ payment: p, approve: false })}>رفض</button>
              <button className="primary" onClick={() => setReview({ payment: p, approve: true })}>موافقة</button>
            </footer>
          </article>
        ))}
      </div>
      {review && (
        <ReviewSheet
          {...review} fail={fail} rates={rates.current}
          onClose={(done) => {
            setReview(null);
            // Someone else may have reviewed it meanwhile.
            void load();
            if (!done) return;
            notify(review.approve ? 'فُعّل الاشتراك، وسيصل إشعار إلى التاجر' : 'رُفض الطلب، وسيصل السبب إلى التاجر');
            changed();
          }}
        />
      )}
    </>
  );
}

function ReviewSheet({ payment: p, approve, rates, fail, onClose }: {
  payment: Payment;
  approve: boolean;
  rates: Record<string, string>;
  fail: Fail;
  onClose: (done: boolean) => void;
}) {
  const [rate, setRate] = useState(rates[p.currency] ?? '');
  const [note, setNote] = useState('');
  const check = amountCheck(p.amount, p.currency, numberOf(rate), p.expected_usd);
  return (
    <Sheet
      icon={approve ? 'done' : 'close'} title={approve ? 'الموافقة على التحويل' : 'رفض التحويل'} note={p.name ?? undefined}
      submit={approve ? 'موافقة وتفعيل' : 'رفض الطلب'} danger={!approve} fail={fail} onClose={onClose}
      work={async () => {
        await api.reviewPayment(p.id, approve, approve ? numberOf(rate) : null, note);
        if (rate) rates[p.currency] = rate;
      }}
    >
      <dl className="facts">
        <div className="big">
          <dt>المبلغ المحوّل</dt>
          <dd>{moneyText(p.amount, p.currency)}</dd>
        </div>
        <div className="big">
          <dt>رقم العملية في {p.method}</dt>
          <dd><bdi dir="ltr">{p.reference}</bdi></dd>
        </div>
      </dl>
      {approve ? (
        <>
          {p.currency !== 'USD' && (
            <>
              <label htmlFor="rate">سعر الدولار اليوم ({currencyNames[p.currency] ?? p.currency})</label>
              <input id="rate" dir="ltr" inputMode="decimal" maxLength={12} value={rate} onChange={(e) => setRate(e.target.value)} />
            </>
          )}
          {check && (
            <p className={`tag ${check.short ? 'wait' : 'good'}`} role="status">
              المبلغ يساوي {moneyText(check.usd, 'USD')}
              {p.expected_usd !== null && ` والسعر ${moneyText(p.expected_usd, 'USD')}`}
              {check.short && '. ناقص، فاكتب سبب القبول'}
            </p>
          )}
          <ReasonField value={note} onChange={setNote} label="ملاحظة للسجل (مطلوبة إن كان المبلغ ناقصًا)" />
        </>
      ) : (
        <ReasonField value={note} onChange={setNote} label="سبب الرفض (يظهر للتاجر)" max={300} />
      )}
    </Sheet>
  );
}

function Reviewed({ active, fail, openPerson }: ScreenProps & { openPerson: (id: string) => void }) {
  const [more, setMore] = useState(false);
  const read = useCallback(async () => {
    const page = await api.payments(false, null);
    setMore(page.length === 50);
    return page;
  }, []);
  const { data, setData, error, busy, load } = useLoad(read, active, fail);
  const [older, setOlder] = useState({ busy: false, error: '' });
  const showOlder = async () => {
    setOlder({ busy: true, error: '' });
    try {
      const page = await api.payments(false, data![data!.length - 1].reviewed_at);
      setData([...data!, ...page]);
      setMore(page.length === 50);
      setOlder({ busy: false, error: '' });
    } catch (e) {
      setOlder({ busy: false, error: fail(e) });
    }
  };
  return (
    <>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.length === 0 && <Empty icon="card" title="لم يُراجَع أي تحويل بعد" />}
      {!!data?.length && (
        <div className="card list">
          <table>
            <thead>
              <tr>
                <th>التاجر</th><th>الخطة</th><th>المبلغ</th><th>رقم العملية</th><th>النتيجة</th><th>المراجع</th>
              </tr>
            </thead>
            <tbody>
              {data.map((p) => (
                <tr key={p.id}>
                  <td className="person">
                    <span className="box" aria-hidden="true">{(p.name ?? '؟').trim().charAt(0)}</span>
                    <div>
                      <button className="name" onClick={() => openPerson(p.user_id)}>{p.name ?? 'مستخدم بلا اسم'}</button>
                      <bdi dir="ltr">{p.phone ? `+${p.phone}` : ''}</bdi>
                    </div>
                  </td>
                  <td data-label="الخطة">{planNames[p.plan] ?? p.plan}، {periodNames[p.period]}</td>
                  <td data-label="المبلغ">{moneyText(p.amount, p.currency)}</td>
                  <td data-label="رقم العملية"><bdi dir="ltr">{p.reference}</bdi><small>{p.method}</small></td>
                  <td data-label="النتيجة">
                    <span className={`tag ${p.status === 'approved' ? 'good' : 'bad'}`}>
                      {p.status === 'approved' ? 'مقبول' : 'مرفوض'}
                    </span>
                    {p.review_note && <small>{p.review_note}</small>}
                  </td>
                  <td data-label="المراجع">{p.reviewer ?? '—'}<small>{dateText(p.reviewed_at)}</small></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <Problem text={older.error} />
      {more && (
        <button className="older" disabled={older.busy} onClick={() => void showOlder()}>
          {older.busy ? 'جارٍ التحميل…' : 'عرض الأقدم'}
        </button>
      )}
    </>
  );
}

function Wallets({ active, fail, canEdit, notify, changed }: ScreenProps & {
  canEdit: boolean;
  notify: (text: string) => void;
  changed: () => void;
}) {
  const { data, error, busy, load } = useLoad(api.wallets, active, fail);
  const [editing, setEditing] = useState<Wallet | null>(null);
  return (
    <>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      <div className="requests">
        {data?.map((w) => (
          <article key={w.code} className="card request">
            <header>
              <IconBox name="finance" tone={w.active ? '' : 'muted'} />
              <div><strong>{w.name}</strong></div>
              <span className={`tag ${w.active ? 'good' : 'wait'}`}>{w.active ? 'تظهر للتجار' : 'متوقفة'}</span>
            </header>
            <dl className="facts">
              <div><dt>اسم الحساب</dt><dd>{w.account_name ?? '—'}</dd></div>
              <div><dt>الرقم</dt><dd><bdi dir="ltr">{w.account_number ?? '—'}</bdi></dd></div>
            </dl>
            {w.instructions && <p className="said">{w.instructions}</p>}
            {canEdit && (
              <footer>
                <span />
                <button className="soft" aria-label={`تعديل ${w.name}`} onClick={() => setEditing(w)}>تعديل</button>
              </footer>
            )}
          </article>
        ))}
      </div>
      {editing && (
        <WalletSheet
          wallet={editing} fail={fail}
          onClose={(done) => {
            setEditing(null);
            if (!done) return;
            notify(`حُفظت محفظة ${editing.name}`);
            void load();
            changed();
          }}
        />
      )}
    </>
  );
}

function WalletSheet({ wallet, fail, onClose }: { wallet: Wallet; fail: Fail; onClose: (done: boolean) => void }) {
  const [name, setName] = useState(wallet.account_name ?? '');
  const [number, setNumber] = useState(wallet.account_number ?? '');
  const [instructions, setInstructions] = useState(wallet.instructions ?? '');
  const [on, setOn] = useState(wallet.active);
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon="finance" title={`محفظة ${wallet.name}`} note="إلى هذا الرقم يحوّل التجار، فراجعه رقمًا رقمًا."
      submit="حفظ المحفظة" fail={fail} onClose={onClose}
      work={async () => {
        if (on && (!name.trim() || !number.trim())) throw 'اكتب اسم الحساب ورقمه قبل التفعيل.';
        needReason(reason);
        await confirm();
        await api.setWallet({ code: wallet.code, name, number, instructions, active: on, reason });
      }}
    >
      <label htmlFor="wallet-name">اسم صاحب الحساب كما يظهر في المحفظة</label>
      <input id="wallet-name" maxLength={120} value={name} onChange={(e) => setName(e.target.value)} />
      <label htmlFor="wallet-number">رقم المحفظة أو الحساب</label>
      <input id="wallet-number" dir="ltr" maxLength={60} value={number} onChange={(e) => setNumber(e.target.value)} />
      <label htmlFor="wallet-note">تعليمات للتاجر (اختياري)</label>
      <textarea id="wallet-note" rows={2} maxLength={500} value={instructions} onChange={(e) => setInstructions(e.target.value)} />
      <label className="check">
        <span>
          <strong>تظهر للتجار</strong>
          يرونها في شاشة «خطتي» عند الدفع.
        </span>
        <input type="checkbox" role="switch" checked={on} onChange={(e) => setOn(e.target.checked)} />
      </label>
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}
