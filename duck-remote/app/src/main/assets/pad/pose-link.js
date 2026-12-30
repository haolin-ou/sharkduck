// Listens to the small read-only reporter on the duck (duck-side/duck_pose.py).
export const POSE_PORT = 8092;
const RETRY_MS = 4000;
const STALE_MS = 2000;
const GRACE_MS = 200;
const GONE_MS = 30000;
const CONNECT_MS = 5000;
const JOINTS = 15;
const isNumber = value => typeof value === 'number' && Number.isFinite(value);

/** A message from the duck → {joints, gravity, yaw} with null for whatever is unknown, or null when unusable. */
export function readPose(text) {
  let data;
  try { data = JSON.parse(text); } catch { return null; }
  if (!Array.isArray(data?.j) || data.j.length !== JOINTS) return null;
  const hasGravity = Array.isArray(data.g) && data.g.length === 3 && data.g.every(isNumber);
  return {joints: data.j.map(v => isNumber(v) ? v : null), gravity: hasGravity ? data.g : null, yaw: isNumber(data.y) ? data.y : null};
}

/** Calls onPose for each pose, and onState with 'live', 'stale' (poses stopped coming) or 'missing' (no reporter). */
export class PoseLink {
  #socket = null; #retry = 0; #watch = 0; #state = ''; #open; #onPose; #onState;
  constructor({open, onPose, onState}) {
    this.#open = open;
    this.#onPose = onPose;
    this.#onState = onState;
  }
  start() {
    if (this.#socket || this.#retry) return;
    this.#connect();
  }
  stop() {
    clearTimeout(this.#retry);
    clearTimeout(this.#watch);
    this.#retry = 0;
    this.#state = '';
    const socket = this.#socket;
    this.#socket = null;
    socket?.close();
  }
  #show(state) {
    if (this.#state === state) return;
    this.#state = state;
    this.#onState(state);
  }
  #expectMore() {
    clearTimeout(this.#watch);
    const noteSilence = () => {
      this.#show('stale');
      // The duck may just be quiet, and it should not be asked again and again. Much longer means the Wi-Fi is gone.
      this.#watch = setTimeout(() => this.#lost(), GONE_MS);
    };
    // After a busy moment on the phone, poses that did arrive get their turn first.
    this.#watch = setTimeout(() => { this.#watch = setTimeout(noteSilence, GRACE_MS); }, STALE_MS);
  }
  #connect() {
    const socket = this.#socket = this.#open();
    let hasAnswered = false;
    this.#watch = setTimeout(() => { this.#show('missing'); this.#lost(); }, CONNECT_MS);
    socket.onopen = () => { if (socket === this.#socket) { hasAnswered = true; this.#expectMore(); } };
    socket.onmessage = ({data}) => {
      const pose = socket === this.#socket ? readPose(data) : null;
      if (!pose) return;
      this.#expectMore();
      this.#onPose(pose);
      this.#show('live');
    };
    socket.onclose = () => {
      if (socket !== this.#socket) return;
      this.#show(hasAnswered ? 'stale' : 'missing');
      this.#lost();
    };
  }
  #lost() {
    clearTimeout(this.#watch);
    const socket = this.#socket;
    this.#socket = null;
    socket?.close();
    clearTimeout(this.#retry);
    this.#retry = setTimeout(() => { this.#retry = 0; this.#connect(); }, RETRY_MS);
  }
}
