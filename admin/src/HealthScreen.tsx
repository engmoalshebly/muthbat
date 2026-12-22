import { useState } from 'react';
import { api } from './api';
import { Icon, IconBox } from './Icon';
import { alertNames, checkNames, countText, jobNames, sizeText, timeText, waitText, type Role } from './logic';
import { Actions, Problem, Refresh, useLoad, useNotice, type ScreenProps } from './ui';

export function HealthScreen({ active, fail, role, changed }: ScreenProps & { role: Role; changed: () => void }) {
  const { data: h, error, busy, load } = useLoad(api.health, active, fail);
  const [retrying, setRetrying] = useState(false);
  const [problem, setProblem] = useState('');
  const [notice, notify] = useNotice();

  const retry = async () => {
    setRetrying(true);
    setProblem('');
    try {
      const { retried, closed } = await api.retryNotifications();
      notify(retried ? `أُعيدت جدولة ${countText(retried, 'إشعار', 'إشعارين', 'إشعارات')}، وتصل خلال دقائق` : `لا جديد لإرساله. أُغلق ${countText(closed, 'إشعار قديم', 'إشعاران قديمان', 'إشعارات قديمة', 'إشعارًا قديمًا')}`);
      void load();
      changed();
    } catch (e) {
      setProblem(fail(e));
    } finally {
      setRetrying(false);
    }
  };

  const issues = h ? h.integrity.reduce((n, i) => n + i.open, 0) : 0;
  const badJobs = h?.jobs.filter((j) => j.status === 'failed' || j.late).length ?? 0;
  const fine = h && !issues && !badJobs && !h.alerts.length && !h.failed.count;
  return (
    <>
      <Actions active={active}>
        <Refresh busy={busy} onClick={() => void load()} />
      </Actions>
      <Problem text={error} retry={() => void load()} />
      <Problem text={problem} />
      {!h && !error && <p role="status">جارٍ التحميل…</p>}
      {h && (
        <>
          <section className="green hero" aria-label="الملخص">
            <div className="hero-main">
              <IconBox name={fine ? 'done' : 'alert'} />
              <span>الحالة الآن</span>
              <strong>{fine ? 'كل شيء يعمل' : 'يحتاج مراجعة'}</strong>
            </div>
            <dl>
              <div><dt>آخر قراءة</dt><dd>{timeText(h.checked_at)}</dd></div>
              <div><dt>إشعارات أُرسلت اليوم</dt><dd>{h.notifications.sent_today.toLocaleString('en-US')}</dd></div>
              <div><dt>قاعدة البيانات</dt><dd>{sizeText(h.database_bytes)}</dd></div>
              <div><dt>الملفات</dt><dd>{sizeText(h.storage_bytes)}</dd></div>
            </dl>
          </section>
          {h.alerts.length > 0 && (
            <section className="day">
              <h2>تنبيهات مفتوحة</h2>
              <ul className="card rows">
                {h.alerts.map((a) => (
                  <li key={a.kind}>
                    <IconBox name="alert" tone="warning" />
                    <div><strong>{alertNames[a.kind] ?? a.kind}</strong><span>{waitText(a.since)}</span></div>
                  </li>
                ))}
              </ul>
            </section>
          )}
          <div className="columns">
            <section className="day">
              <h2>سلامة الأرصدة</h2>
              <ul className="card rows">
                {h.integrity.map((i) => (
                  <li key={i.check}>
                    <div><strong>{checkNames[i.check] ?? i.check}</strong></div>
                    <span className={`tag ${i.open ? 'bad' : 'good'}`}>{i.open ? countText(i.open, 'خلل', 'خللان', 'أخطاء') : 'سليم'}</span>
                  </li>
                ))}
              </ul>
              {issues > 0 && <p>لا تُصلح الأرصدة من هنا. أرسل اسم الفحص إلى المسؤول التقني.</p>}
            </section>
            <section className="day">
              <h2>الإشعارات</h2>
              <ul className="card rows">
                <li>
                  <div><strong>تنتظر الإرسال</strong>{h.notifications.oldest_waiting_at && <span>{h.notifications.waiting > 1 && 'أقدمها '}{waitText(h.notifications.oldest_waiting_at)}</span>}</div>
                  <span>{h.notifications.waiting.toLocaleString('en-US')}</span>
                </li>
                <li><div><strong>مجدولة لوقت لاحق</strong></div><span>{h.notifications.later.toLocaleString('en-US')}</span></li>
                <li>
                  <div>
                    <strong>تعذر إرسالها</strong>
                    {h.failed.count > 0 && <span>{h.failed.recent} منها خلال يوم، وآخرها {waitText(h.failed.latest_at)}</span>}
                    {h.failed.last_error && <span className="line"><bdi dir="ltr">{h.failed.last_error}</bdi></span>}
                  </div>
                  <span className={`tag ${h.failed.count ? 'bad' : 'good'}`}>{h.failed.count || 'لا يوجد'}</span>
                </li>
              </ul>
              {role === 'owner' && h.failed.count > 0 && (
                <>
                  <button className="soft start" disabled={retrying} onClick={() => void retry()}>
                    <Icon name="refresh" /> {retrying ? 'جارٍ التنفيذ…' : 'إعادة إرسال ما تعذر اليوم'}
                  </button>
                  <p>ما مضى عليه أكثر من يوم يُغلق دون إرسال، حتى لا يصل تذكير متأخر.</p>
                </>
              )}
            </section>
          </div>
          <section className="day">
            <h2>المهام المجدولة</h2>
            <div className="card list">
              <table>
                <thead><tr><th>المهمة</th><th>آخر تشغيل</th><th>فشل خلال 24 ساعة</th><th>الحالة</th></tr></thead>
                <tbody>
                  {h.jobs.map((j) => (
                    <tr key={j.name}>
                      <td data-label="المهمة"><strong>{jobNames[j.name] ?? j.name}</strong></td>
                      <td data-label="آخر تشغيل" className="date">{j.at ? waitText(j.at) : 'لم تعمل بعد'}</td>
                      <td data-label="فشل خلال 24 ساعة">{j.failures}</td>
                      <td data-label="الحالة">
                        <span className={`tag ${j.status === 'failed' || j.late ? 'bad' : j.at ? 'good' : ''}`}>
                          {j.late ? 'متأخرة' : j.status === 'failed' ? 'فشلت' : j.at ? 'تعمل' : 'بانتظار أول موعد'}
                        </span>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}
      {notice}
    </>
  );
}
