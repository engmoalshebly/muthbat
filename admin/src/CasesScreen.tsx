import { useCallback, useEffect, useState } from 'react';
import { api, type Case, type CaseRating, type CaseRatings } from './api';
import { Icon, IconBox } from './Icon';
import { caseReasonNames, dateText, disputeStatusNames, minutesLeft, sideNames, waitText } from './logic';
import { StoreView, type OpenStore } from './StoreView';
import { Actions, Empty, needReason, Pills, Problem, ReasonField, Refresh, Sheet, useLoad, useNotice, type Fail, type ScreenProps } from './ui';

export type { OpenStore };

export function CasesScreen({ active, fail, store, openStore, openPerson, changed }: ScreenProps & {
  store: OpenStore | null;
  openStore: (store: OpenStore | null) => void;
  openPerson: (id: string) => void;
  changed: () => void;
}) {
  if (store) {
    return <StoreView key={store.id} store={store} fail={fail} back={() => openStore(null)} />;
  }
  return <Cases active={active} fail={fail} openStore={openStore} openPerson={openPerson} changed={changed} />;
}

function Cases({ active, fail, openStore, openPerson, changed }: ScreenProps & {
  openStore: (store: OpenStore) => void;
  openPerson: (id: string) => void;
  changed: () => void;
}) {
  const [view, setView] = useState<'open' | 'closed'>('open');
  const read = useCallback(() => api.cases(view === 'closed'), [view]);
  const { data, setData, error, busy, load } = useLoad(read, active, fail);
  const access = useLoad(api.access, active, fail);
  const [closing, setClosing] = useState<Case | null>(null);
  const [rated, setRated] = useState<Case | null>(null);
  const [notice, notify] = useNotice();

  return (
    <>
      <Actions active={active}>
        <Refresh busy={busy} onClick={() => { void load(); void access.load(); }} />
      </Actions>
      <Pills
        label="حالة البلاغات" value={view} options={[['open', 'مفتوحة'], ['closed', 'منتهية']]}
        onChange={(v) => {
          if (v !== view) setData(null);
          setView(v);
        }}
      />
      <p className="card remark">
        <IconBox name="shield" />
        إدارة المنصة تراجع السجل التقني، ولا تصدر حكمًا قانونيًا بشأن الدين، ولا تعدّل أي قيد.
      </p>
      {!!access.data?.length && (
        <section className="day">
          <h2>متاجر مفتوحة لك للقراءة</h2>
          <ul className="card rows">
            {access.data.map((a) => (
              <li key={a.store_id}>
                <div><strong>{a.store_name}</strong><span>{a.reason}</span></div>
                <span>باقي {minutesLeft(a.until)} دقيقة</span>
                <button className="soft" onClick={() => openStore({ id: a.store_id, name: a.store_name })}>متابعة القراءة</button>
              </li>
            ))}
          </ul>
        </section>
      )}
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.length === 0 && <Empty icon="flag" title={view === 'open' ? 'لا توجد بلاغات مفتوحة' : 'لا توجد بلاغات منتهية'} />}
      <div className="requests">
        {data?.map((c) => (
          <article key={c.id} className="card request">
            <header>
              <IconBox name={c.kind === 'escalation' ? 'alert' : 'flag'} tone={view === 'open' ? 'warning' : 'muted'} />
              <div>
                <strong>{titleOf(c)}</strong>
                <small>من {sideNames[c.opener_workspace]}</small>
              </div>
              {c.dispute_status && <span className="tag">{disputeStatusNames[c.dispute_status] ?? c.dispute_status}</span>}
            </header>
            <p className="said">{c.message || 'حُذف النص مع حذف الحساب.'}</p>
            <dl className="facts">
              <div>
                <dt>مقدّم الطلب</dt>
                <dd><button className="name" onClick={() => openPerson(c.opener_id)}>{c.opener_name ?? 'مستخدم بلا اسم'}</button></dd>
              </div>
              <div>
                <dt>{c.reported_id ? 'المُبلَّغ عنه' : 'المتجر'}</dt>
                <dd>
                  <button className="name" onClick={() => openPerson(c.reported_id ?? c.store_owner_id)}>
                    {c.reported_id ? (c.reported_name ?? 'مستخدم بلا اسم') : c.store_name}
                  </button>
                </dd>
              </div>
            </dl>
            {c.outcome && <p className="said answer">{c.outcome}</p>}
            <footer>
              <time dateTime={c.created_at}>
                {view === 'open' ? waitText(c.created_at) : `${dateText(c.handled_at)}${c.handled_by ? `، ${c.handled_by}` : ''}`}
              </time>
              {view === 'open' && (
                <>
                  {c.kind === 'rating' ? (
                    <button aria-expanded={rated?.id === c.id} onClick={() => setRated(rated?.id === c.id ? null : c)}>
                      <Icon name="show" /> {rated?.id === c.id ? 'إخفاء التقييمات' : 'عرض التقييمات'}
                    </button>
                  ) : (
                    <button onClick={() => openStore({ id: c.store_id, name: c.store_name, caseId: c.id, disputeId: c.dispute_id })}>
                      <Icon name="book" /> {c.dispute_id ? 'قراءة الاعتراض' : 'قراءة السجل'}
                    </button>
                  )}
                  <button className="soft" onClick={() => setClosing(c)}><Icon name="reply" /> إنهاء المراجعة</button>
                </>
              )}
            </footer>
            {view === 'open' && rated?.id === c.id && <Ratings item={c} fail={fail} notify={notify} openPerson={openPerson} />}
          </article>
        ))}
      </div>
      {notice}
      {closing && (
        <CloseSheet
          item={closing} fail={fail}
          onClose={(done) => {
            setClosing(null);
            if (!done) return;
            notify(closing.kind === 'escalation' ? 'أُرسلت النتيجة إلى الطرفين' : 'أُرسل الرد إلى مقدّم البلاغ');
            void load();
            changed();
          }}
        />
      )}
    </>
  );
}

const titleOf = (c: Case) =>
  c.kind === 'escalation' ? 'تصعيد اعتراض'
    : c.kind === 'rating' ? 'اعتراض على متوسط التقييم'
      : `بلاغ: ${caseReasonNames[c.reason ?? ''] ?? c.reason}`;

/** The single ratings behind a store's average. Each opening is recorded. */
function Ratings({ item, fail, notify, openPerson }: {
  item: Case; fail: Fail; notify: (text: string) => void; openPerson: (id: string) => void;
}) {
  const [data, setData] = useState<CaseRatings | null>(null);
  const [error, setError] = useState('');
  const [changing, setChanging] = useState<CaseRating | null>(null);
  const load = useCallback(async () => {
    setError('');
    try {
      setData(await api.caseRatings(item.id));
    } catch (e) {
      setError(fail(e));
    }
  }, [item.id, fail]);
  useEffect(() => void load(), [load]);

  return (
    <div>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data && (
        <>
          <p className="hint plain">
            {data.current
              ? `المتوسط الظاهر: ${data.current.average.toFixed(1)} من 5، وعدد المقيّمين ${data.current.count}.`
              : 'لا يظهر متوسط الآن: أقل من 3 تقييمات محسوبة.'}
            {' '}سُجّل اطلاعك. لا تذكر للمتجر من قيّمه.
          </p>
          <ul className="rows">
            {data.ratings.map((r) => (
              <li key={r.id}>
                <div>
                  <button className="name" onClick={() => openPerson(r.customer_id)}>{r.customer ?? 'مستخدم بلا اسم'}</button>
                  <span>
                    دقة الحساب {r.accuracy}، حسن التعامل {r.conduct}
                    {r.dispute_response !== null && `، الرد على الاعتراضات ${r.dispute_response}`}
                  </span>
                  <br />
                  <span>{dateText(r.updated_at)}، عدد العمليات {r.entries}</span>
                </div>
                {r.excluded_at && <span className="tag">مستبعد</span>}
                <button className="soft" onClick={() => setChanging(r)}>{r.excluded_at ? 'إعادة' : 'استبعاد'}</button>
              </li>
            ))}
          </ul>
        </>
      )}
      {changing && (
        <ExcludeSheet
          item={item} rating={changing} fail={fail}
          onClose={(done) => {
            setChanging(null);
            if (!done) return;
            notify(changing.excluded_at ? 'أُعيد التقييم إلى المتوسط' : 'استُبعد التقييم من المتوسط');
            void load();
          }}
        />
      )}
    </div>
  );
}

function ExcludeSheet({ item, rating, fail, onClose }: {
  item: Case; rating: CaseRating; fail: Fail; onClose: (done: boolean) => void;
}) {
  const [reason, setReason] = useState('');
  const back = !!rating.excluded_at;
  return (
    <Sheet
      icon="flag" title={back ? 'إعادة التقييم إلى المتوسط' : 'استبعاد التقييم من المتوسط'} note={item.store_name}
      submit={back ? 'إعادة' : 'استبعاد'} danger={!back} fail={fail} onClose={onClose}
      work={async () => {
        needReason(reason);
        await api.excludeRating(item.id, rating.id, !back, reason);
      }}
    >
      <ReasonField value={reason} onChange={setReason} />
      <p className="hint plain">تبقى النجوم كما كتبها صاحبها. لا تكتب اسمه في السبب.</p>
    </Sheet>
  );
}

function CloseSheet({ item, fail, onClose }: { item: Case; fail: Fail; onClose: (done: boolean) => void }) {
  const [text, setText] = useState('');
  const both = item.kind === 'escalation';
  return (
    <Sheet
      icon="reply" title={both ? 'نتيجة مراجعة الاعتراض' : item.kind === 'rating' ? 'الرد على الاعتراض' : 'الرد على البلاغ'} note={item.store_name}
      submit={both ? 'إرسال النتيجة' : 'إرسال الرد'} fail={fail} onClose={onClose}
      work={() => {
        if (text.trim().length < 5) throw 'اكتب النتيجة أولًا.';
        return api.closeCase(item.id, text);
      }}
    >
      <p className="said">{item.message}</p>
      <label htmlFor="outcome">{both ? 'النتيجة (يقرؤها العميل والمتجر)' : 'الرد (يقرؤه مقدّم البلاغ)'}</label>
      <textarea id="outcome" rows={6} maxLength={1000} value={text} onChange={(e) => setText(e.target.value)} />
      <p className="hint plain">
        {both
          ? 'اكتب ما يظهر في السجل فقط: من سجّل القيد، ومتى، وما تبادله الطرفان. لا تحكم بصحة الدين.'
          : item.kind === 'rating' ? 'اذكر هل تغيّر المتوسط، ولا تذكر من قيّم المتجر أو ما كتبه.'
          : 'لا تذكر ما اتخذته بحق الطرف الآخر. إن لزم إيقاف، فمن صفحة المستخدم.'}
      </p>
    </Sheet>
  );
}
