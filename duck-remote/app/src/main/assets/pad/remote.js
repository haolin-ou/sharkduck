// Client for the duck's own phone-console HTTP interface (/api/mobile/*).
// It sends intentions only; gait, limits and the final stop belong to the duck.

const FRAME_MS = 100;
const FRAME_TIMEOUT_MS = 1800;
const COMMAND_TIMEOUT_MS = 12000;
const SHUTDOWN_TIMEOUT_MS = 24000;
const LEASE_MS = 600;       // Without a frame for this long the duck lets go and falls back to 'drive'.
const LEASE_MARGIN_MS = 150;

export const idleAxes = () => ({lx: 0, ly: 0, rx: 0, ry: 0, lt: 0, rt: 0, dx: 0, dy: 0});
const isIdle = axes => Object.values(axes).every(value => value === 0);

/** Speaker levels offered to the driver, out of the duck's 0-100. */
export const LOUDNESS = [{name: '小', volume: 20}, {name: '中', volume: 50}, {name: '大', volume: 100}];
/** The offered level closest to what the duck reports. */
export function nearestLoudness(volume) {
  const gaps = LOUDNESS.map(level => Math.abs(level.volume - volume));
  return gaps.indexOf(Math.min(...gaps));
}

export class Remote {
  #client = Array.from(crypto.getRandomValues(new Uint8Array(16)), n => n.toString(16).padStart(2, '0')).join('');
  #seq = 0;
  #modeSeq = -1;
  #axes = idleAxes();
  #timer = 0;
  #epoch = 0;        // Changes whenever a hold starts or stops; late replies then do nothing.
  #inFlight = false;
  #owns = false;     // The duck may still be following something we sent.
  #busy = false;
  #prepared = false;
  #playDeadUntil = 0;
  #mode = null;
  #frameAt = 0;

  /** onStop: controls must return to centre. onError: message for the driver. onMode: 'drive' | 'head'. */
  constructor({fetch, onMode = () => {}, onStop = () => {}, onError = () => {}}) {
    this.fetch = fetch;
    this.onMode = onMode;
    this.onStop = onStop;
    this.onError = onError;
  }

  get isBusy() { return this.#busy; }

  async api(path, body, {timeout = COMMAND_TIMEOUT_MS, keepalive = false} = {}) {
    const abort = new AbortController();
    const timer = setTimeout(() => abort.abort(), timeout);
    try {
      let response;
      try {
        response = await this.fetch(path, {
          method: body ? 'POST' : 'GET', credentials: 'same-origin', cache: 'no-store', keepalive, signal: abort.signal,
          ...(body ? {headers: {'Content-Type': 'application/json'}, body: JSON.stringify(body)} : {}),
        });
      } catch { throw new Error('鸭子没有回应'); }
      const data = await response.json().catch(() => { throw new Error('鸭子的回复看不懂 · HTTP ' + response.status); });
      if (!response.ok || data.accepted === false) {
        const error = new Error(String(data.reason || data.error || data.message || 'HTTP ' + response.status));
        error.status = response.status;
        throw error;
      }
      return data;
    } finally { clearTimeout(timer); }
  }

  /** Starts (or renews) the session cookie. */
  hello() { return this.api('/api/mobile/hello'); }

  /** Sets some axes. Repeats while any is held, and stops at once when all are back to zero. */
  setAxes(change) {
    if (this.#busy) return;
    this.#axes = {...this.#axes, ...change};
    if (isIdle(this.#axes)) {
      if (this.#timer) this.#halt({release: false});
    } else if (!this.#timer) {
      this.#epoch++;
      this.#timer = setInterval(() => this.#tick(), FRAME_MS);
      this.#tick();
    }
  }

  /** Lets go of everything, including a running play-dead. Safe to call at any time. */
  stop() { return this.#halt({release: true}); }

  /**
   * The stop button. Unlike stop() it always tells the duck, even when nothing is held here,
   * and rejects when the duck did not confirm.
   */
  async stopNow() {
    this.#owns = false;
    this.#playDeadUntil = 0;
    this.#halt({release: true}); // Only clears this side: nothing is owned any more.
    this.onStop();
    await this.#release().catch(() => this.#release());
  }

  /** Press and release one gamepad button: 'start', 'select' or 'y'. Resolves to false if cancelled. */
  tap(button) {
    return this.#exclusive(async isCurrent => {
      await this.#prepare();
      if (!isCurrent()) return false;
      this.#owns = true;
      const pressedAt = Date.now();
      try {
        // The duck acts on "select" when it sees the button come back up, so the neutral
        // frame is part of the press. A plain release would cancel it.
        await this.#frame(idleAxes(), [button]);
        if (!isCurrent()) return false;
        await this.#frame(idleAxes());
        this.#owns = false;
      } catch (error) {
        // Holding "select" means shutdown: never leave a button down after a lost reply.
        await this.#release().catch(() => {});
        throw error;
      }
      if (Date.now() - pressedAt >= LEASE_MS) throw new Error('网络太慢，不确定鸭子有没有执行');
      return isCurrent();
    }, {release: this.#playDeadUntil > Date.now()}); // A plain neutral keeps the duck in its current mode.
  }

  /** One short quack; works while driving. */
  call() { this.setAxes({rt: 1}); }

  /** Reads the duck's speaker level, or sets it when given one. Resolves to the level the duck confirms. */
  async loudness(volume) {
    const reply = await (volume === undefined ? this.#send('get_volume') : this.#send('set_volume', {volume}));
    const actual = reply.audio?.volume;
    if (!Number.isInteger(actual)) throw new Error('鸭子没有报告音量');
    return actual;
  }

  /** Lets go of everything and turns the duck off. Rejects unless the duck confirms. */
  async shutDown() {
    this.#halt({release: true});
    this.onStop();
    const reply = await this.api('/api/mobile/shutdown', {}, {timeout: SHUTDOWN_TIMEOUT_MS});
    if (reply.shutdown_requested !== true) throw new Error('鸭子没有确认关机');
  }

  skill(name) {
    return this.#exclusive(async isCurrent => {
      if (name === 'play_dead') this.#playDeadUntil = Infinity; // Leaving the app can cancel it before the reply.
      try {
        const reply = await this.#send('skill', {skill: name});
        if (name === 'play_dead' && isCurrent()) this.#playDeadUntil = Date.now() + (reply.play_dead_hold_ms || 0);
      } catch (error) {
        if (name === 'play_dead' && isCurrent()) await this.#halt({release: true});
        throw error;
      }
      return isCurrent();
    });
  }

  async #exclusive(work, {release = true} = {}) {
    if (this.#busy) throw new Error('上一个动作还没完成');
    this.#busy = true;
    try {
      const stopping = this.#halt({release});
      this.onStop();
      const epoch = this.#epoch;
      await stopping;
      return epoch === this.#epoch && await work(() => epoch === this.#epoch);
    } finally { this.#busy = false; }
  }

  async #prepare() {
    if (this.#prepared) return;
    await this.#send('connect');
    this.#prepared = true;
  }

  async #tick() {
    if (this.#inFlight || !this.#timer) return;
    this.#inFlight = true;
    const epoch = this.#epoch;
    try {
      await this.#prepare();
      if (epoch !== this.#epoch) return;
      this.#owns = true;
      if (this.#mode === 'head' && this.#frameAt && Date.now() - this.#frameAt > LEASE_MS - LEASE_MARGIN_MS) {
        // After a network stall the duck may be back in 'drive', where this same stick
        // position means walking. Ask with a neutral frame before moving anything.
        await this.#frame(idleAxes());
        if (epoch !== this.#epoch) return;
      }
      const axes = this.#axes;
      if (axes.lx || axes.ly || axes.rx || axes.ry) this.#playDeadUntil = 0;
      await this.#frame(axes);
      if (epoch === this.#epoch && axes.rt) this.setAxes({rt: 0}); // One acknowledged press per quack.
    } catch (error) {
      if (epoch !== this.#epoch) return;
      this.#prepared = false;
      this.#halt({release: true});
      this.onStop();
      this.onError(error.message);
      if (error.status === 401) this.hello().catch(() => {});
    } finally { this.#inFlight = false; }
  }

  async #halt({release}) {
    const owned = this.#owns || (release && this.#playDeadUntil > Date.now());
    const epoch = ++this.#epoch;
    clearInterval(this.#timer);
    this.#timer = 0;
    this.#frameAt = 0;
    this.#axes = idleAxes();
    if (release) this.#playDeadUntil = 0;
    if (!owned) return;
    this.#owns = false;
    try {
      if (release) await this.#release(); else await this.#frame(idleAxes());
    } catch {
      if (!release && epoch !== this.#epoch) return; // A newer hold must not be released by an old one.
      // The duck drops held input by itself after about half a second; ask once more anyway.
      await this.#release().catch(() => this.onError('停止指令没有收到回应'));
    }
  }

  async #release() {
    this.#owns = false;
    const seq = ++this.#seq;
    const reply = await this.api('/api/mobile/release', {client: this.#client, seq}, {keepalive: true, timeout: FRAME_TIMEOUT_MS});
    this.#readMode(reply, seq);
  }

  #frame(axes, buttons = []) {
    this.#frameAt = Date.now();
    return this.#send('webpad_state', {frame: {axes: {...axes}, buttons}}, FRAME_TIMEOUT_MS);
  }

  async #send(action, fields = {}, timeout) {
    const seq = ++this.#seq;
    const reply = await this.api('/api/mobile/control', {action, ...fields, client: this.#client, seq}, {timeout});
    this.#readMode(reply, seq);
    return reply;
  }

  #readMode(reply, seq) {
    if (!reply.input_mode || seq < this.#modeSeq) return;
    this.#modeSeq = seq;
    const hasChanged = this.#mode !== null && this.#mode !== reply.input_mode;
    this.#mode = reply.input_mode;
    this.onMode(reply.input_mode);
    if (!hasChanged || !this.#timer) return;
    // The held sticks now mean something else: make the driver take hold again.
    this.#halt({release: false});
    this.onStop();
    this.onError('摇杆模式变了，请松手再推');
  }
}
