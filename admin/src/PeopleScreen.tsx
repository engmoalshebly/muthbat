import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react';
import { api, type Found, type Listed, type PeopleSort, type Person as PersonData } from './api';
import type { OpenStore } from './CasesScreen';
import { Icon, IconBox } from './Icon';
import {
  countText, dateText, dayText, endOfDay, eventNames, inputDay, planNames, soldPlans, storeStatusNames, type Role,
} from './logic';
import {
  Actions, Empty, needReason, Problem, ReasonField, Refresh, Sheet, Title, useFreshCode, useLoad, useNotice, type Fail, type ScreenProps,
} from './ui';

export function PeopleScreen({ active, fail, role, person, openPerson, openStore }: ScreenProps & {
  role: Role;
  person: string | null;
  openPerson: (id: string | null) => void;
  openStore: (store: OpenStore) => void;
}) {
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<Found[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  // Kept here so that coming back from a person returns to the same page.
  const [at, setAt] = useState<Place>({ sort: 'newest', page: 1 });
  const suspended = useLoad(api.suspended, active && !person, fail);

  const search = async (event: FormEvent) => {
    event.preventDefault();
    if (busy) return;
    if (query.trim().length < 2) return setError('اكتب حرفين على الأقل، أو 6 أرقام من الهاتف.');
    setBusy(true);
    setError('');
    try {
      setFound(await api.search(query));
    } catch (e) {
      setError(fail(e));
    } finally {
      setBusy(false);
    }
  };

  if (person) return <Person key={person} id={person} active={active} fail={fail} role={role} back={() => openPerson(null)} openStore={openStore} />;
  return (
    <>
      <form className="tools start" onSubmit={(e) => void search(e)} role="search">
        <div className="search">
          <Icon name="search" />
          <input
            type="search" aria-label="بحث" placeholder="الاسم أو اسم المتجر أو 6 أرقام من الهاتف" maxLength={80}
            value={query} onChange={(e) => setQuery(e.target.value)}
          />
        </div>
        <button className="primary" disabled={busy}>{busy ? 'جارٍ البحث…' : 'بحث'}</button>
        {found && (
          <button
            type="button"
            onClick={() => {
              setFound(null);
              setQuery('');
            }}
          >
            إلغاء البحث
          </button>
        )}
      </form>
      <small>فتح صفحة أي مستخدم يُسجَّل في سجل الإجراءات.</small>
      <Problem text={error} />
      {!found && !error && role !== 'owner' && <Empty icon="search" title="ابدأ بالبحث" note="تظهر الأرقام مخفية جزئيًا في النتائج." />}
      {found?.length === 0 && <Empty icon="search" title="لا توجد نتيجة" note="جرّب جزءًا من الاسم أو رقم الهاتف كاملًا." />}
      {!!found?.length && <PeopleTable rows={found} open={openPerson} />}
      {!found && !!suspended.data?.length && (
        <section className="day">
          <h2>موقوفون الآن</h2>
          <ul className="card rows">
            {suspended.data.map((s) => (
              <li key={`${s.person_id}${s.store ?? ''}`}>
                <IconBox name="stop" tone="warning" />
                <div>
                  <strong>{s.store ? `متجر ${s.store}` : `حساب ${s.name ?? 'مستخدم بلا اسم'}`}</strong>
                  <span>{s.reason ?? 'أُوقف من خارج المنصة'}</span>
                </div>
                <span>{s.since ? `منذ ${dayText(s.since)}` : ''}</span>
                <button className="soft" aria-label={`فتح ${s.store ?? s.name ?? 'المستخدم'}`} onClick={() => openPerson(s.person_id)}>فتح</button>
              </li>
            ))}
          </ul>
        </section>
      )}
      {role === 'owner' && <Everyone at={at} setAt={setAt} hidden={!!found} active={active && !found} fail={fail} open={openPerson} />}
      {found?.length === 30 && <p>تظهر أول 30 نتيجة. اكتب اسمًا أدق لتضييق البحث.</p>}
    </>
  );
}

const kindNames = { merchant: 'تاجر', worker: 'يعمل في متجر', customer: 'عميل' };
const sorts: [PeopleSort, string][] = [
  ['newest', 'الأحدث تسجيلًا'], ['oldest', 'الأقدم تسجيلًا'], ['seen', 'آخر دخول'], ['name', 'الاسم'],
];

type Place = { sort: PeopleSort; page: number };

/** Everyone who uses the app, a page at a time. The server gives it to the owner only. */
function Everyone({ at, setAt, hidden, active, fail, open }: ScreenProps & {
  at: Place;
  setAt: (at: Place) => void;
  hidden: boolean;
  open: (id: string) => void;
}) {
  const read = useCallback(() => api.people(at.sort, at.page), [at]);
  const { data, error, busy, load } = useLoad(read, active, fail);
  const heading = useRef<HTMLHeadingElement>(null);
  const pages = data ? Math.max(1, Math.ceil(data.total / data.size)) : 1;
  const turn = (page: number) => {
    setAt({ ...at, page });
    heading.current?.scrollIntoView({ block: 'nearest' });
  };
  return (
    <section className="day everyone" hidden={hidden} aria-busy={busy}>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <div className="tools">
        <h2 ref={heading}>كل المستخدمين {data && <span>{data.total.toLocaleString('en-US')}</span>}</h2>
        <label>
          الترتيب
          <select value={at.sort} onChange={(e) => setAt({ sort: e.target.value as PeopleSort, page: 1 })}>
            {sorts.map(([key, name]) => <option key={key} value={key}>{name}</option>)}
          </select>
        </label>
      </div>
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.total === 0 && <Empty icon="team" title="لا يوجد مستخدمون بعد" />}
      {!!data?.rows.length && <PeopleTable rows={data.rows} open={open} />}
      {data && (pages > 1 || at.page > 1) && (
        <div className="pager" role="navigation" aria-label="صفحات المستخدمين">
          <button disabled={busy || at.page <= 1} onClick={() => turn(Math.min(at.page - 1, pages))}><Icon name="previous" /> السابق</button>
          <span role="status">صفحة {at.page.toLocaleString('en-US')} من {pages.toLocaleString('en-US')}</span>
          <button disabled={busy || at.page >= pages} onClick={() => turn(at.page + 1)}>التالي <Icon name="next" /></button>
        </div>
      )}
    </section>
  );
}

const isListed = (row: Found | Listed): row is Listed => 'kind' in row;

function PeopleTable({ rows, open }: { rows: (Found | Listed)[]; open: (id: string) => void }) {
  const listed = rows.some(isListed);
  return (
    <div className="card list">
      <table>
        <thead>
          <tr>
            <th>المستخدم</th>{listed && <th>النوع</th>}<th>المتاجر</th><th>الخطة</th>{listed && <th>تاريخ التسجيل</th>}<th>آخر دخول</th>
            <th><span className="hidden">إجراء</span></th>
          </tr>
        </thead>
        <tbody>
          {rows.map((f) => (
            <tr key={f.id}>
              <td className="person">
                <span className="box" aria-hidden="true">{(f.name ?? '؟').trim().charAt(0)}</span>
                <div>
                  <strong>{f.name ?? 'مستخدم بلا اسم'}</strong>{' '}
                  {isListed(f) && f.suspended && <span className="tag bad">موقوف</span>}
                  <bdi dir="ltr">{f.phone ? `+${f.phone}` : ''}</bdi>
                </div>
              </td>
              {isListed(f) && <td data-label="النوع">{kindNames[f.kind]}</td>}
              <td data-label="المتاجر">{f.stores.join('، ') || '—'}</td>
              <td data-label="الخطة">{planNames[f.plan] ?? f.plan}</td>
              {isListed(f) && <td data-label="تاريخ التسجيل" className="date">{dayText(f.created_at)}</td>}
              <td data-label="آخر دخول" className="date">{dateText(f.last_sign_in_at)}</td>
              <td className="do">
                <button className="soft" aria-label={`فتح ${f.name ?? 'المستخدم'}`} onClick={() => open(f.id)}>فتح</button>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

type StoreData = PersonData['stores'][number];

function Person({ id, active, fail, role, back, openStore }: ScreenProps & {
  id: string;
  role: Role;
  back: () => void;
  openStore: (store: OpenStore) => void;
}) {
  const read = useCallback(() => api.person(id), [id]);
  const { data: p, error, busy, load } = useLoad(read, active, fail);
  const [sheet, setSheet] = useState<'grant' | 'sign-out' | 'person' | StoreData | null>(null);
  const [notice, notify] = useNotice();
  const loaded = !!p;
  useEffect(() => {
    if (loaded) document.querySelector<HTMLElement>('.page:not([hidden]) h1')?.focus();
  }, [loaded]);

  const name = p?.name ?? 'مستخدم بلا اسم';
  return (
    <>
      <button className="quiet back" onClick={back}><Icon name="previous" /> المستخدمون</button>
      <Problem text={error} retry={() => void load()} />
      {!p && !error && <p role="status">جارٍ التحميل…</p>}
      {p && (
        <>
          <Title title={name} note={`مسجّل منذ ${dayText(p.created_at)}`}>
            <Refresh busy={busy} onClick={() => void load()} />
          </Title>
          <section className="green hero" aria-label="الملخص">
            <div className="hero-main">
              <IconBox name="phone" />
              <span>رقم الهاتف</span>
              <strong><bdi dir="ltr">+{p.phone}</bdi></strong>
            </div>
            <dl>
              <div><dt>الخطة</dt><dd>{planNames[p.plan] ?? p.plan}</dd></div>
              <div><dt>تنتهي</dt><dd>{p.until ? dayText(p.until) : 'دون تاريخ'}</dd></div>
              <div><dt>آخر دخول</dt><dd>{p.last_sign_in_at ? dayText(p.last_sign_in_at) : '—'}</dd></div>
            </dl>
          </section>
          <div className="tools start">
            {role !== 'support' && (
              <button className="primary" onClick={() => setSheet('grant')}><Icon name="owner" /> تعديل الاشتراك</button>
            )}
            {role !== 'finance' && (
              <button disabled={p.sessions === 0} onClick={() => setSheet('sign-out')}>
                <Icon name="leave" /> تسجيل خروجه من كل الأجهزة
              </button>
            )}
            {role === 'owner' && (
              <button className={p.suspension ? '' : 'danger'} onClick={() => setSheet('person')}>
                <Icon name={p.suspension ? 'done' : 'stop'} /> {p.suspension ? 'رفع إيقاف الحساب' : 'إيقاف الحساب'}
              </button>
            )}
          </div>
          {p.suspension && (
            <p className="card remark">
              <IconBox name="stop" tone="warning" />
              <span>
                <strong>هذا الحساب موقوف{p.suspension.since ? ` منذ ${dayText(p.suspension.since)}` : ''}.</strong>{' '}
                {p.suspension.reason && `السبب: ${p.suspension.reason}`}
              </span>
            </p>
          )}
          <div className="columns">
            <Group title="المتاجر" empty="لا يملك متجرًا">
              {p.stores.map((s) => (
                <li key={s.id}>
                  <div>
                    <strong>{s.name}</strong>
                    <span>{[s.city, `منذ ${dayText(s.created_at)}`].filter(Boolean).join('، ')}</span>
                  </div>
                  <span>{countText(s.customers, 'عميل', 'عميلان', 'عملاء')}، {countText(s.entries, 'قيد', 'قيدان', 'قيود')}</span>
                  {s.status !== 'active' && <span className="tag wait">{storeStatusNames[s.status] ?? s.status}</span>}
                  {s.suspension && <span className="tag bad">موقوف: {s.suspension.reason}</span>}
                  {role !== 'finance' && (
                    <button aria-label={`قراءة سجل ${s.name}`} onClick={() => openStore({ id: s.id, name: s.name })}>قراءة السجل</button>
                  )}
                  {role === 'owner' && s.status === 'active' && (
                    <button className={s.suspension ? '' : 'danger'} aria-label={`${s.suspension ? 'رفع إيقاف' : 'إيقاف'} ${s.name}`} onClick={() => setSheet(s)}>
                      {s.suspension ? 'رفع الإيقاف' : 'إيقاف'}
                    </button>
                  )}
                </li>
              ))}
              {p.works_in.map((s, i) => <li key={`w${i}`}><div><strong>{s}</strong><span>يعمل فيه</span></div></li>)}
            </Group>
            <Group title="الأجهزة" empty="لا توجد أجهزة مسجّلة">
              {p.devices.map((d, i) => (
                <li key={i}>
                  <div>
                    <strong>{d.name ?? 'جهاز'}</strong>
                    <span>{d.platform}</span>
                  </div>
                  <span>{dateText(d.last_seen_at)}</span>
                </li>
              ))}
            </Group>
            <Group title="سجل الاشتراك" empty="لا توجد تغييرات">
              {p.history.map((h, i) => (
                <li key={i}>
                  <div>
                    <strong>{eventNames[h.event] ?? h.event}</strong>
                    <span>{planNames[h.plan ?? ''] ?? h.plan ?? '—'}{h.until ? ` حتى ${dayText(h.until)}` : ''}</span>
                  </div>
                  <span>{dayText(h.created_at)}</span>
                </li>
              ))}
            </Group>
          </div>
        </>
      )}
      {notice}
      {p && sheet === 'grant' && (
        <GrantSheet
          id={id} name={name} plan={p.subscribed_plan} until={p.until} role={role} fail={fail}
          onClose={(done) => {
            setSheet(null);
            if (!done) return;
            notify('حُفظ الاشتراك');
            void load();
          }}
        />
      )}
      {p && sheet === 'person' && (
        <SuspendPersonSheet
          id={id} name={name} suspended={!!p.suspension} fail={fail}
          onClose={(done) => {
            setSheet(null);
            if (!done) return;
            notify(p.suspension ? 'رُفع الإيقاف' : 'أُوقف الحساب');
            void load();
          }}
        />
      )}
      {sheet && typeof sheet === 'object' && (
        <SuspendStoreSheet
          store={sheet} fail={fail}
          onClose={(done) => {
            setSheet(null);
            if (!done) return;
            notify(sheet.suspension ? 'عاد المتجر للعمل' : 'أُوقف المتجر، ووصل إشعار إلى صاحبه');
            void load();
          }}
        />
      )}
      {sheet === 'sign-out' && (
        <SignOutSheet
          id={id} name={name} fail={fail}
          onClose={(done) => {
            setSheet(null);
            if (!done) return;
            notify('سُجّل خروجه من كل الأجهزة');
            void load();
          }}
        />
      )}
    </>
  );
}

function Group({ title, empty, children }: { title: string; empty: string; children: React.ReactNode[] }) {
  return (
    <section className="day">
      <h2>{title}</h2>
      <ul className="card rows">{children.flat().length ? children : <li><span>{empty}</span></li>}</ul>
    </section>
  );
}

function GrantSheet({ id, name, plan: current, until: currentUntil, role, fail, onClose }: {
  id: string;
  name: string;
  plan: string | null;
  until: string | null;
  role: Role;
  fail: Fail;
  onClose: (done: boolean) => void;
}) {
  const [plan, setPlan] = useState(soldPlans.find((p) => p === current) ?? soldPlans[0]);
  const [until, setUntil] = useState(() => inputDay(30));
  const [reason, setReason] = useState('');
  return (
    <Sheet
      icon="owner" title="تعديل الاشتراك" note={name} submit="حفظ الاشتراك" fail={fail} onClose={onClose}
      work={() => {
        if (!until) throw 'اختر تاريخ الانتهاء.';
        return api.grant(id, plan, endOfDay(until), reason);
      }}
    >
      <p className="said">
        الآن: {planNames[current ?? ''] ?? 'بلا خطة'}{current && (currentUntil ? ` حتى ${dayText(currentUntil)}` : ' دون تاريخ انتهاء')}.
        الخطة والتاريخ الجديدان يحلان محلها كاملة.
      </p>
      <label htmlFor="grant-plan">الخطة</label>
      <select id="grant-plan" value={plan} onChange={(e) => setPlan(e.target.value as typeof plan)}>
        {soldPlans.map((p) => <option key={p} value={p}>{planNames[p]}</option>)}
      </select>
      <label htmlFor="grant-until">تنتهي بنهاية يوم</label>
      <input id="grant-until" type="date" min={inputDay(0)} max={inputDay(role === 'owner' ? 1099 : 90)} value={until} onChange={(e) => setUntil(e.target.value)} />
      <ReasonField value={reason} onChange={setReason} />
    </Sheet>
  );
}

function SignOutSheet({ id, name, fail, onClose }: { id: string; name: string; fail: Fail; onClose: (done: boolean) => void }) {
  const [reason, setReason] = useState('');
  return (
    <Sheet
      icon="leave" title="تسجيل خروج المستخدم" note={name} submit="تسجيل الخروج" danger fail={fail} onClose={onClose}
      work={async () => void (await api.signOutPerson(id, reason))}
    >
      <p className="said">يخرج من كل أجهزته خلال 15 دقيقة على الأكثر، ويحتاج كلمة المرور ليدخل من جديد. لا تتأثر بياناته.</p>
      <ReasonField value={reason} onChange={setReason} />
    </Sheet>
  );
}

function SuspendStoreSheet({ store, fail, onClose }: { store: StoreData; fail: Fail; onClose: (done: boolean) => void }) {
  const lift = !!store.suspension;
  const [reason, setReason] = useState('');
  const [message, setMessage] = useState('نراجع نشاط المتجر. تواصل مع الدعم للاستفسار.');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon={lift ? 'done' : 'stop'} title={lift ? 'رفع الإيقاف' : 'إيقاف المتجر'} note={store.name}
      submit={lift ? 'رفع الإيقاف' : 'إيقاف المتجر'} danger={!lift} fail={fail} onClose={onClose}
      work={async () => {
        needReason(reason);
        if (!lift && message.trim().length < 3) throw 'اكتب ما يقرؤه صاحب المتجر.';
        await confirm();
        await (lift ? api.resumeStore(store.id, reason) : api.suspendStore(store.id, reason, message));
      }}
    >
      <p className="said">
        {lift
          ? 'يستطيع المتجر إضافة الديون من جديد. ما رُفض أثناء الإيقاف محفوظ في هاتفه، ويعيد إرساله بنفسه.'
          : 'لا يستطيع إضافة ديون جديدة أو فتح متجر آخر. يبقى قادرًا على تسجيل الدفعات وعكس القيود وإنقاصها وقبول الاعتراضات. عملاؤه لا يتأثرون.'}
      </p>
      <ReasonField value={reason} onChange={setReason} label="السبب (للسجل فقط، لا يراه المتجر)" />
      {!lift && (
        <>
          <label htmlFor="store-message">ما يقرؤه صاحب المتجر</label>
          <textarea id="store-message" rows={3} maxLength={300} value={message} onChange={(e) => setMessage(e.target.value)} />
        </>
      )}
      {codeField}
    </Sheet>
  );
}

function SuspendPersonSheet({ id, name, suspended, fail, onClose }: {
  id: string;
  name: string;
  suspended: boolean;
  fail: Fail;
  onClose: (done: boolean) => void;
}) {
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon={suspended ? 'done' : 'stop'} title={suspended ? 'رفع إيقاف الحساب' : 'إيقاف الحساب'} note={name}
      submit={suspended ? 'رفع الإيقاف' : 'إيقاف الحساب'} danger={!suspended} fail={fail} onClose={onClose}
      work={async () => {
        needReason(reason);
        await confirm();
        await (suspended ? api.resumePerson(id, reason) : api.suspendPerson(id, reason));
      }}
    >
      <p className="said">
        {suspended
          ? 'يستطيع الدخول من جديد بكلمة مروره.'
          : 'يخرج من كل أجهزته ولا يستطيع الدخول. لا يُحذف شيء، وموظفو متجره وعملاؤه يستمرون. لمنع الديون الجديدة أوقف المتجر نفسه.'}
      </p>
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}
