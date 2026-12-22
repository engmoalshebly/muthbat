import { useCallback, useEffect, useRef, useState } from 'react';
import { api, type StaffMember } from './api';
import { Icon, IconBox } from './Icon';
import {
  countries, dateText, fullPhone, isUnprotected, matchStaff, roleNames, roleNotes, type Role, type StaffFilter,
} from './logic';
import { ReasonField, Sheet, type Fail } from './ui';

export function StaffScreen({ active, fail }: { active: boolean; fail: Fail }) {
  const [staff, setStaff] = useState<StaffMember[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<StaffMember | 'new' | null>(null);
  const [saved, setSaved] = useState<{ phone: string; name: string } | null>(null);
  const [filter, setFilter] = useState<StaffFilter>('all');
  const [search, setSearch] = useState('');
  const loaded = useRef(false);

  const load = useCallback(async () => {
    setError('');
    try {
      setStaff(await api.staff());
    } catch (e) {
      setError(fail(e));
    }
  }, [fail]);
  useEffect(() => {
    if (active || !loaded.current) void load();
    loaded.current = true;
  }, [active, load]);

  useEffect(() => {
    if (!saved) return;
    const timer = setTimeout(() => setSaved(null), 5000);
    return () => clearTimeout(timer);
  }, [saved]);

  const count = {
    all: staff?.length ?? 0,
    unprotected: staff?.filter(isUnprotected).length ?? 0,
    stopped: staff?.filter((m) => !m.active).length ?? 0,
  };
  const filters: [StaffFilter, string][] = [
    ['all', 'الكل'],
    ['unprotected', 'دون تحقق ثنائي'],
    ['stopped', 'موقوفون'],
  ];
  const shown = matchStaff(staff ?? [], filter, search);
  const number = (value: number) => (staff ? value : '–');

  return (
    <>
      <header className="title">
        <div>
          <h1 tabIndex={-1}>الموظفون</h1>
          <p>من يستطيع دخول المنصة، وبأي دور.</p>
        </div>
        <button className="primary" onClick={() => setEditing('new')}>
          <Icon name="add" /> إضافة موظف
        </button>
      </header>

      <section className="green hero" aria-label="ملخص الفريق">
        <div className="hero-main">
          <IconBox name="team" />
          <span>يستطيعون الدخول الآن</span>
          <strong>{number(count.all - count.stopped)}</strong>
        </div>
        <dl>
          <div>
            <dt>فعّلوا التحقق الثنائي</dt>
            <dd>{number(count.all - count.stopped - count.unprotected)}</dd>
          </div>
          <div>
            <dt>لم يفعّلوه بعد</dt>
            <dd>{number(count.unprotected)}</dd>
          </div>
          <div>
            <dt>موقوفون</dt>
            <dd>{number(count.stopped)}</dd>
          </div>
        </dl>
      </section>

      <div className="tools">
        <div className="search">
          <Icon name="search" />
          <input
            type="search" aria-label="بحث في الموظفين" placeholder="ابحث بالاسم أو رقم الهاتف"
            value={search} onChange={(e) => setSearch(e.target.value)}
          />
        </div>
        <div className="pills" role="group" aria-label="تصفية الموظفين">
          {filters.map(([value, label]) => (
            <button key={value} aria-pressed={filter === value} onClick={() => setFilter(value)}>
              {label} <span>{number(count[value])}</span>
            </button>
          ))}
        </div>
      </div>

      {error && (
        <p className="problem" role="alert">
          {error} <button onClick={() => void load()}>إعادة المحاولة</button>
        </p>
      )}
      {!staff && !error && <p role="status">جارٍ التحميل…</p>}
      {staff && shown.length === 0 && (
        <div className="card empty">
          <IconBox name="search" />
          <h2>لا يوجد موظف بهذه المواصفات</h2>
          <button
            className="soft"
            onClick={() => {
              setSearch('');
              setFilter('all');
            }}
          >
            عرض كل الموظفين
          </button>
        </div>
      )}
      {shown.length > 0 && (
        <div className="card list">
          <table>
            <thead>
              <tr>
                <th>الموظف</th>
                <th>الدور</th>
                <th>الدخول</th>
                <th>التحقق الثنائي</th>
                <th>آخر دخول</th>
                <th>
                  <span className="hidden">إجراء</span>
                </th>
              </tr>
            </thead>
            <tbody>
              {shown.map((m) => (
                <tr key={m.user_id} className={saved?.phone === m.phone ? 'saved' : ''}>
                  <td className="person">
                    <span className={`box ${m.active ? '' : 'muted'}`} aria-hidden="true">
                      {m.name.trim().charAt(0)}
                    </span>
                    <div>
                      <strong>{m.name}</strong> {m.is_me && <span className="tag">أنت</span>}
                      <bdi dir="ltr">+{m.phone}</bdi>
                    </div>
                  </td>
                  <td data-label="الدور">
                    <span className="role">
                      <Icon name={m.role} /> {roleNames[m.role]}
                    </span>
                  </td>
                  <td data-label="الدخول">
                    <span className={`tag ${m.active ? 'good' : 'bad'}`}>{m.active ? 'مسموح' : 'موقوف'}</span>
                  </td>
                  <td data-label="التحقق الثنائي">
                    <span className={`tag ${m.mfa ? 'good' : 'wait'}`}>{m.mfa ? 'مفعّل' : 'غير مفعّل'}</span>
                  </td>
                  <td data-label="آخر دخول" className="date">
                    {dateText(m.last_sign_in_at)}
                  </td>
                  <td className="do">
                    {!m.is_me && (
                      <button className="soft" onClick={() => setEditing(m)} aria-label={`تعديل ${m.name}`}>
                        تعديل
                      </button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
      <div className="notice" role="status">
        {saved && (
          <p>
            <Icon name="done" /> حُفظت بيانات {saved.name}
          </p>
        )}
      </div>
      {editing && (
        <StaffDialog
          member={editing === 'new' ? null : editing}
          fail={fail}
          onClose={(change) => {
            setEditing(null);
            if (change) {
              setSaved(change);
              void load();
            }
          }}
        />
      )}
    </>
  );
}

function StaffDialog({ member, fail, onClose }: {
  member: StaffMember | null;
  fail: Fail;
  onClose: (change: { phone: string; name: string } | null) => void;
}) {
  const [dial, setDial] = useState(countries[0].dial);
  const [phone, setPhone] = useState('');
  const [name, setName] = useState(member?.name ?? '');
  const [role, setRole] = useState<Role>(member?.role ?? 'support');
  const [active, setActive] = useState(member?.active ?? true);
  const [reason, setReason] = useState('');
  const number = member ? `+${member.phone}` : fullPhone(phone, dial);

  return (
    <Sheet
      icon={member ? 'edit' : 'add'}
      title={member ? 'تعديل موظف' : 'إضافة موظف'}
      note={member ? member.name : 'يلزم أن يكون له حساب في التطبيق برقم مخصص للإدارة.'}
      submit={member ? 'حفظ التعديل' : 'إضافة الموظف'}
      fail={fail}
      work={() => {
        if (!number) throw 'اكتب رقم هاتف صحيحًا ومكتملًا.';
        return api.setStaff({ phone: number, name, role, active, reason });
      }}
      onClose={(done) => onClose(done ? { phone: number!.slice(1), name } : null)}
    >
      {!member && (
        <>
          <label htmlFor="staff-phone">رقم الهاتف</label>
          <div className="phone">
            <input id="staff-phone" type="tel" dir="ltr" maxLength={24} value={phone} onChange={(e) => setPhone(e.target.value)} />
            <select aria-label="رمز الدولة" value={dial} onChange={(e) => setDial(e.target.value)}>
              {countries.map((c) => (
                <option key={c.dial} value={c.dial}>
                  {c.name} {c.dial}
                </option>
              ))}
            </select>
          </div>
        </>
      )}
      <label htmlFor="staff-name">الاسم</label>
      <input id="staff-name" maxLength={120} value={name} onChange={(e) => setName(e.target.value)} />
      <fieldset>
        <legend>الدور</legend>
        {(Object.keys(roleNames) as Role[]).map((value) => (
          <label key={value} className="choice">
            <IconBox name={value} />
            <span>
              <strong>{roleNames[value]}</strong>
              {roleNotes[value]}
            </span>
            <input type="radio" name="role" checked={role === value} onChange={() => setRole(value)} />
          </label>
        ))}
      </fieldset>
      {member && (
        <label className="check">
          <span>
            <strong>يستطيع دخول المنصة</strong>
            عند الإيقاف تُرفض طلباته فورًا.
          </span>
          <input type="checkbox" role="switch" checked={active} onChange={(e) => setActive(e.target.checked)} />
        </label>
      )}
      <ReasonField value={reason} onChange={setReason} />
    </Sheet>
  );
}
