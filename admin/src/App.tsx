import { useCallback, useEffect, useRef, useState } from 'react';
import { api, supabase, type Me } from './api';
import { Bar } from './Bar';
import { target } from './config';
import { endsSession, errorText, screensFor, type Role, type Screen } from './logic';
import { Icon, IconBox } from './Icon';
import logo from './images/logo.webp';
import mark from './images/mark-white.webp';
import { CasesScreen, type OpenStore } from './CasesScreen';
import { CodesScreen } from './CodesScreen';
import { HealthScreen } from './HealthScreen';
import { HomeScreen } from './HomeScreen';
import { LogScreen } from './LogScreen';
import { changeView, reducedMotion } from './motion';
import { PaymentsScreen } from './PaymentsScreen';
import { PeopleScreen } from './PeopleScreen';
import { groups, sections } from './sections';
import { SettingsScreen } from './SettingsScreen';
import { Challenge, Enroll, Login } from './SignIn';
import { StaffScreen } from './StaffScreen';
import { SupportScreen } from './SupportScreen';
import { BarSlot, useLoad } from './ui';

const IDLE_MINUTES = 15;
type State =
  | { step: 'loading' }
  | { step: 'login'; notice?: string; id?: number }
  | { step: 'enroll' }
  | { step: 'challenge'; factorId: string }
  | { step: 'opened'; name: string }
  | { step: 'ready'; me: Me & { role: Role; name: string } };

export function App() {
  const [state, setState] = useState<State>({ step: 'loading' });

  const enteringCode = useRef(false);
  enteringCode.current = state.step === 'enroll' || state.step === 'challenge';

  const leave = useCallback(async (notice?: string) => {
    await api.signOut().catch(() => undefined);
    // A new id starts a fresh form, so the notice shows even when the refused
    // attempt came from this same form.
    setState({ step: 'login', notice, id: Date.now() });
  }, []);

  /** Works out the next step from the current sign-in. */
  const resume = useCallback(async () => {
    try {
      const { data } = await supabase.auth.getSession();
      if (!data.session) return setState({ step: 'login' });
      const me = await api.me();
      if (!me.staff) return leave(errorText({ message: 'Not authorized' }));
      if (me.mfa) {
        await api.startSession();
        const ready = { step: 'ready', me: me as Me & { role: Role; name: string } } as const;
        // Only a sign-in just completed is worth marking, not a page reload.
        if (enteringCode.current && !reducedMotion()) {
          setState({ step: 'opened', name: ready.me.name });
          await new Promise((done) => setTimeout(done, 1100));
        }
        return void changeView(() => setState(ready));
      }
      const factors = await supabase.auth.mfa.listFactors();
      if (factors.error) throw factors.error;
      const factor = factors.data.totp[0];
      setState(factor ? { step: 'challenge', factorId: factor.id } : { step: 'enroll' });
    } catch (error) {
      await leave(errorText(error));
    }
  }, [leave]);

  useEffect(() => void resume(), [resume]);

  if (state.step === 'ready') return <Panel me={state.me} leave={leave} />;
  return (
    <main className="gate">
      <div className="gate-form">
        <img className="logo" src={logo} alt="مُثبَت" width="170" height="56" />
        <div className="card gate-card">
          {state.step === 'loading' && <p role="status">جارٍ التحقق من الدخول…</p>}
          {state.step === 'login' && <Login key={state.id} notice={state.notice} onDone={resume} />}
          {state.step === 'enroll' && <Enroll onDone={resume} onCancel={() => leave()} />}
          {state.step === 'challenge' && (
            <Challenge factorId={state.factorId} onDone={resume} onCancel={() => leave()} />
          )}
          {state.step === 'opened' && (
            <div className="opened" role="status">
              <svg viewBox="0 0 120 90" aria-hidden="true">
                <path d="M12 44 46 76 108 14" pathLength="1" />
              </svg>
              <h1>أهلًا {state.name}</h1>
              <p>جارٍ فتح المنصة…</p>
            </div>
          )}
        </div>
        <p className="env">{target.label}</p>
      </div>
      <aside className="green gate-side">
        <img src={mark} alt="" width="72" height="72" />
        <h2>إدارة مُثبَت</h2>
        <p>مكان واحد لفريق المنصة، بصلاحية محددة لكل شخص.</p>
        <ul>
          <li>
            <IconBox name="team" /> لكل موظف دور يحدد ما يراه
          </li>
          <li>
            <IconBox name="lock" /> الدخول بكلمة المرور ورمز من هاتفك
          </li>
          <li>
            <IconBox name="log" /> كل إجراء يُسجَّل ولا يُحذف
          </li>
        </ul>
      </aside>
    </main>
  );
}

function Panel({ me, leave }: { me: { name: string; role: Role }; leave: (notice?: string) => Promise<void> }) {
  const screens = screensFor(me.role);
  const [screen, setScreen] = useState<Screen>(screens[0]);
  // What is open inside «المستخدمون» and «البلاغات».
  const [person, setPerson] = useState<string | null>(null);
  const [store, setStore] = useState<OpenStore | null>(null);
  const [slot, setSlot] = useState<HTMLElement | null>(null);

  // An unattended panel signs itself out. Timers sleep with the computer, so
  // the clock is compared instead of trusting one long timer.
  useEffect(() => {
    let last = Date.now();
    const touch = () => {
      // Waking the page after a long sleep is not activity.
      if (Date.now() - last < IDLE_MINUTES * 60_000) last = Date.now();
    };
    const events = ['pointerdown', 'keydown', 'wheel'] as const;
    events.forEach((e) => window.addEventListener(e, touch, { passive: true }));
    const timer = window.setInterval(() => {
      if (Date.now() - last >= IDLE_MINUTES * 60_000) {
        void leave(`سُجّل خروجك بعد ${IDLE_MINUTES} دقيقة دون استخدام.`);
      }
    }, 15_000);
    return () => {
      window.clearInterval(timer);
      events.forEach((e) => window.removeEventListener(e, touch));
    };
  }, [leave]);

  /** Returns the text to show, after ending the sign-in when it is over. */
  const fail = useCallback(
    (error: unknown) => {
      const text = errorText(error);
      if (endsSession((error as { message?: string })?.message ?? '')) void leave(text);
      return text;
    },
    [leave],
  );

  const summary = useLoad(api.summary, screen === 'home', fail);
  const refreshCounts = () => void summary.load();
  const waiting: Partial<Record<Screen, number>> = {
    support: summary.data?.open_support,
    cases: summary.data?.open_cases,
    payments: summary.data?.pending_payments,
  };

  // The phone's bottom bar scrolls sideways; keep the open section in sight.
  const nav = useRef<HTMLElement>(null);
  useEffect(() => {
    nav.current?.querySelector('[aria-current]')?.scrollIntoView({ block: 'nearest', inline: 'center' });
  }, [screen]);

  const go = (next: Screen, openId: string | null = null, openStore: OpenStore | null = null) => {
    if (next === screen && openId === person && openStore === store) return;
    void changeView(() => {
      setScreen(next);
      setPerson(openId);
      setStore(openStore);
      // The bar's heading is always in sight, so focusing it does not scroll.
      window.scrollTo(0, 0);
    }).then(() =>
      document.querySelector<HTMLElement>('.bar h1, .page:not([hidden]) h1')?.focus(),
    );
  };

  const showPerson = (id: string) => go('people', id);
  const showStore = (opened: OpenStore | null) => go('cases', null, opened);

  return (
    <div className="panel">
      <header className="side">
        <img className="logo" src={logo} alt="مُثبَت" width="122" height="40" />
        <nav ref={nav} aria-label="الأقسام">
          {groups.map(({ title, screens: all }) => {
            const mine = all.filter((s) => screens.includes(s));
            return mine.length > 0 && (
              <div key={all[0]} role="group" aria-label={title}>
                {title && <p aria-hidden="true">{title}</p>}
                {mine.map((s) => (
                  <button key={s} aria-current={s === screen ? 'page' : undefined} onClick={() => go(s)}>
                    <Icon name={sections[s].icon} />
                    {sections[s].title}
                    {!!waiting[s] && <b className="count">{waiting[s]}<span className="hidden"> بانتظارك</span></b>}
                  </button>
                ))}
              </div>
            );
          })}
        </nav>
      </header>
      <div>
      <Bar
        screen={screen} nested={(screen === 'people' && !!person) || (screen === 'cases' && !!store)} me={me} idle={IDLE_MINUTES}
        summary={summary.data} error={summary.error} reload={refreshCounts} go={go} leave={() => void leave()} slot={setSlot}
      />
      <BarSlot value={slot}>
      <main>
        {/* Every section stays loaded, so moving between them never shows an empty page. */}
        {screens.map((s) => (
          <div key={s} className="page" hidden={s !== screen}>
            {s === 'home' && (
              <HomeScreen
                active={s === screen} fail={fail} role={me.role} summary={summary.data} error={summary.error} busy={summary.busy}
                reload={refreshCounts} go={go}
              />
            )}
            {s === 'support' && <SupportScreen active={s === screen} fail={fail} openPerson={showPerson} changed={refreshCounts} />}
            {s === 'cases' && (
              <CasesScreen
                active={s === screen} fail={fail} store={store} openStore={showStore} openPerson={showPerson} changed={refreshCounts}
              />
            )}
            {s === 'payments' && (
              <PaymentsScreen active={s === screen} fail={fail} role={me.role} openPerson={showPerson} changed={refreshCounts} />
            )}
            {s === 'codes' && <CodesScreen active={s === screen} fail={fail} />}
            {s === 'people' && (
              <PeopleScreen active={s === screen} fail={fail} role={me.role} person={person} openPerson={(id) => go('people', id)} openStore={showStore} />
            )}
            {s === 'health' && <HealthScreen active={s === screen} fail={fail} role={me.role} changed={refreshCounts} />}
            {s === 'settings' && <SettingsScreen active={s === screen} fail={fail} />}
            {s === 'staff' && <StaffScreen active={s === screen} fail={fail} />}
            {s === 'log' && <LogScreen active={s === screen} fail={fail} />}
          </div>
        ))}
      </main>
      </BarSlot>
      </div>
    </div>
  );
}
