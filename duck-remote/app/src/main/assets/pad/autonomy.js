// The duck walking by itself: exploring, chasing a laser dot or following a person.
// Letting go of the sticks does not end any of these, and neither does closing the app.
// Each needs its own stop command, whoever started it (phone, computer or gamepad).

const PATH = '/api/mobile/behavior';
const START_TIMEOUT_MS = 15000;
const STOP_TIMEOUT_MS = 8000;
const CHECK_TIMEOUT_MS = 4000;
const LIVE = ['explore', 'laser', 'person'];
const isMissing = error => error.status === 404; // Older duck software cannot walk by itself.

export class Autonomy {
  #api;
  #starting = null;    // The running start, which never rejects; null when none runs.
  #stops = 0;
  #hasStarted = false; // Started here, and the duck's own report has not shown it yet.
  #owesStop = false;   // The app left the screen and the duck has not confirmed that it stopped.
  /** 'explore' | 'laser' | 'person' | 'none' as last heard, or null while the duck has never said. */
  active = null;
  /** False when the duck was walking by itself and has stopped reporting since. */
  isCertain = true;

  /** @param {(path: string, body: object, options: object) => Promise<object>} api */
  constructor(api) { this.#api = api; }

  get isLive() { return LIVE.includes(this.active); }
  get mayWalk() { return this.isLive || this.#hasStarted || this.#starting !== null; }

  /** Takes over what the duck reports; anything but a clear answer keeps an earlier warning alive. */
  report(active) {
    this.isCertain = active === 'none' || LIVE.includes(active);
    if (this.isCertain) this.active = active;
    else if (!this.isLive) { this.active = null; this.isCertain = true; }
    if (active === 'person') this.#hasStarted = false; // From here on the reports tell.
  }

  /** Resolves to '' when following can start, else to the reason why not. */
  async whyNotFollow() {
    let reply;
    try { reply = await this.#ask('status', CHECK_TIMEOUT_MS); } catch (error) {
      if (isMissing(error)) return '鸭子的软件太旧，还不会跟人走';
      throw error;
    }
    if (LIVE.includes(reply.active)) return '鸭子正在自己走，先按停止';
    if (reply.person?.available === true) return '';
    const reason = reply.person?.reason || '鸭子现在不能跟随';
    return reason.includes('进入运动模式') ? '先按“起立/启停”，等鸭子站好' : reason;
  }

  /** Resolves to false when a stop came in between; that stop then sees to it that the duck stands. */
  async follow() {
    if (this.#starting) throw new Error('正在启动跟随');
    const stops = this.#stops;
    const start = this.#ask('person', START_TIMEOUT_MS);
    this.#starting = start.then(() => {}, () => {});
    let failure = null;
    try {
      const reply = await start;
      if (stops === this.#stops) this.report(reply.active);
      this.#hasStarted = stops === this.#stops;
    } catch (error) { failure = error; }
    this.#starting = null;
    if (this.#owesStop) this.settle();
    if (stops !== this.#stops) return false;
    if (!failure) return true;
    // A lost reply may still have started it.
    try { await this.#sendStop(); } catch { throw new Error('也没确认停下，请先扶住它'); }
    throw failure;
  }

  /** Ends whatever the duck does by itself. Rejects when it may still be walking. */
  async stop() {
    this.#stops++;
    if (this.#starting) {
      // This stop may overtake the start, so only one sent after the start has ended counts.
      await Promise.allSettled([this.#sendStop(), this.#starting]);
      return this.#sendStop();
    }
    if (this.mayWalk || this.#owesStop) return this.#sendStop();
    // Nothing known to be running. Look again, as the computer may have started something just now.
    let active;
    try { ({active} = await this.#ask('status', CHECK_TIMEOUT_MS)); } catch (error) {
      if (isMissing(error)) return;
    }
    if (active !== 'none') await this.#sendStop();
  }

  /** The app is leaving the screen: nobody could press stop any more, so following ends. */
  leave() {
    if (!this.#starting && !this.#hasStarted && this.active !== 'person') return;
    this.#stops++;
    this.#hasStarted = false;
    this.active = null;
    this.isCertain = true;
    this.#owesStop = true;
    this.settle();
  }

  /** Sends the stop that leaving still owes, for as often as the app comes back to the duck. */
  settle() {
    if (!this.#owesStop) return;
    this.#ask('stop', STOP_TIMEOUT_MS, true).then(({active}) => {
      if (!LIVE.includes(active) && !this.#starting) this.#owesStop = false;
    }, () => {}); // Still owed; the next connection sends it again.
  }

  async #sendStop() {
    const send = async () => {
      const reply = await this.#ask('stop', STOP_TIMEOUT_MS);
      if (LIVE.includes(reply.active)) throw new Error('鸭子还在自己走');
      this.active = reply.active === 'none' ? 'none' : null;
      this.isCertain = true;
      this.#hasStarted = this.#owesStop = false;
    };
    try { await send(); } catch { await send(); }
  }

  #ask(action, timeout, keepalive = false) { return this.#api(PATH, {action}, {timeout, keepalive}); }
}

/** One line for the driver about what the duck does by itself; '' when it does nothing. */
export function autonomyText(active, motion = {}) {
  if (active === 'explore') return '鸭子正在自己到处走';
  if (active === 'laser') return '鸭子正在追红点';
  if (active !== 'person') return '';
  return '跟随中 · ' + followText(motion.follow, motion.policy_enabled);
}

function followText(follow, isWalkingOn) {
  if (!follow) return '正在准备';
  const camera = String(follow.camera || '');
  if (/mediad|no media\.detect|no camera geometry|not running:|^(socket|subscribe|read):/.test(camera)) return '摄像头认不了人，先按停止';
  if (!follow.target) return follow.seen?.person ? '看见你了' : '正在找人，站到镜头前';
  if (!follow.seen?.person && (follow.seen?.person === 0 || follow.age_ms > 0)) return '暂时看不到你';
  if (follow.clipped) return '退后一点，让它看到你的脚';
  if (isWalkingOn === false) return '只转头；按“起立/启停”才会走';
  if (follow.walk && Array.isArray(follow.twist) && follow.twist.every(value => value === 0)) return '已经到你跟前';
  return '看着你呢';
}
