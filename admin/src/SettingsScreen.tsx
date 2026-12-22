import { useState } from 'react';
import { api, type Audience, type Broadcasts, type Limits, type Plan, type Settings } from './api';
import { Icon, IconBox } from './Icon';
import {
  audienceNames, countText, dateText, dayText, endOfDay, inputDay, limitNames, limitText, moneyText, numberOf, periodNames, planNames,
} from './logic';
import {
  Actions, needReason, Pills, Problem, ReasonField, Refresh, Sheet, useFreshCode, useLoad, useNotice, type Fail, type ScreenProps,
} from './ui';

export function SettingsScreen({ active, fail }: ScreenProps) {
  const [view, setView] = useState<'plans' | 'broadcast'>('plans');
  const [notice, notify] = useNotice();
  return (
    <>
      <Pills label="القسم" value={view} options={[['plans', 'الخطط والاشتراك'], ['broadcast', 'الرسائل العامة']]} onChange={setView} />
      {view === 'plans' ? <Plans active={active} fail={fail} notify={notify} /> : <Broadcast active={active} fail={fail} notify={notify} />}
      {notice}
    </>
  );
}

type Tab = ScreenProps & { notify: (text: string) => void };

function Plans({ active, fail, notify }: Tab) {
  const { data: s, error, busy, load } = useLoad(api.settings, active, fail);
  const [sheet, setSheet] = useState<'signup' | 'founders' | Plan | null>(null);
  const closed = (text: string) => (done: boolean) => {
    setSheet(null);
    if (!done) return;
    notify(text);
    void load();
  };
  return (
    <>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <Problem text={error} retry={() => void load()} />
      {!s && !error && <p role="status">جارٍ التحميل…</p>}
      {s && (
        <>
          <section className="day">
            <div className="tools">
              <h2>الاشتراك</h2>
              <button className="soft" onClick={() => setSheet('signup')}><Icon name="settings" /> تعديل الاشتراك</button>
            </div>
            <ul className="card rows">
              <li>
                <div>
                  <strong>تطبيق حدود الخطط</strong>
                  <span>{s.enforce_limits ? 'من يتجاوز حد خطته لا يضيف المزيد حتى يرقّي.' : 'لا يُمنع أحد مهما تجاوز حد خطته.'}</span>
                </div>
                <span className={`tag ${s.enforce_limits ? 'good' : 'wait'}`}>{s.enforce_limits ? 'مطبقة' : 'غير مطبقة'}</span>
              </li>
              <li>
                <div>
                  <strong>خطة الحساب الجديد</strong>
                  <span>{s.signup_days ? `لمدة ${countText(s.signup_days, 'يوم', 'يومين', 'أيام')}، ثم المجانية` : 'دون تاريخ انتهاء'}</span>
                </div>
                <span>{planNames[s.signup_plan] ?? s.signup_plan}</span>
              </li>
              <li>
                <div>
                  <strong>نهاية خطة المؤسسين</strong>
                  <span>
                    {s.open_founders
                      ? `${countText(s.open_founders, 'حساب واحد', 'حسابان', 'حسابات')} دون تاريخ انتهاء`
                      : s.founders_until ? `آخرها ينتهي ${dayText(s.founders_until)}` : 'لا توجد حسابات'}
                  </span>
                </div>
                <button disabled={!s.open_founders} onClick={() => setSheet('founders')}>تحديد النهاية</button>
              </li>
            </ul>
          </section>
          <section className="day">
            <h2>الخطط</h2>
            <div className="requests">
              {s.plans.map((p) => (
                <article key={p.code} className="card request">
                  <header>
                    <IconBox name="owner" tone={p.public ? '' : 'muted'} />
                    <div>
                      <strong>{p.name}</strong>
                      <small>{countText(p.people, 'مشترك واحد', 'مشتركان', 'مشتركين')}{p.public ? '' : '، لا تظهر في التطبيق'}</small>
                    </div>
                    <button className="soft" aria-label={`تعديل خطة ${p.name}`} onClick={() => setSheet(p)}>تعديل</button>
                  </header>
                  {p.prices.USD && (
                    <p>{Object.keys(periodNames).map((k) => `${periodNames[k]} ${moneyText(p.prices.USD![k], 'USD')}`).join('، ')}</p>
                  )}
                  <dl className="facts">
                    {Object.keys(limitNames).filter((k) => k in p.limits).map((k) => (
                      <div key={k}><dt>{limitNames[k]}</dt><dd>{limitText(p.limits[k])}</dd></div>
                    ))}
                  </dl>
                </article>
              ))}
            </div>
          </section>
          {sheet === 'signup' && <SignupSheet settings={s} fail={fail} onClose={closed('حُفظت إعدادات الاشتراك')} />}
          {sheet === 'founders' && <FoundersSheet count={s.open_founders} fail={fail} onClose={closed('حُدد تاريخ النهاية')} />}
          {sheet && typeof sheet === 'object' && <PlanSheet plan={sheet} fail={fail} onClose={closed(`حُفظت خطة ${sheet.name}`)} />}
        </>
      )}
    </>
  );
}

type SheetProps = { fail: Fail; onClose: (done: boolean) => void };

function SignupSheet({ settings: s, fail, onClose }: SheetProps & { settings: Settings }) {
  const [enforce, setEnforce] = useState(s.enforce_limits);
  const [plan, setPlan] = useState(s.signup_plan);
  const [days, setDays] = useState(s.signup_days ? String(s.signup_days) : '');
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon="settings" title="تعديل الاشتراك" submit="حفظ الإعدادات" fail={fail} onClose={onClose}
      work={async () => {
        const length = days.trim() ? numberOf(days) : null;
        if (days.trim() && (!length || length > 3650 || length % 1)) throw 'المدة من 1 إلى 3650 يومًا، أو اتركها فارغة.';
        needReason(reason);
        await confirm();
        await api.updateSignup(enforce, plan, length, reason);
      }}
    >
      <label className="check">
        <span>
          <strong>تطبيق حدود الخطط</strong>
          يبدأ فورًا على كل المتاجر. من تجاوز حده لا يفقد شيئًا، لكنه لا يضيف المزيد.
        </span>
        <input type="checkbox" role="switch" checked={enforce} onChange={(e) => setEnforce(e.target.checked)} />
      </label>
      <label htmlFor="signup-plan">خطة الحساب الجديد</label>
      <select id="signup-plan" value={plan} onChange={(e) => setPlan(e.target.value)}>
        {s.plans.map((p) => <option key={p.code} value={p.code}>{p.name}</option>)}
      </select>
      <label htmlFor="signup-days">مدتها بالأيام (فارغة: دون نهاية)</label>
      <input id="signup-days" dir="ltr" inputMode="numeric" maxLength={4} value={days} onChange={(e) => setDays(e.target.value)} />
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}

function FoundersSheet({ count, fail, onClose }: SheetProps & { count: number }) {
  const [until, setUntil] = useState('');
  const [sure, setSure] = useState(false);
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  return (
    <Sheet
      icon="owner" title="نهاية خطة المؤسسين" note={countText(count, 'حساب واحد', 'حسابان', 'حسابات')} submit="تحديد النهاية" danger
      fail={fail} onClose={onClose}
      work={async () => {
        if (!until) throw 'اختر التاريخ.';
        if (!sure) throw 'أكّد أنك تريد تحديد نهاية لكل الحسابات.';
        needReason(reason);
        await confirm();
        await api.endFounders(endOfDay(until), reason);
      }}
    >
      <p className="said">بعد هذا اليوم ينتقل من لم يشترك إلى الخطة المجانية. لا تصلهم رسالة من هنا، فأرسل رسالة عامة قبلها.</p>
      <label htmlFor="founders-until">تنتهي بنهاية يوم (بعد شهر على الأقل)</label>
      <input id="founders-until" type="date" min={inputDay(31)} max={inputDay(1099)} value={until} onChange={(e) => setUntil(e.target.value)} />
      <label className="check">
        <span><strong>أؤكد أن هذا يشمل كل المؤسسين</strong>لا يوجد تراجع جماعي بعد الحفظ.</span>
        <input type="checkbox" role="switch" checked={sure} onChange={(e) => setSure(e.target.checked)} />
      </label>
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}

function PlanSheet({ plan, fail, onClose }: SheetProps & { plan: Plan }) {
  const [limits, setLimits] = useState<Record<string, string | boolean>>(() =>
    Object.fromEntries(Object.entries(plan.limits).map(([k, v]) => [k, typeof v === 'boolean' ? v : v === null ? '' : String(v)])));
  const [prices, setPrices] = useState<Record<string, string>>(() =>
    Object.fromEntries(Object.entries(plan.prices.USD ?? {}).map(([k, v]) => [k, String(v)])));
  const [reason, setReason] = useState('');
  const [codeField, confirm] = useFreshCode();
  const keys = Object.keys(limitNames).filter((k) => k in limits);
  return (
    <Sheet
      icon="owner" title={`خطة ${plan.name}`} note="يرى التجار التغيير في شاشة «خطتي» مباشرة." submit="حفظ الخطة" fail={fail} onClose={onClose}
      work={async () => {
        const newLimits: Limits = {};
        for (const [key, value] of Object.entries(limits)) {
          const n = typeof value === 'boolean' ? value : value.trim() ? numberOf(value) : null;
          if (typeof value === 'string' && value.trim() && (!n || Number(n) % 1)) throw `اكتب رقمًا صحيحًا في «${limitNames[key] ?? key}»، أو اتركه فارغًا.`;
          newLimits[key] = n;
        }
        const newPrices: Record<string, number> = {};
        for (const [key, value] of Object.entries(prices)) {
          const n = numberOf(value);
          if (!n) throw `اكتب سعر «${periodNames[key]}».`;
          newPrices[key] = n;
        }
        needReason(reason);
        await confirm();
        await api.updatePlan(plan.code, newLimits, plan.prices.USD ? { USD: newPrices } : {}, reason);
      }}
    >
      {plan.prices.USD && (
        <fieldset>
          <legend>السعر بالدولار</legend>
          <div className="trio">
            {Object.keys(periodNames).filter((k) => k in prices).map((k) => (
              <label key={k}>
                {periodNames[k]}
                <input dir="ltr" inputMode="decimal" maxLength={8} value={prices[k]} onChange={(e) => setPrices({ ...prices, [k]: e.target.value })} />
              </label>
            ))}
          </div>
        </fieldset>
      )}
      <fieldset>
        <legend>الحدود (فارغ: بلا حد)</legend>
        <div className="pair">
          {keys.filter((k) => typeof limits[k] === 'string').map((k) => (
            <label key={k}>
              {limitNames[k]}
              <input dir="ltr" inputMode="numeric" maxLength={8} value={limits[k] as string} onChange={(e) => setLimits({ ...limits, [k]: e.target.value })} />
            </label>
          ))}
        </div>
        {keys.filter((k) => typeof limits[k] === 'boolean').map((k) => (
          <label key={k} className="check">
            <span><strong>{limitNames[k]}</strong></span>
            <input type="checkbox" role="switch" checked={limits[k] as boolean} onChange={(e) => setLimits({ ...limits, [k]: e.target.checked })} />
          </label>
        ))}
      </fieldset>
      <ReasonField value={reason} onChange={setReason} />
      {codeField}
    </Sheet>
  );
}

function Broadcast({ active, fail, notify }: Tab) {
  const { data: b, error, busy, load } = useLoad(api.broadcasts, active, fail);
  const [writing, setWriting] = useState(false);
  return (
    <>
      <Actions active={active}><Refresh busy={busy} onClick={() => void load()} /></Actions>
      <Problem text={error} retry={() => void load()} />
      {!b && !error && <p role="status">جارٍ التحميل…</p>}
      {b && (
        <>
          <div className="card remark">
            <IconBox name="send" />
            <p>
              إشعار يصل إلى هواتف المستخدمين ويبقى في قائمة إشعاراتهم. رسالة واحدة كل 24 ساعة، ولا يمكن سحبها بعد الإرسال.
              {b.next_at && <strong> الرسالة التالية متاحة {dateText(b.next_at)}.</strong>}
            </p>
            <button className="primary" disabled={!!b.next_at} onClick={() => setWriting(true)}>كتابة رسالة</button>
          </div>
          <section className="day">
            <h2>الرسائل السابقة</h2>
            <ul className="card rows">
              {b.sent.length === 0 && <li><span>لم تُرسل أي رسالة بعد</span></li>}
              {b.sent.map((m) => (
                <li key={m.id}>
                  <div><strong>{m.title}</strong><span>{m.body}</span></div>
                  <span>{audienceNames[m.audience]}: قرأها {m.read} من {m.recipients}</span>
                  <time dateTime={m.created_at}>{dateText(m.created_at)}</time>
                </li>
              ))}
            </ul>
          </section>
        </>
      )}
      {writing && b && (
        <BroadcastSheet
          counts={b.counts} fail={fail}
          onClose={(done) => {
            setWriting(false);
            if (!done) return;
            notify('بدأ إرسال الرسالة');
            void load();
          }}
        />
      )}
    </>
  );
}

function BroadcastSheet({ counts, fail, onClose }: SheetProps & { counts: Broadcasts['counts'] }) {
  const [audience, setAudience] = useState<Audience>('merchants');
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [codeField, confirm] = useFreshCode();
  const people = countText(counts[audience], 'شخص', 'شخصان', 'أشخاص');
  const minutes = Math.ceil(counts[audience] / 25);
  return (
    <Sheet
      icon="send" title="رسالة عامة" submit={`إرسال إلى ${people}`} fail={fail} onClose={onClose}
      work={async () => {
        if (title.trim().length < 3) throw 'اكتب العنوان.';
        if (body.trim().length < 5) throw 'اكتب نص الرسالة.';
        await confirm();
        await api.sendBroadcast(audience, title, body);
      }}
    >
      <fieldset>
        <legend>إلى</legend>
        {(Object.keys(audienceNames) as Audience[]).map((a) => (
          <label key={a} className="choice">
            <span><strong>{audienceNames[a]}</strong>{countText(counts[a], 'شخص', 'شخصان', 'أشخاص')}</span>
            <input type="radio" name="audience" checked={audience === a} onChange={() => setAudience(a)} />
          </label>
        ))}
      </fieldset>
      <label htmlFor="broadcast-title">العنوان</label>
      <input id="broadcast-title" maxLength={80} value={title} onChange={(e) => setTitle(e.target.value)} />
      <label htmlFor="broadcast-body">النص</label>
      <textarea id="broadcast-body" rows={5} maxLength={600} value={body} onChange={(e) => setBody(e.target.value)} />
      <p className="hint plain">
        يظهر النص على شاشة القفل، فلا تكتب فيه ما يخص شخصًا بعينه.
        {minutes > 1 && ` يكتمل الوصول خلال ${countText(minutes, 'دقيقة', 'دقيقتين', 'دقائق')} تقريبًا.`}
      </p>
      {codeField}
    </Sheet>
  );
}
