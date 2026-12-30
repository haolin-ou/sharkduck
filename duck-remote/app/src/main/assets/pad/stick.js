const TRAVEL = .36; // Thumb travel as a share of the base diameter.

/** Finger position relative to the stick centre → x/y within the unit circle. */
export function stickVector(dx, dy, radius, isHorizontal = false) {
  const x = dx / radius, y = isHorizontal ? 0 : dy / radius;
  const scale = Math.max(1, Math.hypot(x, y));
  return {x: x / scale + 0, y: y / scale + 0};
}

/** A thumb stick. The whole surrounding zone reacts, so there is no need to look down and aim. */
export class Stick {
  #pointer = null;
  isHorizontal = false;

  constructor(zone, onMove) {
    this.zone = zone;
    this.base = zone.querySelector('.base');
    this.thumb = zone.querySelector('.thumb');
    this.onMove = onMove;
    zone.addEventListener('pointerdown', event => {
      if (this.#pointer !== null) return;
      event.preventDefault();
      this.#pointer = event.pointerId;
      zone.setPointerCapture(event.pointerId);
      zone.classList.add('held');
      this.#follow(event);
    });
    zone.addEventListener('pointermove', event => { if (event.pointerId === this.#pointer) this.#follow(event); });
    for (const type of ['pointerup', 'pointercancel', 'lostpointercapture'])
      zone.addEventListener(type, event => {
        if (event.pointerId !== this.#pointer) return;
        this.reset();
        this.onMove(0, 0);
      });
    zone.addEventListener('contextmenu', event => event.preventDefault());
  }

  /** Back to centre; the finger has to touch again before it counts. */
  reset() {
    this.#pointer = null;
    this.zone.classList.remove('held');
    this.#paint(0, 0);
  }

  #follow(event) {
    const box = this.base.getBoundingClientRect();
    const {x, y} = stickVector(event.clientX - box.left - box.width / 2, event.clientY - box.top - box.height / 2,
      box.width * TRAVEL, this.isHorizontal);
    this.#paint(x, y);
    this.onMove(x, y);
  }

  #paint(x, y) {
    const travel = this.base.offsetWidth * TRAVEL;
    this.thumb.style.transform = `translate(${x * travel}px,${y * travel}px)`;
  }
}
