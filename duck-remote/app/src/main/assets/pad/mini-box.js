// A small box that a finger can move about, but that never comes to rest on the controls.
const GRID = 8;
const GAP = 6;
export const BIN_AFTER_MS = 350; // A shorter touch is a tap or a nudge, and shows no bin.
const overlaps = (a, b) => a.x < b.x + b.width + GAP && b.x < a.x + a.width + GAP && a.y < b.y + b.height + GAP && b.y < a.y + a.height + GAP;

/**
 * The free spot nearest to `want` for a box of this size, or null when there is none.
 * @param {{x:number,y:number}} want @param {{width:number,height:number}} size
 * @param {{x:number,y:number,width:number,height:number}} area @param {Array} obstacles rectangles like area
 */
export function nearestFree(want, size, area, obstacles) {
  const maxX = area.x + area.width - size.width, maxY = area.y + area.height - size.height;
  if (maxX < area.x || maxY < area.y) return null;
  const clamp = (value, low, high) => Math.min(high, Math.max(low, value));
  const isFree = spot => !obstacles.some(obstacle => overlaps({...spot, ...size}, obstacle));
  const wanted = {x: clamp(want.x, area.x, maxX), y: clamp(want.y, area.y, maxY)};
  if (isFree(wanted)) return wanted;
  let best = null, bestDistance = Infinity;
  for (let x = area.x; x <= maxX; x += GRID) for (let y = area.y; y <= maxY; y += GRID) {
    const distance = Math.hypot(x - want.x, y - want.y);
    if (distance < bestDistance && isFree({x, y})) [best, bestDistance] = [{x, y}, distance];
  }
  return best;
}

const PARTS = 1000;
/** '250-40' → {x: 0.25, y: 0.04}, shares of the screen. Anything else is the left side, just below the top row. */
const FIRST_SPOT = {x: 0, y: 0.2};
export function readSpot(text) {
  const [, x, y] = /^(\d{1,4})-(\d{1,4})$/.exec(text ?? '') ?? [];
  return x === undefined ? FIRST_SPOT : {x: Math.min(1, x / PARTS), y: Math.min(1, y / PARTS)};
}
export const writeSpot = ({x, y}) => [x, y].map(share => Math.round(Math.min(1, Math.max(0, share)) * PARTS)).join('-');

/** Moves `box` by its --x and --y. `layout()` gives {area, obstacles}; `isOn()` says whether it is a small box now.
 * `home` is where the driver wants it, in shares of the screen; `onHome` hears of a new one.
 * Held for a moment, it shows `bin`; let go over that, it calls `onDrop()`. */
export class MiniBox {
  #box; #layout; #isOn; #home; #spot = {x: 0, y: 0}; #grip = null; #bin; #binTimer = 0;
  constructor(box, {home, onHome, layout, isOn, bin, onDrop}) {
    this.#bin = bin;
    this.#box = box;
    this.#home = home;
    this.#layout = layout;
    this.#isOn = isOn;
    box.addEventListener('pointerdown', event => {
      if (this.#grip || !isOn()) return;
      this.#grip = {id: event.pointerId, x: event.clientX - this.#spot.x, y: event.clientY - this.#spot.y};
      box.setPointerCapture(event.pointerId);
      box.classList.add('moving');
      this.#binTimer = setTimeout(() => { bin.hidden = !isOn(); }, BIN_AFTER_MS);
    });
    box.addEventListener('pointermove', event => {
      if (event.pointerId !== this.#grip?.id) return;
      this.#put({x: event.clientX - this.#grip.x, y: event.clientY - this.#grip.y});
      this.#showOver(this.#isOverBin(event));
    });
    for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) box.addEventListener(type, event => {
      if (event.pointerId !== this.#grip?.id) return;
      const isDropped = type === 'pointerup' && this.#isOverBin(event); // A touch the phone took away drops nothing.
      this.#grip = null;
      clearTimeout(this.#binTimer);
      this.#showOver(false);
      bin.hidden = true;
      box.classList.remove('moving');
      if (!isOn()) return; // The camera went off under the finger.
      if (isDropped) return onDrop(); // Its place stays the old one, for when it is wanted again.
      this.#rest(this.#spot);
      this.#home = {x: this.#spot.x / innerWidth, y: this.#spot.y / innerHeight};
      onHome(this.#home);
    });
  }
  #isOverBin({clientX, clientY}) {
    if (this.#bin.hidden) return false;
    const {left, right, top, bottom} = this.#bin.getBoundingClientRect();
    return clientX >= left && clientX <= right && clientY >= top && clientY <= bottom;
  }
  #showOver(isOver) {
    this.#box.classList.toggle('over-bin', isOver);
    this.#bin.classList.toggle('open', isOver);
  }
  #put(spot) {
    this.#spot = spot;
    this.#box.style.setProperty('--x', spot.x + 'px');
    this.#box.style.setProperty('--y', spot.y + 'px');
  }
  /** Goes home, or as near to it as the controls allow now. */
  settle() {
    if (!this.#grip && this.#isOn()) this.#rest({x: this.#home.x * innerWidth, y: this.#home.y * innerHeight});
  }
  #rest(want) {
    const {area, obstacles} = this.#layout();
    const size = {width: this.#box.offsetWidth, height: this.#box.offsetHeight};
    this.#put(nearestFree(want, size, area, obstacles) ?? {x: area.x, y: area.y});
  }
}
