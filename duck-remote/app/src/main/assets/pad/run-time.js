// How long the duck can still go. It reports only its voltage, so the pace is learned from how fast that falls.
import {t} from './words.js';
import {batteryShare} from './battery.js';

const MINUTE_MS = 60_000;
const GAP_MS = 2 * MINUTE_MS;   // After a longer silence the duck may have been charged or switched off.
const CHARGED_SHARE = 0.1;      // A jump up by this much means another battery or a charger.
const MIN_POINTS = 10, MAX_POINTS = 30; // Minutes looked at: fewer tell nothing, older ones are another way of driving.
const MIN_DROP = 0.03;          // Of a full pack. Less may just be the voltage swaying.
const SHORTEST_FULL = 15, LONGEST_FULL = 600; // Minutes a full pack may last; anything else is a bad reading.
const NEW_WEIGHT = 0.3;
const STEADY_PART = 1 / 3;      // Each half of the time must fall at least this much of the whole pace: a single drop is only the duck starting to walk.

const median = values => [...values].sort((a, b) => a - b)[Math.floor(values.length / 2)];
/** Change per minute of the straight line through the points. */
function slopeOf(points) {
  const mean = pick => points.reduce((sum, point) => sum + pick(point), 0) / points.length;
  const at = mean(point => point.at), share = mean(point => point.share);
  const spread = points.reduce((sum, point) => sum + (point.at - at) ** 2, 0);
  return points.reduce((sum, point) => sum + (point.at - at) * (point.share - share), 0) / spread * MINUTE_MS;
}
const isLikely = minutes => minutes >= SHORTEST_FULL && minutes <= LONGEST_FULL;

export class RunTime {
  #full; #onLearned; #points = []; #minute = []; #minuteAt = 0; #lastAt = 0;
  /** @param {string|number} full minutes a full pack lasts, learned before @param {(minutes:number)=>void} onLearned */
  constructor(full, onLearned) {
    this.#full = isLikely(Number(full)) ? Number(full) : null;
    this.#onLearned = onLearned;
  }
  report(voltage, now) {
    const share = batteryShare(voltage);
    if (share === null) return;
    if (now - this.#lastAt > GAP_MS || now < this.#lastAt) this.#restart(now);
    this.#lastAt = now;
    if (now - this.#minuteAt >= MINUTE_MS && this.#minute.length) this.#closeMinute(now);
    this.#minute = [...this.#minute, share];
  }
  /** Minutes left, or null while the pace is not known yet. */
  get minutesLeft() {
    const share = this.#points[this.#points.length - 1]?.share ?? (this.#minute.length ? median(this.#minute) : null);
    return this.#full === null || share === null ? null : Math.min(1, Math.max(0, share)) * this.#full;
  }
  #restart(now) {
    this.#points = [];
    this.#minute = [];
    this.#minuteAt = now;
  }
  #closeMinute(now) {
    const point = {at: this.#minuteAt, share: median(this.#minute)};
    const last = this.#points[this.#points.length - 1];
    const isCharged = last && point.share - last.share > CHARGED_SHARE;
    this.#points = [...(isCharged ? [] : this.#points), point].slice(-MAX_POINTS);
    this.#minute = [];
    this.#minuteAt = now;
    this.#learn();
  }
  #learn() {
    if (this.#points.length < MIN_POINTS) return;
    const pace = -slopeOf(this.#points), middle = Math.floor(this.#points.length / 2);
    const isSteady = [this.#points.slice(0, middle), this.#points.slice(middle)].every(half => -slopeOf(half) >= pace * STEADY_PART);
    if (!isSteady) return;
    const minutes = this.#points[this.#points.length - 1].at - this.#points[0].at;
    if (pace * minutes / MINUTE_MS < MIN_DROP || !isLikely(1 / pace)) return;
    const next = Math.round(this.#full === null ? 1 / pace : this.#full * (1 - NEW_WEIGHT) + NEW_WEIGHT / pace);
    if (next === this.#full) return;
    this.#full = next;
    this.#onLearned(next);
  }
}

/** The time in words, in steps that do not promise more than is known; '' when unknown. */
export function leftText(minutes) {
  if (minutes === null) return '';
  const step = minutes >= 60 ? 10 : 5;
  const rounded = Math.max(5, Math.round(minutes / step) * step);
  if (rounded < 60) return t('约{0}分', rounded);
  return rounded % 60 === 0 ? t('约{0}小时', rounded / 60) : t('约{0}小时{1}分', Math.floor(rounded / 60), rounded % 60);
}
