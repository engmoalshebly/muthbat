import { useState, type FormEvent } from 'react';
import { supabase } from './api';
import { Icon } from './Icon';
import { countries, digitsOf, errorText, fullPhone } from './logic';

type Next = { onDone: () => Promise<void> };

/** Runs one submit at a time and keeps the message to show. */
function useSubmit(initial = '') {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState(initial);
  const run = async (work: () => Promise<void>) => {
    if (busy) return;
    setBusy(true);
    setError('');
    try {
      await work();
    } catch (e) {
      setError(typeof e === 'string' ? e : errorText(e));
    } finally {
      setBusy(false);
    }
  };
  return { busy, error, run };
}

const Problem = ({ text }: { text: string }) =>
  text ? (
    <p className="problem" role="alert">
      {text}
    </p>
  ) : null;

export function Login({ notice, onDone }: Next & { notice?: string }) {
  const { busy, error, run } = useSubmit(notice);
  const [dial, setDial] = useState(countries[0].dial);
  const [phone, setPhone] = useState('');
  const [password, setPassword] = useState('');
  const [visible, setVisible] = useState(false);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    void run(async () => {
      const number = fullPhone(phone, dial);
      if (!number) throw 'اكتب رقم هاتف صحيحًا ومكتملًا.';
      if (!password) throw 'اكتب كلمة المرور.';
      const result = await supabase.auth.signInWithPassword({ phone: number, password });
      if (result.error) throw result.error;
      await onDone();
    });
  };

  return (
    <form onSubmit={submit} noValidate>
      <h1>تسجيل الدخول</h1>
      <p>أدخل رقم هاتفك وكلمة المرور لفتح منصة الإدارة.</p>
      <label htmlFor="phone">رقم الهاتف</label>
      <div className="phone">
        <input
          id="phone" type="tel" dir="ltr" autoComplete="username" maxLength={24}
          value={phone} onChange={(e) => setPhone(e.target.value)} autoFocus
        />
        <select aria-label="رمز الدولة" value={dial} onChange={(e) => setDial(e.target.value)}>
          {countries.map((c) => (
            <option key={c.dial} value={c.dial}>
              {c.name} {c.dial}
            </option>
          ))}
        </select>
      </div>
      <label htmlFor="password">كلمة المرور</label>
      <div className="with-button">
        <input
          id="password" type={visible ? 'text' : 'password'} dir="ltr" autoComplete="current-password" maxLength={128}
          value={password} onChange={(e) => setPassword(e.target.value)}
        />
        <button
          type="button" aria-label={visible ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور'}
          onClick={() => setVisible(!visible)}
        >
          <Icon name={visible ? 'hide' : 'show'} />
        </button>
      </div>
      <Problem text={error} />
      <button className="primary" disabled={busy}>
        {busy ? 'جارٍ الدخول…' : 'تسجيل الدخول'}
      </button>
    </form>
  );
}

function CodeForm({ factorId, onDone, onCancel }: Next & { factorId: string; onCancel: () => void }) {
  const { busy, error, run } = useSubmit();
  const [code, setCode] = useState('');
  const submit = (event: FormEvent) => {
    event.preventDefault();
    void run(async () => {
      if (code.length !== 6) throw 'اكتب الرمز المكوّن من 6 أرقام.';
      const result = await supabase.auth.mfa.challengeAndVerify({ factorId, code });
      if (result.error) {
        setCode('');
        throw result.error;
      }
      await onDone();
    });
  };
  return (
    <form onSubmit={submit} noValidate>
      <label htmlFor="code">الرمز من تطبيق المصادقة</label>
      <input
        id="code" className="code" dir="ltr" inputMode="numeric" autoComplete="one-time-code" autoFocus
        value={code} onChange={(e) => setCode(digitsOf(e.target.value).slice(0, 6))}
      />
      <Problem text={error} />
      <button className="primary" disabled={busy}>
        {busy ? 'جارٍ التحقق…' : 'تحقق'}
      </button>
      <button type="button" className="quiet" onClick={onCancel}>
        الدخول بحساب آخر
      </button>
    </form>
  );
}

export function Challenge(props: Next & { factorId: string; onCancel: () => void }) {
  return (
    <>
      <h1>التحقق الثنائي</h1>
      <p>افتح تطبيق المصادقة على هاتفك واكتب الرمز الظاهر لحساب مُثبَت.</p>
      <CodeForm {...props} />
    </>
  );
}

export function Enroll({ onDone, onCancel }: Next & { onCancel: () => void }) {
  const { busy, error, run } = useSubmit();
  const [factor, setFactor] = useState<{ id: string; qr: string; secret: string } | null>(null);

  const start = () =>
    run(async () => {
      // An attempt that was never finished would block a new one.
      const existing = await supabase.auth.mfa.listFactors();
      if (existing.error) throw existing.error;
      for (const old of existing.data.all.filter((f) => f.status === 'unverified')) {
        const removed = await supabase.auth.mfa.unenroll({ factorId: old.id });
        if (removed.error) throw removed.error;
      }
      const { data, error: failed } = await supabase.auth.mfa.enroll({
        factorType: 'totp', friendlyName: 'admin', issuer: 'Muthbat Admin',
      });
      if (failed) throw failed;
      setFactor({ id: data.id, qr: data.totp.qr_code, secret: data.totp.secret });
    });

  if (!factor) {
    return (
      <>
        <h1>فعّل التحقق الثنائي</h1>
        <p>لا تُفتح المنصة بكلمة المرور وحدها. ثبّت تطبيق مصادقة على هاتفك، مثل Google Authenticator، ثم ابدأ.</p>
        <Problem text={error} />
        <button className="primary" disabled={busy} onClick={() => void start()}>
          {busy ? 'جارٍ التجهيز…' : 'ابدأ التفعيل'}
        </button>
        <button className="quiet" onClick={onCancel}>
          الدخول بحساب آخر
        </button>
      </>
    );
  }
  return (
    <>
      <h1>امسح الرمز</h1>
      <p>امسح الصورة من تطبيق المصادقة، ثم اكتب الرمز الذي يظهر فيه.</p>
      <img className="qr" src={factor.qr} alt="رمز QR لتطبيق المصادقة" width="200" height="200" />
      <details>
        <summary>لا أستطيع مسح الصورة</summary>
        <p>أدخل هذا المفتاح يدويًا في التطبيق:</p>
        <code dir="ltr">{factor.secret}</code>
      </details>
      <CodeForm factorId={factor.id} onDone={onDone} onCancel={onCancel} />
    </>
  );
}
