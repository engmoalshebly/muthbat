import { useEffect, useState, type FormEvent } from 'react';
import { supabase } from './api';
import { Icon } from './Icon';
import { countries, digitsOf, errorText, fullPhone, newPasswordProblem, passwordOf } from './logic';
import { checkRecoveryCode, RecoveryError, sendRecoveryCode, setNewPassword } from './recovery';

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
      setError(typeof e === 'string' ? e : e instanceof RecoveryError ? e.message : errorText(e));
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

type PhoneValue = { dial: string; phone: string };

function PhoneField({ value, onChange }: { value: PhoneValue; onChange: (value: PhoneValue) => void }) {
  return (
    <>
      <label htmlFor="phone">رقم الهاتف</label>
      <div className="phone">
        <input
          id="phone" type="tel" dir="ltr" autoComplete="username" maxLength={24}
          value={value.phone} onChange={(e) => onChange({ ...value, phone: e.target.value })} autoFocus
        />
        <select aria-label="رمز الدولة" value={value.dial} onChange={(e) => onChange({ ...value, dial: e.target.value })}>
          {countries.map((c) => (
            <option key={c.dial} value={c.dial}>
              {c.name} {c.dial}
            </option>
          ))}
        </select>
      </div>
    </>
  );
}

function PasswordField(props: {
  id: string; label: string; value: string; onChange: (value: string) => void; autoComplete: string; autoFocus?: boolean;
}) {
  const [visible, setVisible] = useState(false);
  return (
    <>
      <label htmlFor={props.id}>{props.label}</label>
      <div className="with-button">
        <input
          id={props.id} type={visible ? 'text' : 'password'} dir="ltr" autoComplete={props.autoComplete} maxLength={128}
          value={props.value} onChange={(e) => props.onChange(e.target.value)} autoFocus={props.autoFocus}
        />
        <button
          type="button" aria-label={visible ? 'إخفاء كلمة المرور' : 'إظهار كلمة المرور'}
          onClick={() => setVisible(!visible)}
        >
          <Icon name={visible ? 'hide' : 'show'} />
        </button>
      </div>
    </>
  );
}

/** Digits are tried as 0-9 first, as the app does, then as typed for an older password. */
async function signIn(phone: string, typed: string) {
  let result = await supabase.auth.signInWithPassword({ phone, password: passwordOf(typed) });
  if (result.error?.code === 'invalid_credentials' && passwordOf(typed) !== typed) {
    result = await supabase.auth.signInWithPassword({ phone, password: typed });
  }
  if (result.error) throw result.error;
}

export function Login({ notice, onDone }: Next & { notice?: string }) {
  const [message, setMessage] = useState(notice);
  const [recovering, setRecovering] = useState(false);
  const [number, setNumber] = useState<PhoneValue>({ dial: countries[0].dial, phone: '' });
  const field = { number, setNumber, onDone };
  if (recovering) {
    return (
      <Recover
        {...field}
        onBack={(text) => {
          setMessage(text);
          setRecovering(false);
        }}
      />
    );
  }
  return <PasswordForm {...field} notice={message} onForgot={() => setRecovering(true)} />;
}

type NumberProps = Next & { number: PhoneValue; setNumber: (value: PhoneValue) => void };

function PasswordForm({ number, setNumber, notice, onDone, onForgot }: NumberProps & { notice?: string; onForgot: () => void }) {
  const { busy, error, run } = useSubmit(notice);
  const [password, setPassword] = useState('');

  const submit = (event: FormEvent) => {
    event.preventDefault();
    void run(async () => {
      const phone = fullPhone(number.phone, number.dial);
      if (!phone) throw 'اكتب رقم هاتف صحيحًا ومكتملًا.';
      if (!password) throw 'اكتب كلمة المرور.';
      await signIn(phone, password);
      await onDone();
    });
  };

  return (
    <form onSubmit={submit} noValidate>
      <h1>تسجيل الدخول</h1>
      <p>أدخل رقم هاتفك وكلمة المرور لفتح منصة الإدارة.</p>
      <PhoneField value={number} onChange={setNumber} />
      <PasswordField
        id="password" label="كلمة المرور" autoComplete="current-password" value={password} onChange={setPassword}
      />
      <Problem text={error} />
      <button className="primary" disabled={busy}>
        {busy ? 'جارٍ الدخول…' : 'تسجيل الدخول'}
      </button>
      <button type="button" className="quiet" disabled={busy} onClick={onForgot}>
        نسيت كلمة المرور؟
      </button>
    </form>
  );
}

/** A new password by a WhatsApp code. The second step of the sign-in still follows. */
function Recover({ number, setNumber, onDone, onBack }: NumberProps & { onBack: (notice?: string) => void }) {
  const { busy, error, run } = useSubmit();
  const [sent, setSent] = useState<{ phone: string; challengeId: string } | null>(null);
  const [code, setCode] = useState('');
  const [codeAccepted, setCodeAccepted] = useState(false);
  const [password, setPassword] = useState('');
  const [repeated, setRepeated] = useState('');
  const [wait, setWait] = useState(0);

  // The server sends one code a minute to a number.
  useEffect(() => {
    if (!wait) return;
    const timer = setTimeout(() => setWait(wait - 1), 1000);
    return () => clearTimeout(timer);
  }, [wait]);

  const send = () =>
    run(async () => {
      const phone = sent?.phone ?? fullPhone(number.phone, number.dial);
      if (!phone) throw 'اكتب رقم هاتف صحيحًا ومكتملًا.';
      const challengeId = await sendRecoveryCode(phone);
      setCode('');
      setSent({ phone, challengeId });
      setWait(60);
    });

  const check = () =>
    run(async () => {
      if (code.length !== 6) throw 'اكتب الرمز المكوّن من 6 أرقام.';
      await checkRecoveryCode({ ...sent!, code });
      setCodeAccepted(true);
    });

  const save = () =>
    run(async () => {
      const problem = newPasswordProblem(password, repeated);
      if (problem) throw problem;
      try {
        await setNewPassword({ ...sent!, code, password: passwordOf(password) });
      } catch (e) {
        if (!(e instanceof RecoveryError)) throw e;
        if (e.code === 'sessions_not_revoked') {
          return onBack('تغيّرت كلمة المرور، لكن تعذر إخراج الأجهزة الأخرى. سجّل الدخول بالكلمة الجديدة، ثم غيّرها من التطبيق.');
        }
        // The code ran out while the password was being typed.
        if (e.code === 'invalid_otp') {
          setCode('');
          setCodeAccepted(false);
        }
        throw e;
      }
      try {
        await signIn(sent!.phone, password);
      } catch {
        return onBack('تغيّرت كلمة المرور. سجّل الدخول بالكلمة الجديدة.');
      }
      await onDone();
    });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    void (!sent ? send() : codeAccepted ? save() : check());
  };
  const back = (
    <button type="button" className="quiet" disabled={busy} onClick={() => onBack()}>
      العودة إلى تسجيل الدخول
    </button>
  );

  if (!sent) {
    return (
      <form onSubmit={submit} noValidate>
        <h1>استعادة كلمة المرور</h1>
        <p>أدخل رقم حسابك، ونرسل إليه رمزًا على واتساب.</p>
        <PhoneField value={number} onChange={setNumber} />
        <Problem text={error} />
        <button className="primary" disabled={busy}>
          {busy ? 'جارٍ الإرسال…' : 'إرسال الرمز'}
        </button>
        {back}
      </form>
    );
  }
  if (!codeAccepted) {
    return (
      <form key="code" onSubmit={submit} noValidate>
        <h1>رمز واتساب</h1>
        <p>
          أرسلنا رمزًا من 6 أرقام إلى <bdi dir="ltr">{sent.phone}</bdi>. يبقى صالحًا 5 دقائق.
        </p>
        <label htmlFor="recovery-code">الرمز</label>
        <input
          id="recovery-code" className="code" dir="ltr" inputMode="numeric" autoComplete="one-time-code" autoFocus
          value={code} onChange={(e) => setCode(digitsOf(e.target.value).slice(0, 6))}
        />
        <Problem text={error} />
        <button className="primary" disabled={busy}>
          {busy ? 'لحظة…' : 'تحقق'}
        </button>
        <button type="button" className="quiet" disabled={busy || wait > 0} onClick={() => void send()}>
          {wait ? `رمز جديد بعد ${wait} ث` : 'إرسال رمز جديد'}
        </button>
        {back}
      </form>
    );
  }
  return (
    <form key="password" onSubmit={submit} noValidate>
      <h1>كلمة مرور جديدة</h1>
      <p>8 أحرف أو أرقام على الأقل. سيخرج حسابك من كل الأجهزة الأخرى.</p>
      <input type="hidden" autoComplete="username" value={sent.phone} readOnly />
      <PasswordField
        id="new-password" label="كلمة المرور الجديدة" autoComplete="new-password" autoFocus
        value={password} onChange={setPassword}
      />
      <PasswordField
        id="repeat-password" label="اكتبها مرة أخرى" autoComplete="new-password" value={repeated} onChange={setRepeated}
      />
      <Problem text={error} />
      <button className="primary" disabled={busy}>
        {busy ? 'جارٍ الحفظ…' : 'حفظ والدخول'}
      </button>
      {back}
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
