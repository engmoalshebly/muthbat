import type { ReactNode } from 'react';
import {
  busiest, change, dayName, dayParts, full, hoursText, journeyNote, longDayName, share, short, week, weekdays,
  type Analytics, type Compared,
} from './analytics';
import { Bars, Columns, Trend } from './charts';
import { countText, currencyNames, disputeReasonNames, moneyText, planNames } from './logic';

const Card = ({ title, note, size, children }: { title: string; note?: string; size: 'wide' | 'half' | 'third' | 'third spread'; children: ReactNode }) => (
  <section className={`card chart ${size}`}>
    <header>
      <h3>{title}</h3>
      {note && <p>{note}</p>}
    </header>
    {children}
  </section>
);

/** More is good news, less is bad news, unless the number counts problems. */
function Change({ value, problems }: { value: Compared; problems?: boolean }) {
  const { way, text } = change(value);
  const tone = way === 'same' ? '' : (way === 'up') === !problems ? 'good' : 'bad';
  return (
    <span className={`change ${tone}`}>
      {way !== 'same' && (
        <svg viewBox="0 0 10 10" aria-hidden="true">
          <path d={way === 'up' ? 'M5 1 9 8H1z' : 'M5 9 1 2h8z'} />
        </svg>
      )}
      {way !== 'same' && <span className="hidden">{way === 'up' ? 'زيادة' : 'نقص'}</span>}
      {text}
    </span>
  );
}

const Figure = ({ name, value, problems, children }: { name: string; value: Compared; problems?: boolean; children: ReactNode }) => (
  <div className="figure">
    <h3>{name}</h3>
    <p>
      <strong>{full(value.now)}</strong>
      <Change value={value} problems={problems} />
    </p>
    {children}
  </div>
);

const None = ({ children }: { children: ReactNode }) => <p className="none">{children}</p>;

/** Busy and quiet times: the number is written in each cell, the shade repeats it. */
function Hours({ hours }: { hours: Analytics['hours'] }) {
  const at = new Map(hours.map(([day, part, n]) => [`${day}-${part}`, n]));
  const most = Math.max(1, ...hours.map((h) => h[2]));
  return (
    <div className="hours" role="table" aria-label="عدد القيود حسب اليوم والوقت">
      <div role="row">
        <span role="columnheader"><span className="hidden">اليوم</span></span>
        {dayParts.map((p) => <span key={p} role="columnheader">{p}</span>)}
      </div>
      {week.map((day) => (
        <div role="row" key={day}>
          <span role="rowheader">{weekdays[day]}</span>
          {dayParts.map((p, part) => {
            const n = at.get(`${day}-${part}`) ?? 0;
            return (
              <span key={p} role="cell" className={`heat h${n ? Math.ceil((n / most) * 5) : 0}`} title={`${weekdays[day]} ${p}: ${full(n)}`}>
                {short(n, 1000)}
              </span>
            );
          })}
        </div>
      ))}
    </div>
  );
}

export function Board({ data: a }: { data: Analytics }) {
  const s = a.series;
  const recorded = s.debt.now + s.payment.now;
  const days = countText(a.days, 'يومًا', 'يومان', 'أيام');
  const reasons = Object.entries(a.dispute_reasons).sort((x, y) => y[1] - x[1]);
  const plans = ['free', 'merchant', 'pro', 'wholesale', 'founder'].filter((p) => a.plans[p]);
  return (
    <div className="board">
      <section className="card figures" aria-label={`مؤشرات آخر ${days}`}>
        <Figure name="متاجر سجّلت قيودًا" value={a.working_stores}>
          <div className="track" aria-hidden="true">
            <div className="fill one" style={{ width: `${share(a.journey.working, a.journey.opened)}%` }} />
          </div>
          <small>{full(a.journey.working)} من {full(a.journey.opened)} متجر نشط ({share(a.journey.working, a.journey.opened)}%)</small>
        </Figure>
        {([['مستخدمون جدد', 'users'], ['متاجر جديدة', 'stores'], ['عملاء أُضيفوا', 'customers'], ['اعتراضات جديدة', 'disputes']] as const).map(([name, kind]) => (
          <Figure key={kind} name={name} value={s[kind]} problems={kind === 'disputes'}>
            <Columns first={a.first_day} daily={s[kind].daily} label={`${name} خلال ${days}: ${full(s[kind].now)}`} />
          </Figure>
        ))}
      </section>

      <Card size="wide" title="حركة الدفاتر" note={`${countText(recorded, 'قيد', 'قيدان', 'قيود')} في ${days}، دون القيود المعكوسة.`}>
        <ul className="legend">
          <li><i className="key one" /> ديون <strong>{full(s.debt.now)}</strong> <Change value={s.debt} /></li>
          <li><i className="key two" /> دفعات <strong>{full(s.payment.now)}</strong> <Change value={s.payment} /></li>
        </ul>
        <Trend
          first={a.first_day} label={`ديون ودفعات كل يوم خلال ${days}. الأرقام في الجدول أسفل الصفحة.`}
          lines={[{ name: 'ديون', tone: 'one', daily: s.debt.daily }, { name: 'دفعات', tone: 'two', daily: s.payment.daily }]}
        />
      </Card>

      <Card size="third spread" title="رحلة المتجر" note={journeyNote(a.journey)}>
        <Bars
          whole={a.journey.opened}
          rows={([['opened', 'متجر نشط'], ['customer', 'أضاف عميلًا'], ['entry', 'سجّل قيدًا'], ['working', `سجّل خلال ${days}`]] as const).map(([key, name]) => ({
            key, name, n: a.journey[key],
            text: key === 'opened' ? full(a.journey[key]) : `${full(a.journey[key])} (${share(a.journey[key], a.journey.opened)}%)`,
          }))}
        />
      </Card>

      <Card size={a.ledger_money ? 'wide' : 'half'} title="أوقات النشاط" note={busiest(a.hours) || 'عدد القيود حسب اليوم والوقت، بتوقيت اليمن.'}>
        <Hours hours={a.hours} />
      </Card>

      {a.ledger_money && (
        <Card size="third" title="المبالغ المسجّلة" note="كل عملة وحدها. الدفعات قد تكون عن ديون أقدم من الفترة.">
          {a.ledger_money.length === 0 && <None>لا توجد مبالغ في هذه الفترة.</None>}
          {a.ledger_money.map((m) => (
            <div key={m.currency} className="money">
              <h4>{currencyNames[m.currency] ?? m.currency}</h4>
              <Bars
                whole={Math.max(m.debts, m.payments)}
                rows={[
                  { key: 'debts', name: 'ديون', n: m.debts, tone: 'one' },
                  { key: 'payments', name: 'دفعات', n: m.payments, tone: 'two' },
                ]}
              />
            </div>
          ))}
        </Card>
      )}

      <Card size={a.ledger_money ? 'third' : 'half'} title="الاعتراضات والدعم" note={a.disputes_open ? `${countText(a.disputes_open, 'اعتراض', 'اعتراضان', 'اعتراضات')} دون حل الآن.` : 'لا يوجد اعتراض مفتوح الآن.'}>
        {reasons.length ? (
          <Bars rows={reasons.map(([key, n]) => ({ key, name: disputeReasonNames[key] ?? key, n }))} />
        ) : (
          <None>لا اعتراضات جديدة في هذه الفترة.</None>
        )}
        <dl className="ends">
          <div><dt>المدة المعتادة لحل الاعتراض</dt><dd>{hoursText(a.dispute_hours)}</dd></div>
          <div><dt>المدة المعتادة لإغلاق طلب الدعم</dt><dd>{hoursText(a.support_hours)}</dd></div>
        </dl>
      </Card>

      <Card size={a.ledger_money ? 'third' : 'half'} title="الاشتراكات" note="خطة كل مستخدم الآن.">
        <Bars rows={plans.map((p) => ({ key: p, name: planNames[p], n: a.plans[p] }))} />
        <dl className="ends">
          <div><dt>تنتهي خلال 14 يومًا</dt><dd>{full(a.ending_soon)}</dd></div>
          {a.codes_redeemed !== null && <div><dt>أكواد فُعّلت في {days}</dt><dd>{full(a.codes_redeemed)}</dd></div>}
          {a.income && (
            <div>
              <dt>دخل التحويلات في {days}</dt>
              <dd>{a.income.length ? a.income.map((i) => <span key={i.currency}>{moneyText(i.amount, i.currency)}</span>) : 'لا يوجد'}</dd>
            </div>
          )}
        </dl>
      </Card>

      <Card size={a.ledger_money ? 'third' : 'half'} title="المدن" note="أكثر المدن في عدد المتاجر النشطة.">
        {a.cities.length ? (
          <Bars rows={a.cities.map((c) => ({ key: c.city ?? '', name: c.city ?? 'دون مدينة', n: c.n }))} />
        ) : (
          <None>لا توجد متاجر نشطة بعد.</None>
        )}
      </Card>

      <details className="card daily">
        <summary>الأرقام يومًا بيوم</summary>
        <div>
          <table>
            <thead>
              <tr><th>اليوم</th><th>ديون</th><th>دفعات</th><th>مستخدمون</th><th>متاجر</th><th>عملاء</th><th>اعتراضات</th></tr>
            </thead>
            <tbody>
              {s.debt.daily.map((_, i) => a.days - 1 - i).map((i) => (
                <tr key={i}>
                  <th scope="row" title={longDayName(a.first_day, i)}>{dayName(a.first_day, i)}</th>
                  {(['debt', 'payment', 'users', 'stores', 'customers', 'disputes'] as const).map((k) => <td key={k}>{full(s[k].daily[i])}</td>)}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </details>
    </div>
  );
}
