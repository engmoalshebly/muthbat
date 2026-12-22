import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent, type ReactNode } from 'react';
import { buckets, dayName, full, longDayName, short, ticks, type Bucket } from './analytics';

// Time runs the way the page reads: the oldest day on the right, today on the left.

/** The drawn size, so text in a chart keeps its own on every screen. */
function useSize() {
  const ref = useRef<HTMLDivElement>(null);
  const [size, setSize] = useState([0, 0]);
  useEffect(() => {
    const watch = new ResizeObserver(([entry]) => setSize([Math.round(entry.contentRect.width), Math.round(entry.contentRect.height)]));
    watch.observe(ref.current!);
    return () => watch.disconnect();
  }, []);
  return [ref, ...size] as [typeof ref, number, number];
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

/** Follows the picked position and stays inside the chart. A small chart leaves `at` out and the tip takes its width. */
const Tip = ({ at, width, children }: { at?: number; width: number; children: ReactNode }) => (
  <div className="tip" role="status" style={at === undefined ? { width } : at > width / 2 ? { right: width - at + 12 } : { left: at + 12 }}>
    {children}
  </div>
);

export type Line = { name: string; tone: 'one' | 'two'; daily: number[] };

/** Days as they are, or weeks when there are ninety of them. */
const grouped = (daily: number[]) => buckets(daily, daily.length > 31 ? 7 : 1);
const spanName = (first: string, { from, to }: Bucket) =>
  from === to ? longDayName(first, from) : `${dayName(first, from)} – ${dayName(first, to)}`;

/** Two counts side by side for each day, on one axis. */
export function Pairs({ first, lines, label }: { first: string; lines: [Line, Line]; label: string }) {
  // It grows with its card, which may stand beside a taller one.
  const [box, width, height] = useSize();
  const bars = lines.map((l) => grouped(l.daily));
  const count = bars[0].length;
  const pad = { top: 12, right: 44, bottom: 30 };
  // Never a scale under four, so one entry does not fill the chart.
  const steps = ticks(Math.max(4, ...bars.flat().map((b) => b.n)));
  const top = steps[steps.length - 1];
  const slot = (width - pad.right) / count;
  const thick = Math.max(2, Math.min(16, slot * 0.38 - 1));
  const centre = (i: number) => width - pad.right - (i + 0.5) * slot;
  const y = (n: number) => pad.top + (1 - n / top) * (height - pad.top - pad.bottom);
  const [picked, handlers] = usePick(count, (at) => Math.floor((width - pad.right - at) / slot));
  // As many dates as fit, always with the first and the last.
  const dates = Math.min(count - 1, Math.max(1, Math.floor((width - 60) / 110)));
  const shown = [...new Set(Array.from({ length: dates + 1 }, (_, i) => Math.round((i * (count - 1)) / dates)))];
  return (
    <div className="plot tall" ref={box}>
      {width > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} {...handlers}>
          <rect className="hit" width={width} height={height} />
          {picked !== null && <rect className="band" x={centre(picked) - slot / 2} y={pad.top} width={slot} height={y(0) - pad.top} rx="4" />}
          {steps.map((s) => (
            <g key={s}>
              <line className={s ? 'grid' : 'grid base'} x1="0" x2={width - pad.right} y1={y(s)} y2={y(s)} />
              <text x={width - pad.right / 2} y={y(s) + 4}>{short(s)}</text>
            </g>
          ))}
          {shown.map((i) => (
            <text key={i} x={Math.min(width - 32, Math.max(34, centre(i)))} y={height - 6}>{dayName(first, bars[0][i].to)}</text>
          ))}
          {/* The first count stands on the right, where reading starts. */}
          {lines.map((l, side) => (
            <g key={l.name} className={`series ${l.tone}`}>
              {bars[side].map((b, i) => {
                const tall = b.n ? Math.max(3, y(0) - y(b.n)) : 0;
                const r = Math.min(4, thick / 2, tall);
                const left = side ? centre(i) - 1 - thick : centre(i) + 1;
                return tall ? (
                  <path key={b.from} className="column" d={`M${left} ${y(0)}v${-(tall - r)}q0 ${-r} ${r} ${-r}h${thick - 2 * r}q${r} 0 ${r} ${r}v${tall - r}z`} />
                ) : null;
              })}
            </g>
          ))}
        </svg>
      )}
      {picked !== null && (
        <Tip at={centre(picked)} width={width}>
          <span>{spanName(first, bars[0][picked])}</span>
          {lines.map((l, side) => (
            <p key={l.name}>
              <i className={`key ${l.tone}`} />
              <strong>{full(bars[side][picked].n)}</strong> {l.name}
            </p>
          ))}
        </Tip>
      )}
    </div>
  );
}

/** The shape of one count over the period, under its number. */
export function Spark({ first, daily, label }: { first: string; daily: number[]; label: string }) {
  const [box, width] = useSize();
  const points = grouped(daily);
  const height = 48;
  const most = Math.max(1, ...points.map((p) => p.n));
  const gap = (width - 10) / Math.max(1, points.length - 1);
  const x = (i: number) => width - 5 - i * gap;
  const y = (n: number) => 6 + (1 - n / most) * (height - 8);
  const [picked, handlers] = usePick(points.length, (at) => Math.round((width - 5 - at) / gap));
  const line = points.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)} ${y(p.n).toFixed(1)}`).join('');
  const last = points.length - 1;
  const dot = picked ?? last;
  return (
    <div className="plot" ref={box}>
      {width > 0 && (
        <svg width={width} height={height} role="img" aria-label={label} {...handlers}>
          <rect className="hit" width={width} height={height} />
          <g className="series one">
            <path className="area" d={`${line}L${x(last)} ${height}L${x(0)} ${height}Z`} />
            <path className="stroke" d={line} pathLength="1" />
            <circle cx={x(dot)} cy={y(points[dot].n)} r="4" />
          </g>
        </svg>
      )}
      {picked !== null && (
        <Tip width={width}>
          <span>{spanName(first, points[picked])}</span>
          <p><strong>{full(points[picked].n)}</strong></p>
        </Tip>
      )}
    </div>
  );
}

export type Bar = { key: string; name: string; n: number; text?: string; note?: string; tone?: 'one' | 'two' };

/** Named bars with their numbers written, longest possible bar = `whole`. One row alone has nothing to be compared with. */
export function Bars({ rows, whole }: { rows: Bar[]; whole?: number }) {
  const most = whole ?? Math.max(1, ...rows.map((r) => r.n));
  const alone = whole === undefined && rows.length === 1;
  return (
    <ul className="bars">
      {rows.map((r) => (
        <li key={r.key}>
          <span>{r.name}</span>
          <strong>{r.text ?? full(r.n)}</strong>
          {!alone && (
            <div className="track">
              <div className={`fill ${r.tone ?? 'one'}`} style={{ width: `${most ? (r.n / most) * 100 : 0}%` }} />
            </div>
          )}
          {r.note && <small>{r.note}</small>}
        </li>
      ))}
    </ul>
  );
}
