// The moving 3D duck. Display only, after DuckView in kissqy's console.
import * as T from './three.module.min.js';
import {parseDuck, rootQuaternion} from './pose.js';

const JOINTS = 15;
const EASE = 0.35;       // Share of the way to the newest pose per drawn picture.
const SETTLED = 0.0005;  // Radians. Closer than this is there.
const MAX_PIXEL_RATIO = 2;
const DISTANCE = 0.62, EYE_HEIGHT = 0.21, LOOK_HEIGHT = 0.125, START_ANGLE = 0.55;
const RADIANS_PER_PIXEL = 0.009;

/** The short way round from one heading to another. */
export const turnBetween = (from, to) => Math.atan2(Math.sin(to - from), Math.cos(to - from));

export class Duck3D {
  #renderer; #scene = new T.Scene(); #camera = new T.PerspectiveCamera(32, 1, 0.01, 10);
  #model; #root = new T.Group(); #bodies = []; #box = new T.Box3(); #turn = new T.Quaternion();
  #canvas; #frame = 0; #angle = START_ANGLE; #isPaused = true;
  #firstYaw = null;
  isTurnable = true; // Whether a finger turns the view.
  #now = {joints: Array(JOINTS).fill(0), gravity: [0, 0, -1], yaw: 0};
  #goal = this.#now;

  static async load(canvas, url) {
    const reply = await fetch(url);
    if (!reply.ok) throw new Error('3D 鸭子读不出来');
    return new Duck3D(canvas, parseDuck(await reply.arrayBuffer()));
  }
  constructor(canvas, model) {
    this.#canvas = canvas;
    this.#model = model;
    this.#renderer = new T.WebGLRenderer({canvas, antialias: true, alpha: true});
    this.#renderer.setPixelRatio(Math.min(devicePixelRatio, MAX_PIXEL_RATIO));
    this.#renderer.toneMapping = T.ACESFilmicToneMapping;
    this.#camera.up.set(0, 0, 1);
    const key = new T.DirectionalLight(0xffffff, 2.4), rim = new T.DirectionalLight(0xe3edff, 1);
    key.position.set(0.5, -0.4, 0.8);
    rim.position.set(-0.5, 0.4, 0.3);
    const floor = new T.Mesh(new T.CircleGeometry(0.13, 48), new T.MeshBasicMaterial({color: 0x000000, transparent: true, opacity: 0.3}));
    floor.position.z = -0.001;
    this.#scene.add(new T.HemisphereLight(0xf0f5ff, 0x50565b, 2.2), key, rim, floor, this.#root);
    this.#build();
    this.#listen();
    new ResizeObserver(() => this.#resize()).observe(canvas);
    this.#resize();
  }
  #build() {
    const shapes = this.#model.meshes.map(mesh => {
      const shape = new T.BufferGeometry();
      shape.setAttribute('position', new T.BufferAttribute(mesh.vertices, 3));
      shape.setAttribute('normal', new T.BufferAttribute(mesh.normals, 3));
      shape.setIndex(new T.BufferAttribute(mesh.indices, 1));
      return shape;
    });
    const quaternion = ([w, x, y, z]) => new T.Quaternion(x, y, z, w).normalize();
    for (const body of this.#model.bodies) {
      const group = new T.Group();
      group.position.fromArray(body.pos);
      group.userData = {rest: quaternion(body.quat), axis: new T.Vector3(...body.axis).normalize()};
      (body.parent < 0 ? this.#root : this.#bodies[body.parent]).add(group);
      this.#bodies.push(group);
    }
    for (const part of this.#model.parts) {
      const material = new T.MeshStandardMaterial({color: new T.Color(`rgb(${part.rgb.join(',')})`), roughness: 0.68, metalness: 0.03, side: T.DoubleSide});
      const mesh = new T.Mesh(shapes[part.mesh], material);
      mesh.position.fromArray(part.pos);
      mesh.quaternion.copy(quaternion(part.quat));
      this.#bodies[part.body].add(mesh);
    }
  }
  /** A finger on the middle of the screen looks at the duck from another side. */
  #listen() {
    let last = null;
    this.#canvas.addEventListener('pointerdown', event => {
      if (last || !this.isTurnable) return;
      last = {id: event.pointerId, x: event.clientX};
      this.#canvas.setPointerCapture(event.pointerId);
    });
    this.#canvas.addEventListener('pointermove', event => {
      if (event.pointerId !== last?.id) return;
      this.#angle -= (event.clientX - last.x) * RADIANS_PER_PIXEL;
      last = {...last, x: event.clientX};
      this.#draw();
    });
    for (const type of ['pointerup', 'pointercancel']) this.#canvas.addEventListener(type, event => { if (event.pointerId === last?.id) last = null; });
  }
  #resize() {
    const {clientWidth: width, clientHeight: height} = this.#canvas;
    if (!width || !height) return;
    this.#renderer.setSize(width, height, false);
    this.#camera.aspect = width / height;
    this.#camera.updateProjectionMatrix();
    this.#draw();
  }
  /** Moves towards a pose from readPose(). What the duck does not know keeps its last value. */
  show({joints, gravity, yaw}) {
    if (yaw !== null) this.#firstYaw ??= yaw; // It starts out facing the viewer, whichever way it really points.
    this.#goal = {
      joints: joints.map((angle, i) => angle ?? this.#goal.joints[i]),
      gravity: gravity ?? this.#goal.gravity,
      yaw: yaw === null ? this.#goal.yaw : yaw - this.#firstYaw,
    };
    this.#draw();
  }
  /** Draws nothing while paused, to spare the battery. */
  pause(isPaused) {
    this.#isPaused = isPaused;
    if (!isPaused) return this.#draw();
    cancelAnimationFrame(this.#frame);
    this.#frame = 0;
  }
  #draw() {
    if (this.#isPaused || this.#frame) return;
    this.#frame = requestAnimationFrame(() => {
      this.#frame = 0;
      if (this.#step()) this.#draw();
      this.#place();
      const [x, y] = [Math.cos(this.#angle), Math.sin(this.#angle)].map(v => v * DISTANCE);
      this.#camera.position.set(x, y, EYE_HEIGHT);
      this.#camera.lookAt(0, 0, LOOK_HEIGHT);
      this.#renderer.render(this.#scene, this.#camera);
    });
  }
  /** One step towards the goal. False once there. */
  #step() {
    const {joints, gravity, yaw} = this.#now, goal = this.#goal;
    const left = [...joints.map((v, i) => goal.joints[i] - v), ...gravity.map((v, i) => goal.gravity[i] - v), turnBetween(yaw, goal.yaw)];
    const isThere = left.every(v => Math.abs(v) < SETTLED);
    const share = isThere ? 1 : EASE;
    this.#now = {
      joints: joints.map((v, i) => v + left[i] * share),
      gravity: gravity.map((v, i) => v + left[JOINTS + i] * share),
      yaw: yaw + left[left.length - 1] * share,
    };
    return !isThere;
  }
  #place() {
    const [w, x, y, z] = rootQuaternion(this.#now.gravity, this.#now.yaw) ?? [1, 0, 0, 0];
    this.#root.position.set(0, 0, 0);
    this.#root.quaternion.set(x, y, z, w);
    this.#model.bodies.forEach(({joint}, i) => {
      const {rest, axis} = this.#bodies[i].userData;
      this.#bodies[i].quaternion.copy(rest);
      if (joint >= 0) this.#bodies[i].quaternion.multiply(this.#turn.setFromAxisAngle(axis, this.#now.joints[joint]));
    });
    this.#root.updateMatrixWorld(true);
    // Stands it on the floor: for looks only, not a measured height.
    const {min, max} = this.#box.setFromObject(this.#root);
    this.#root.position.set(-(min.x + max.x) / 2, -(min.y + max.y) / 2, -min.z);
  }
}
