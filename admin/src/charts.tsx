import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent, type ReactNode } from 'react';
import { buckets, dayName, full, longDayName, short, ticks } from './analytics';

// Time runs the way the page reads: the oldest day on the right, today on the left.

/** The drawn width, so text in a chart keeps its size on every screen. */
function useWidth() {
  const ref = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(0);
  useEffect(() => {
    const watch = new ResizeObserver(([entry]) => setWidth(Math.round(entry.contentRect.width)));
    watch.observe(ref.current!);
    return () => watch.disconnect();
  }, []);
  return [ref, width] as const;
}

/** One position at a time, by pointer or by the arrow keys. */
function usePick(count: number, indexAt: (x: number) => number) {
  const [picked, setPicked] = useState<number | null>(null);
  const clamp = (i: number) => Math.min(count - 1, Math.max(0, i));
  const move = (e: PointerEvent<SVGSVGElement>) =>
    setPicked(clamp(indexAt(e.clientX - e.currentTarget.getBoundingClientRect().left)));
  const handlers = {
    tabIndex: 0,
    onPointerMove: move,
    onPointerDown: move,
    onPointerLeave: () => setPicked(null),
    onFocus: (e: { currentTarget: Element }) => e.currentTarget.matches(':focus-visible') && setPicked(count - 1),
    onBlur: () => setPicked(null),
    onKeyDown: (e: KeyboardEvent) => {
      const step = { ArrowLeft: 1, ArrowRight: -1 }[e.key];
      if (e.key === 'Escape') setPicked(null);
      if (!step) return;
      e.preventDefault();
      setPicked((i) => clamp((i ?? count - 1) + step));
    },
  };
  return [picked !== null && picked < count ? picked : null, handlers] as const;
}

/** Follows the picked position and stays inside the chart. */
const Tip = ({ at, width, children }: { at: number; width: number; children: ReactNode }) => (
  <div className="tip" role="status" style={at > width / 2 ? { right: width - at + 12 } : { left: at + 12 }}>
    {children}
  </div>
);

export type Line = { name: string; tone: 'one' | 'two'; daily: number[] };

/** Two counts over the same days, on one axis. */
export function Trend({ first, lines, label }: { first: string; lines: Line[]; label: string }) {
  const [box, width] = useWidth();
  const count = lines[0].daily.length;
  const height = 268;
  const pad = { top: 12, right: 44, bottom: 30, left: 12 };
  const steps = ticks(Math.max(...lines.flatMap((l) => l.daily)));
  const top = steps[steps.length - 1];
  const gap = (width - pad.left - pad.right) / Math.max(1, count - 1);
  const x = (i: number) => width - pad.right - i * gap;
  const y = (n: number) => pad.top + (1 - n / top) * (height - pad.top - pad.bottom);
  const [picked, handlers] = usePick(count, (at) => Math.round((width - pad.right - at) / gap));
  const path = (daily: number[]) => daily.map((n, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)} ${y(n).toFixed(1)}`).join('');
  // As many dates as fit, always with the first and the last.
  const dates = Math.min(count - 1, Math.max(1, Math.floor((width - 60) / 110)));
  const shown = [...new Set(Array.from({ length: dates + 1 }, (_, i) => Math.round((i * (count - 1)) / dates)))];
  return (
    <div className="plot" ref={box}>
      {width > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} {...handlers}>
          {steps.map((s) => (
            <g key={s}>
              <line className={s ? 'grid' : 'grid base'} x1={pad.left} x2={width - pad.right} y1={y(s)} y2={y(s)} />
              <text x={width - pad.right / 2} y={y(s) + 4}>{short(s)}</text>
            </g>
          ))}
          {shown.map((i) => (
            <text key={i} x={Math.min(width - 32, Math.max(34, x(i)))} y={height - 6}>{dayName(first, i)}</text>
          ))}
          {lines.map((l) => (
            <g key={l.name} className={`series ${l.tone}`}>
              <path className="area" d={`${path(l.daily)}L${x(count - 1)} ${y(0)}L${x(0)} ${y(0)}Z`} />
              <path className="stroke" d={path(l.daily)} pathLength="1" />
              <circle cx={x(count - 1)} cy={y(l.daily[count - 1])} r="4.5" />
            </g>
          ))}
          {picked !== null && (
            <>
              <line className="cross" x1={x(picked)} x2={x(picked)} y1={pad.top} y2={y(0)} />
              {lines.map((l) => (
                <g key={l.name} className={`series ${l.tone}`}>
                  <circle cx={x(picked)} cy={y(l.daily[picked])} r="5" />
                </g>
              ))}
            </>
          )}
        </svg>
      )}
      {picked !== null && (
        <Tip at={x(picked)} width={width}>
          <span>{longDayName(first, picked)}</span>
          {lines.map((l) => (
            <p key={l.name}>
              <i className={`key ${l.tone}`} />
              <strong>{full(l.daily[picked])}</strong> {l.name}
            </p>
          ))}
        </Tip>
      )}
    </div>
  );
}

/** Small columns under a number: its days, or its weeks when there are ninety. */
export function Columns({ first, daily, label }: { first: string; daily: number[]; label: string }) {
  const [box, width] = useWidth();
  const bars = buckets(daily, daily.length > 31 ? 7 : 1);
  const height = 56;
  const most = Math.max(1, ...bars.map((b) => b.n));
  const slot = width / bars.length;
  const thick = Math.min(24, Math.max(2, slot - 2));
  const [picked, handlers] = usePick(bars.length, (at) => Math.floor((width - at) / slot));
  const centre = (i: number) => width - (i + 0.5) * slot;
  const one = picked === null ? null : bars[picked];
  return (
    <div className="plot" ref={box}>
      {width > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} {...handlers}>
          <rect className="hit" width={width} height={height} />
          <line className="grid base" x1="0" x2={width} y1={height - 0.5} y2={height - 0.5} />
          {bars.map((b, i) => {
            const tall = b.n ? Math.max(3, (b.n / most) * (height - 4)) : 0;
            const r = Math.min(4, thick / 2, tall);
            const left = centre(i) - thick / 2;
            return tall ? (
              <path
                key={b.from} className={`column ${picked === null || picked === i ? '' : 'dim'}`}
                d={`M${left} ${height - 1}v${-(tall - r)}q0 ${-r} ${r} ${-r}h${thick - 2 * r}q${r} 0 ${r} ${r}v${tall - r}z`}
              />
            ) : null;
          })}
        </svg>
      )}
      {one && picked !== null && (
        <Tip at={centre(picked)} width={width}>
          <span>{one.from === one.to ? longDayName(first, one.from) : `${dayName(first, one.from)} – ${dayName(first, one.to)}`}</span>
          <p><strong>{full(one.n)}</strong></p>
        </Tip>
      )}
    </div>
  );
}

export type Bar = { key: string; name: string; n: number; text?: string; note?: string; tone?: 'one' | 'two' };

/** Named bars with their numbers written, longest possible bar = `whole`. */
export function Bars({ rows, whole }: { rows: Bar[]; whole?: number }) {
  const most = whole ?? Math.max(1, ...rows.map((r) => r.n));
  return (
    <ul className="bars">
      {rows.map((r) => (
        <li key={r.key}>
          <span>{r.name}</span>
          <strong>{r.text ?? full(r.n)}</strong>
          <div className="track">
            <div className={`fill ${r.tone ?? 'one'}`} style={{ width: `${most ? (r.n / most) * 100 : 0}%` }} />
          </div>
          {r.note && <small>{r.note}</small>}
        </li>
      ))}
    </ul>
  );
}
