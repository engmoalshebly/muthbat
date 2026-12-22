import { useCallback, useState } from 'react';
import { api, type SupportRequest } from './api';
import { Icon, IconBox } from './Icon';
import { dateText, kindNames, waitText } from './logic';
import { Actions, Empty, Pills, Problem, Refresh, Sheet, useLoad, useNotice, type Fail, type ScreenProps } from './ui';

export function SupportScreen({ active, fail, openPerson, changed }: ScreenProps & {
  openPerson: (id: string) => void;
  changed: () => void;
}) {
  const [view, setView] = useState<'open' | 'closed'>('open');
  const read = useCallback(() => api.support(view === 'closed'), [view]);
  const { data, setData, error, busy, load } = useLoad(read, active, fail);
  const [answering, setAnswering] = useState<SupportRequest | null>(null);
  const [notice, notify] = useNotice();

  return (
    <>
      <Actions active={active}>
        <Refresh busy={busy} onClick={() => void load()} />
      </Actions>
      <Pills
        label="حالة الطلبات" value={view}
        options={[['open', 'مفتوحة'], ['closed', 'مغلقة']]}
        onChange={(v) => {
          if (v !== view) setData(null);
          setView(v);
        }}
      />
      <Problem text={error} retry={() => void load()} />
      {!data && !error && <p role="status">جارٍ التحميل…</p>}
      {data?.length === 0 && (
        <Empty icon="support" title={view === 'open' ? 'لا توجد طلبات مفتوحة' : 'لا توجد طلبات مغلقة'} note="تصل الطلبات من صفحة الدعم في التطبيق." />
      )}
      <div className="requests">
        {data?.map((r) => (
          <article key={r.id} className="card request">
            <header>
              <span className="box" aria-hidden="true">{(r.name ?? '؟').trim().charAt(0)}</span>
              <div>
                <button className="name" onClick={() => openPerson(r.user_id)}>{r.name ?? 'مستخدم بلا اسم'}</button>
                <bdi dir="ltr">{r.phone ? `+${r.phone}` : ''}</bdi>
              </div>
              <span className="tag">{kindNames[r.kind] ?? r.kind}</span>
            </header>
            <p className="said">{r.message || 'لم يكتب المستخدم رسالة.'}</p>
            {r.response && <p className="said answer">{r.response}</p>}
            <footer>
              <time dateTime={r.created_at}>
                {view === 'open' ? waitText(r.created_at) : `أُغلق ${dateText(r.handled_at)}`}
              </time>
              {view === 'open' && (
                <button className="soft" onClick={() => setAnswering(r)}>
                  <Icon name="reply" /> {r.response ? 'متابعة الرد' : 'الرد'}
                </button>
              )}
            </footer>
          </article>
        ))}
      </div>
      {notice}
      {answering && (
        <AnswerSheet
          request={answering} fail={fail}
          onClose={(done) => {
            setAnswering(null);
            if (!done) return;
            notify('حُفظ الرد، وسيصل إشعار إلى صاحب الطلب');
            void load();
            changed();
          }}
        />
      )}
    </>
  );
}

function AnswerSheet({ request, fail, onClose }: {
  request: SupportRequest;
  fail: Fail;
  onClose: (done: boolean) => void;
}) {
  const [text, setText] = useState('');
  const [close, setClose] = useState(true);
  return (
    <Sheet
      icon="reply" title="الرد على الطلب" note={request.name ?? undefined} fail={fail} onClose={onClose}
      submit={text.trim() ? (close ? 'إرسال وإغلاق' : 'إرسال الرد') : 'إغلاق الطلب'}
      work={() => {
        if (!text.trim() && !(close && request.response)) throw 'اكتب الرد أولًا.';
        return api.answerSupport(request.id, text, close);
      }}
    >
      <p className="said">{request.message || 'لم يكتب المستخدم رسالة.'}</p>
      {request.response && <p className="said answer">{request.response}</p>}
      {request.kind !== 'support' && (
        <p className="hint">
          <IconBox name="alert" tone="warning" /> الرد هنا لا ينفّذ {kindNames[request.kind]}. نفّذه أولًا ثم أخبر صاحبه.
        </p>
      )}
      <label htmlFor="answer">الرد</label>
      <textarea id="answer" rows={6} maxLength={4000} value={text} onChange={(e) => setText(e.target.value)} />
      <label className="check">
        <span>
          <strong>إغلاق الطلب بعد الرد</strong>
          إن كنت تنتظر جوابًا من المستخدم فأبقه مفتوحًا.
        </span>
        <input type="checkbox" role="switch" checked={close} onChange={(e) => setClose(e.target.checked)} />
      </label>
    </Sheet>
  );
}
