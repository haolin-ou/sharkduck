import {Remote, LOUDNESS, nearestLoudness} from './remote.js';
import {Stick} from './stick.js';
import {nextAlerts, alertText} from './alerts.js';
import {batteryPercent} from './battery.js';
import {RunTime, leftText} from './run-time.js';
import {homeFacts} from './facts.js';
import {Autonomy, autonomyText} from './autonomy.js';
import {takePhoto, Clip, clockText} from './capture.js';
import {PoseLink, POSE_PORT} from './pose-link.js';
import {MiniBox, readSpot, writeSpot} from './mini-box.js';
import {readSettings, writeSettings} from './settings.js';
import {t, tr, nameFrom, setLanguage, translatorOf} from './words.js';

const RELAX_HOLD_MS = 1000;
const LONG_CALL_MS = 350;
const RETRY_MS = 2000;
const MODE_SETTLE_MS = 1500;
const VIDEO_PORT = 8443; // Direct video, used by older duck software.
const VIDEO_SIGNAL_PATH = '/api/mobile/camera/signal'; // Newer ducks refuse the direct port and relay here.

const $ = id => document.getElementById(id);
const buzz = ms => navigator.vibrate?.(ms);

// --- Messages ---
let toastTimer = 0;
function say(message, isError = false) {
  const toast = $('toast');
  toast.textContent = tr(message);
  toast.classList.toggle('error', isError);
  toast.hidden = false;
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => { toast.hidden = true; }, isError ? 4500 : 1800);
}
async function attempt(label, work) {
  try { const isDone = await work(); buzz(20); say(isDone === false ? '操作取消了' : label); } catch (error) { say(error.message, true); }
}
let link = {state: 'pending', text: '连接中'};
function showLink(state, text) {
  link = {state, text};
  $('link').dataset.state = $('home-link').dataset.state = state;
  $('link').lastElementChild.textContent = tr(text);
  $('home-link').lastElementChild.textContent = tr(state !== 'ready' ? text : autonomy.isLive ? '鸭子正在自己走，点开始可停止' : '已连接，可以开始');
}

// --- Buttons ---
/** Runs onDown / onUp once per press, also when the finger slides off or the app loses the touch. */
function pressable(element, onDown, onUp) {
  let pointer = null;
  element.addEventListener('pointerdown', event => {
    if (pointer !== null || element.disabled) return;
    pointer = event.pointerId;
    element.setPointerCapture(pointer);
    element.classList.add('held');
    onDown();
  });
  for (const type of ['pointerup', 'pointercancel', 'lostpointercapture']) element.addEventListener(type, event => {
    if (event.pointerId !== pointer) return;
    pointer = null;
    element.classList.remove('held');
    const box = element.getBoundingClientRect();
    onUp(type === 'pointerup' && event.clientX >= box.left && event.clientX <= box.right
      && event.clientY >= box.top && event.clientY <= box.bottom);
  });
  element.addEventListener('contextmenu', event => event.preventDefault());
}

/** A tap that also works while another finger holds a stick; browsers give second fingers no "click". */
function onTap(element, action) {
  pressable(element, () => {}, isTap => { if (isTap) action(); });
  element.addEventListener('click', event => {
    event.preventDefault();
    if (event.detail === 0) action(); // Keyboard and screen readers.
  });
}

// --- Sticks and driving mode ---
let settings = readSettings(document.body.dataset.kept); // Put there by the app.
const translatePage = translatorOf(document.body);
setLanguage(settings.lang);
translatePage();
let mode = 'drive', modeAt = 0;
const remote = new Remote({
  fetch: (...args) => fetch(...args),
  onMode: value => { modeAt = Date.now(); showMode(value); },
  onStop: () => { left.reset(); right.reset(); },
  onError: message => say(message, true),
});
const SLOW_SHARE = 0.5; // Of the full push. The duck itself decides how fast it then walks.
const pace = () => mode === 'drive' && settings.pace === 'slow' ? SLOW_SHARE : 1;
// DJI layout: the right thumb walks, the left thumb turns. The duck's own pad has them the other way
// round, so each stick here drives the opposite pair of the duck's axes.
const left = new Stick($('left-stick'), (x, y) => remote.setAxes({rx: x * pace(), ry: y * pace()}));
const right = new Stick($('right-stick'), (x, y) => remote.setAxes({lx: x * pace(), ly: y * pace()}));

const autonomy = new Autonomy((path, body, options) => remote.api(path, body, options));

function showMode(value) {
  if (value !== 'drive' && value !== 'head') return;
  mode = value;
  document.body.dataset.mode = value;
  left.isHorizontal = value === 'drive';
  $('left-label').textContent = t(value === 'drive' ? '左右转弯' : '歪头 / 伸缩脖子');
  $('right-label').textContent = tr(value !== 'drive' ? '转头 / 抬低头' : settings.pace === 'slow' ? '前后左右走 · 慢速' : '前后左右走');
  for (const button of document.querySelectorAll('[data-target]'))
    button.setAttribute('aria-pressed', String(button.dataset.target === value));
}
showMode('drive');
for (const button of document.querySelectorAll('[data-target]')) onTap(button, () => {
  if (button.dataset.target === mode) return;
  attempt(button.dataset.target === 'drive' ? '摇杆控制行走' : '摇杆控制头部', () => remote.tap('y'));
});

// --- Buttons with their own meaning ---
onTap($('start'), () => attempt('已发送：起立 / 启停', () => remote.tap('start')));
function toggleMenu(isOpen) {
  if (isOpen) {
    cancelHolds();
    releaseSticks();
    toggleDrawer(false);
  }
  $('menu-list').hidden = false;
  $('menu-confirm').hidden = true;
  $('menu-sheet').hidden = !isOpen;
  $('menu').setAttribute('aria-expanded', String(isOpen));
  if (isOpen) { showVideoKeys(false); readPickup(); readLight(); }
}
const askApp = command => { toggleMenu(false); location.href = 'duckremote://' + command; };
onTap($('menu'), () => toggleMenu($('menu-sheet').hidden));
onTap($('link'), () => toggleMenu($('menu-sheet').hidden)); // The rest of the same bar.
onTap($('menu-switch'), () => askApp('switch'));
onTap($('menu-exit'), () => askApp('exit'));
onTap($('menu-off'), () => { $('menu-list').hidden = true; $('menu-confirm').hidden = false; });
onTap($('off-no'), () => toggleMenu(false));
onTap($('off-yes'), shutDown);
document.addEventListener('pointerdown', event => {
  if (!$('menu-sheet').hidden && !event.target.closest('#menu-sheet, #menu, #link')) toggleMenu(false);
});
// --- Looks ---
function showSettings() {
  document.body.dataset.size = settings.size;
  document.body.classList.toggle('wide-view', settings.view === 'wide');
  $('video-size').setAttribute('aria-pressed', String(settings.view === 'wide'));
  for (const button of document.querySelectorAll('[data-setting]'))
    button.setAttribute('aria-pressed', String(settings[button.dataset.setting] === button.dataset.value));
}
showSettings();
/** Everything on the screen again, in the language just chosen. */
function showLanguage() {
  setLanguage(settings.lang);
  translatePage();
  showVideoKey();
  showClip();
  hasCatalog = false; // Its names are read again when the drawer opens.
  $('toast').hidden = true;
  showFacts();
  showBattery(lastStatus.battery_v);
  showAlerts(lastStatus);
  showAutonomy();
  showLink(link.state, link.text);
  $('fps').textContent = '—'; // Comes again with the next picture count.
}
async function choose(change) {
  settings = {...settings, ...change};
  if (change.lang) showLanguage();
  showSettings();
  showMode(mode);
  showPose();
  await keep('looks/' + writeSettings(settings));
}
/** Has the phone remember a choice. Answered by the app, never by the duck. */
async function keep(choice) {
  try {
    const reply = await fetch('/duck-remote/keep/' + choice, {cache: 'no-store'});
    if (!reply.ok) throw new Error('HTTP ' + reply.status);
  } catch { say('这次有效，但手机没能记住', true); }
}
for (const button of document.querySelectorAll('[data-setting]')) onTap(button, () => {
  buzz(20);
  choose({[button.dataset.setting]: button.dataset.value});
});

// The phone's back key opens and closes the menu too.
window.addEventListener('duck-menu', () => isAtHome ? askApp('exit') : toggleMenu($('menu-sheet').hidden));

// --- Start page: how the duck is doing, before anyone drives it ---
// The app adds this when it reconnects by itself, so the stop key is back at once.
let isAtHome = location.hash !== '#drive';
function showHome() {
  $('home').hidden = !isAtHome;
  $('controller').inert = isAtHome;
  document.body.classList.toggle('at-home', isAtHome); // Older phones do not know inert.
}
showHome();
onTap($('home-switch'), () => askApp('switch'));
onTap($('home-start'), () => {
  if (!isAtHome) return;
  isAtHome = false;
  buzz(20);
  showHome();
  showPose();
  askApp('driving');
});
let lastStatus = {};
const runTime = new RunTime(document.body.dataset.drain, minutes => keep('drain/' + minutes)); // Put there by the app.
function showFacts() {
  const facts = homeFacts(lastStatus, alerts, videoState, leftText(runTime.minutesLeft));
  $('home-spoken').textContent = t('电量{0}，{1}。温度{2}，{3}。摄像头{4}。',
    ...[facts.battery.value, facts.battery.note, facts.heat.value, facts.heat.note, facts.eye.value].map(text => t(text)));
  for (const [name, fact] of Object.entries(facts)) {
    const group = $('home-' + name);
    group.querySelector('.value').textContent = t(fact.value);
    group.querySelector('.note').textContent = t(fact.note);
    group.classList.toggle('bad', fact.isBad);
  }
}

let isShuttingDown = false;
async function shutDown() {
  toggleMenu(false);
  if (isShuttingDown) return;
  isShuttingDown = true;
  cancelHolds();
  say('正在关机…');
  try {
    await remote.shutDown();
    askApp('off');
  } catch (error) { say('关机没成功 · ' + error.message, true); } finally { isShuttingDown = false; }
}

// Acts on touch, not on lifting the finger. Ends driving and also anything the duck does by itself.
let lastHalt = 0;
async function halt() {
  cancelHolds();
  buzz(40);
  left.reset();
  right.reset();
  if (autonomy.mayWalk) say('正在让它停下…');
  const press = ++lastHalt;
  const replies = await Promise.allSettled([remote.stopNow(), autonomy.stop()]);
  if (press !== lastHalt) return; // A newer press reports for both.
  if (replies.every(reply => reply.status === 'fulfilled')) say('已停止');
  else say('鸭子没确认停下，请先扶住它', true);
}
pressable($('halt'), halt, () => {});
$('halt').addEventListener('click', event => { if (event.detail === 0) halt(); }); // Keyboard and screen readers.

// Relaxing drops the duck, so it takes a deliberate press.
let relaxTimer = 0;
pressable($('relax'), () => {
  relaxTimer = setTimeout(() => { relaxTimer = 0; attempt('已发送：卸力', () => remote.tap('select')); }, RELAX_HOLD_MS);
}, () => {
  if (relaxTimer) say('卸力要按住 1 秒，先扶好鸭子');
  clearTimeout(relaxTimer);
  relaxTimer = 0;
});

let callTimer = 0;
function cancelHolds() {
  clearTimeout(relaxTimer);
  clearTimeout(callTimer);
  relaxTimer = callTimer = 0;
}
pressable($('call'), () => {
  callTimer = setTimeout(() => { callTimer = 0; buzz(20); say('长叫，松手就停'); remote.setAxes({lt: 1}); }, LONG_CALL_MS);
}, isTap => {
  if (!callTimer) return remote.setAxes({lt: 0});
  clearTimeout(callTimer);
  callTimer = 0;
  if (!isTap) return;
  say('短叫');
  remote.call();
});

// --- Loudness (kept by the duck itself, also after a restart) ---
let loudness = null, isSettingLoudness = false;
const loudnessKeys = [...document.querySelectorAll('[data-loudness]')];
function showLoudness(index) {
  loudness = index;
  for (const key of loudnessKeys) key.setAttribute('aria-pressed', String(Number(key.dataset.loudness) === index));
}
async function readLoudness() {
  try { showLoudness(nearestLoudness(await remote.loudness())); } catch { /* The keys stay usable: a tap sets a known level. */ }
}
for (const key of loudnessKeys) onTap(key, async () => {
  if (isSettingLoudness) return;
  isSettingLoudness = true;
  $('loudness').setAttribute('aria-busy', 'true');
  try {
    showLoudness(nearestLoudness(await remote.loudness(LOUDNESS[Number(key.dataset.loudness)].volume)));
    buzz(20);
    say(t('声音：{0}', t(LOUDNESS[loudness].name)));
  } catch (error) { say('声音没调成 · ' + error.message, true); } finally {
    isSettingLoudness = false;
    $('loudness').setAttribute('aria-busy', 'false');
  }
});

// --- Actions ---
const NAMES = {roller_stand: '滑轮站立', sit_toggle: '坐下 / 站起', sitstand: '坐下 / 站起', ground_pick: '低头捡取', roulade: '前滚翻',
  kick_left: '左脚踢球', kick_right: '右脚踢球', play_dead: '装死', getup: '起身'};
let hasCatalog = false;

function fill(container, rows) {
  container.replaceChildren(...[...rows].map(([name, label]) => {
    const button = document.createElement('button');
    button.type = 'button';
    button.textContent = label;
    onTap(button, () => attempt(label, () => remote.skill(name)));
    return button;
  }));
}
async function loadCatalog() {
  $('catalog-note').textContent = t('正在读取…');
  try {
    const catalog = await remote.api('/api/mobile/skills');
    const actions = new Map();
    for (const row of [...(catalog.built_in || []), ...(catalog.skills || [])]) {
      const name = typeof row === 'string' ? row : row.name;
      if (name) actions.set(name, nameFrom(NAMES[name] || row.label, name));
    }
    fill($('actions'), actions);
    fill($('faces'), new Map((catalog.expressions || []).filter(row => row.skill).map(row => [row.skill, nameFrom(row.label, row.name || row.skill)])));
    hasCatalog = true;
    $('catalog-note').textContent = '';
  } catch (error) { $('catalog-note').textContent = tr('读取失败 · ' + error.message); }
}
function toggleDrawer(isOpen) {
  $('drawer').hidden = !isOpen;
  $('drawer-list').hidden = false;
  $('follow-confirm').hidden = true;
  $('drawer').classList.remove('asking');
  $('open-drawer').setAttribute('aria-expanded', String(isOpen));
  if (isOpen && !hasCatalog) loadCatalog();
}
onTap($('open-drawer'), () => toggleDrawer($('drawer').hidden));

// --- Following a person ---
let motion = {};
function showAutonomy() {
  const text = tr(!autonomy.isLive ? '' : autonomy.isCertain ? autonomyText(autonomy.active, motion) + ' · 按停止结束'
    : '鸭子没消息了，它可能还在自己走，请扶住它');
  if ($('autonomy').textContent !== text) $('autonomy').textContent = text;
  $('autonomy').hidden = !text;
  $('follow').textContent = t(autonomy.active === 'person' ? '别跟了' : '跟着我走');
}
let isAskingFollow = false;
onTap($('follow'), async () => {
  if (autonomy.active === 'person') { toggleDrawer(false); return halt(); }
  if (isAskingFollow) return;
  isAskingFollow = true;
  try {
    const reason = await autonomy.whyNotFollow();
    if ($('drawer').hidden) return; // Closed in the meantime.
    if (reason) return say(reason, true);
    $('drawer-list').hidden = true;
    $('follow-confirm').hidden = false;
    $('drawer').classList.add('asking');
  } catch (error) { say(error.message, true); } finally { isAskingFollow = false; }
});
onTap($('follow-no'), () => toggleDrawer(false));
onTap($('follow-yes'), async () => {
  toggleDrawer(false);
  cancelHolds();
  releaseSticks();
  say('正在启动跟随…');
  try {
    if (!await autonomy.follow()) return; // Stopped in between; the stop key reports.
    buzz(40);
    showAutonomy();
    say('开始跟随，站到镜头前');
  } catch (error) { say('没能跟随 · ' + error.message, true); }
});

// --- Switches kept by the duck itself: stopping when picked up, and its lamp ---
/** `read` turns a reply into true, false or null (unknown); `said` is the message after a change. */
function duckSwitch(row, path, {read, write, said, isOptional = false}) {
  const buttons = [...row.querySelectorAll('[data-on]')];
  let isBusy = false;
  const show = isOn => { for (const button of buttons) button.setAttribute('aria-pressed', String(button.dataset.on === String(isOn))); };
  async function ask(body) {
    isBusy = true;
    row.setAttribute('aria-busy', 'true');
    try {
      const reply = await remote.api(path, body);
      if (reply.available === false) throw new Error(reply.message || '鸭子现在用不了这个功能');
      return reply;
    } catch (error) {
      show(null); // Unknown: neither side is chosen.
      throw error.status === 404 ? new Error('鸭子的软件太旧，没有这个功能') : error;
    } finally {
      isBusy = false;
      row.setAttribute('aria-busy', 'false');
    }
  }
  for (const button of buttons) onTap(button, async () => {
    if (isBusy) return;
    const isOn = button.dataset.on === 'true';
    try {
      const reply = await ask(write(isOn));
      show(isOn);
      buzz(20);
      say(...said(isOn, reply));
    } catch (error) { say('没设置成 · ' + error.message, true); }
  });
  return async () => {
    if (isBusy) return;
    try { show(read(await ask({action: 'status'}))); row.hidden = false; } catch { if (isOptional) row.hidden = true; } // Otherwise a tap says why.
  };
}
const asBoolean = value => typeof value === 'boolean' ? value : null;
const readPickup = duckSwitch($('pickup'), '/api/mobile/pickup', {
  read: reply => asBoolean(reply.enabled),
  write: enabled => ({action: 'set', enabled}),
  said: (isOn, reply) => reply.applied === true ? [isOn ? '抱起来就自动停' : '抱起来不会自动停了']
    : [reply.live ? '已保存，但鸭子还没确认生效' : '已保存，鸭子下次站起来才生效', reply.live === true],
});
// Only some ducks have the face board with this lamp; the row shows up once the duck says it is there.
const readLight = duckSwitch($('light'), '/api/mobile/face-light', {
  read: reply => asBoolean(reply.on),
  write: on => on ? {action: 'set', on, color: 'white', brightness: 100} : {action: 'set', on},
  said: isOn => [isOn ? '灯开了' : '灯关了'],
  isOptional: true,
});

// --- Status ---
const PHASES = {control: '控制中', setup: '准备中', idle: '待机', relaxed: '已卸力', hold: '保持', calibration: '标定中', test: '测试中'};
const unit = (value, digits, suffix) => Number.isFinite(value) ? value.toFixed(digits) + suffix : '—';
let source = null, statusTimer = 0;
let alerts = {isHot: false, isEmpty: false};

function showAlerts(status) {
  const next = nextAlerts(alerts, status);
  if ((next.isHot && !alerts.isHot) || (next.isEmpty && !alerts.isEmpty)) buzz(200);
  alerts = next;
  const text = alertText(next, status);
  if ($('alert').textContent !== text) $('alert').textContent = text;
  $('alert').hidden = !text;
}

const CHARGE_WIDTH = 17; // The inside of the battery symbol, in its own units.
function showBattery(voltage) {
  const percent = batteryPercent(voltage);
  $('battery-text').textContent = percent === null ? unit(voltage, 1, 'V') : percent + '%';
  $('battery-charge').setAttribute('width', String(CHARGE_WIDTH * (percent ?? 0) / 100));
  $('battery').classList.toggle('bad', alerts.isEmpty);
  const left = alerts.isEmpty ? '' : leftText(runTime.minutesLeft);
  $('battery-left').textContent = left && t('还能用{0}', left);
  $('menu-left').textContent = percent === null ? '—' : alerts.isEmpty ? t('快没电了，先充电') : left || t('正在算');
}

function showStatus(status) {
  showAlerts(status);
  lastStatus = status;
  if (status.online !== false) runTime.report(status.battery_v, Date.now());
  motion = status.behavior_motion || {};
  autonomy.report(motion.active);
  showAutonomy();
  showFacts();
  showBattery(status.battery_v);
  $('servo-temp').textContent = unit(status.hottest_servo_c, 0, '°C');
  if (status.input_mode && Date.now() - modeAt > MODE_SETTLE_MS) showMode(status.input_mode);
  if (status.online === false) showLink('error', status.message || '机器人服务没启动');
  else if (status.physical_gamepad) showLink('ready', '实体手柄控制中');
  else showLink('ready', ['已连接', PHASES[status.phase]].filter(Boolean).join(' · '));
}
function watchStatus() {
  source?.close();
  clearTimeout(statusTimer);
  const stream = source = new EventSource('/api/mobile/status/stream');
  stream.onmessage = event => { if (stream === source) showStatus(JSON.parse(event.data)); };
  stream.onerror = () => {
    if (stream !== source) return;
    showLink('error', '状态中断，正在重连');
    autonomy.report(null);
    showAutonomy();
    if (stream.readyState === EventSource.CLOSED) statusTimer = setTimeout(start, RETRY_MS);
  };
}

// --- Video (the duck's own receiver module, loaded from the duck) ---
let isRunning = false; // In front and talking to the duck.
let camera = null, videoState = 'idle', wantsVideo = true;
// The camera is mounted on its side, so a quarter turn is upright. Every start is upright: a remembered
// turn once left the picture lying down after a stray tap.
const UPRIGHT_TURN = 90;
let turn = UPRIGHT_TURN;
function showTurn() {
  $('video').style.setProperty('--turn', turn + 'deg');
  $('video').classList.toggle('quarter', turn % 180 !== 0);
  $('video-size').hidden = turn % 180 === 0; // A level picture already fills the screen uncropped.
}
showTurn();
// The three picture keys stay out of sight until asked for, and leave again by themselves.
const VIDEO_KEYS_MS = 5000;
const LATE_TAP_MS = 800; // The shutter comes back in the same place: a late tap must not take a photo.
let videoKeysTimer = 0;
function showVideoKeys(isOpen) {
  clearTimeout(videoKeysTimer);
  if (isOpen) videoKeysTimer = setTimeout(() => {
    showVideoKeys(false);
    document.body.classList.add('keys-just-closed');
    setTimeout(() => document.body.classList.remove('keys-just-closed'), LATE_TAP_MS);
  }, VIDEO_KEYS_MS);
  document.body.classList.toggle('video-keys-open', isOpen);
  $('video-more').setAttribute('aria-expanded', String(isOpen));
  miniBox.settle();
}
onTap($('video-more'), () => showVideoKeys($('video-more').getAttribute('aria-expanded') === 'false'));
// A sideways camera fills the screen only when cropped hard, so one tap trades size for a wider view.
onTap($('video-size'), () => {
  const view = settings.view === 'wide' ? 'full' : 'wide';
  say(view === 'wide' ? '看到的范围更大' : '画面铺满屏幕');
  choose({view});
  showVideoKeys(true); // Time for another tap.
});
onTap($('video-turn'), () => {
  turn = (turn + 90) % 360;
  showTurn();
  showVideoKeys(true); // Time for another tap; also settles the small box, as a key may have come or gone.
});
// --- Photos and clips ---
let clip = null, clipTimer = 0, isTakingPhoto = false;
onTap($('photo'), async () => {
  if (isTakingPhoto) return;
  isTakingPhoto = true;
  document.body.classList.add('flash');
  setTimeout(() => document.body.classList.remove('flash'), 300);
  try {
    await takePhoto($('video'), turn, window.DuckGallery);
    buzz(20);
    say('照片存进相册了');
  } catch (error) { say('没拍成 · ' + error.message, true); } finally { isTakingPhoto = false; }
});
function showClip() {
  $('clip').setAttribute('aria-pressed', String(clip !== null));
  document.body.classList.toggle('recording', clip !== null);
  $('clip').setAttribute('aria-label', t(clip ? '停止录像' : '录像'));
  $('clip-time').hidden = !clip;
  if (clip) $('clip-time').textContent = clockText(clip.length);
}
onTap($('clip'), async () => {
  if (clip) return clip.stop();
  try {
    clip = new Clip($('video'), turn, window.DuckGallery);
    buzz(20);
    showClip();
    clipTimer = setInterval(showClip, 500);
    if (await clip.done) say('录像存进相册了');
    else say('手机存不下了，只留住了前面一段', true);
  } catch (error) { say('没录成 · ' + error.message, true); } finally {
    clearInterval(clipTimer);
    clip = null;
    showClip();
  }
});

// --- The moving 3D duck, in place of the camera picture ---
const POSE_NOTES = {stale: '鸭子的动作没更新', missing: '看不到实时动作'};
let duck3d = null, isLoadingDuck = false, canDrawDuck = true, poseState = '';
const poseLink = new PoseLink({
  open: () => new WebSocket(`ws://${location.hostname}:${POSE_PORT}/pose`),
  onPose: pose => { if (duck3d) duck3d.show(pose); else loadDuck(pose); },
  onState: state => { poseState = state; showPose(); },
});
async function loadDuck(pose) {
  if (isLoadingDuck) return;
  isLoadingDuck = true;
  try {
    const {Duck3D} = await import('./duck3d.js');
    duck3d = await Duck3D.load($('pose'), '/duck-remote/duck.bin');
    duck3d.show(pose);
    showPose();
  } catch {
    canDrawDuck = false; // The still picture remains, and the duck is not asked for poses.
    showPose();
    say('这台手机画不出 3D 鸭子', true);
  }
}
// With the camera on, the duck is a small box over the picture.
const isMini = () => videoState === 'live';
const THUMB_ROOM = 8; // Around a stick, for a thumb that lands beside it.
const EDGE = 4;
const boundsOf = element => { const {x, y, width, height} = element.getBoundingClientRect(); return {x, y, width, height}; };
const miniBox = new MiniBox($('pose'), {
  home: readSpot(document.body.dataset.spot), // Put there by the app.
  onHome: home => keep('spot/' + writeSpot(home)),
  isOn: () => document.body.classList.contains('mini'),
  bin: $('pose-bin'),
  onDrop: () => { buzz(30); choose({pose: 'off'}); say('小框关了，在菜单里能再打开'); },
  layout: () => {
    // Readings may be covered: the box is easily moved again. Stop, the menu, the row of keys and the sticks may not.
    const keys = document.querySelectorAll('header .menu-key,header .halt,nav,.video-keys-open .stage button');
    const sticks = [...document.querySelectorAll('.stick-zone .base')].map(boundsOf).map(({x, y, width, height}) =>
      ({x: x - THUMB_ROOM, y: y - THUMB_ROOM, width: width + 2 * THUMB_ROOM, height: height + 2 * THUMB_ROOM}));
    const side = Math.max(EDGE, parseFloat(getComputedStyle(document.documentElement).getPropertyValue('--cutout')) || 0);
    return {area: {x: side, y: EDGE, width: innerWidth - 2 * side, height: innerHeight - 2 * EDGE}, obstacles: [...sticks, ...[...keys].map(boundsOf).filter(({width}) => width > 0)]};
  },
});
window.addEventListener('resize', () => miniBox.settle());
function showPose() {
  const isWanted = canDrawDuck && isRunning && !isAtHome && (videoState === 'idle' || videoState === 'error' || settings.pose === 'on');
  if (isWanted) poseLink.start(); else { poseLink.stop(); poseState = ''; }
  const isShown = isWanted && duck3d !== null && poseState !== '' && poseState !== 'missing';
  document.body.classList.toggle('posing', isShown);
  document.body.classList.toggle('pose-old', poseState === 'stale');
  document.body.classList.toggle('mini', isShown && isMini());
  if (duck3d) duck3d.isTurnable = !isMini();
  duck3d?.pause(!isShown);
  if (isShown) miniBox.settle();
  $('pose-note').textContent = t(POSE_NOTES[poseState] ?? '');
  $('pose-note').hidden = !POSE_NOTES[poseState] || videoState === 'live' || videoState === 'connecting';
}

function showVideoKey() {
  $('video-toggle').lastElementChild.textContent = t({live: '关摄像头', connecting: '正在打开…', error: '没有画面，点这里重试'}[videoState] || '打开摄像头');
}
function showVideo(state, stats = '—') {
  videoState = state;
  if (state !== 'live') clip?.stop(); // Keeps what there is.
  document.body.classList.toggle('live', state === 'live');
  if (state !== 'live') showVideoKeys(false);
  showVideoKey();
  $('fps').textContent = stats;
  showFacts();
  showPose();
}
async function openVideo() {
  showVideo('connecting');
  try {
    if (!camera) {
      const {Camera} = await import('/camera.js');
      camera ??= new Camera($('video'), state => showVideo(state),
        stats => { if (videoState === 'live') $('fps').textContent = Number.isFinite(stats.fps) ? t('{0}帧', Math.round(stats.fps)) : '—'; },
        () => ({path: VIDEO_SIGNAL_PATH}));
    }
    if (wantsVideo && !document.hidden) camera.connect(location.hostname, VIDEO_PORT);
    else showVideo('idle');
  } catch { showVideo('error'); }
}
onTap($('video-toggle'), () => {
  wantsVideo = videoState !== 'live' && videoState !== 'connecting';
  if (wantsVideo) openVideo(); else if (camera) camera.disconnect(); else showVideo('idle');
});

// --- Lifecycle ---
function releaseSticks() {
  left.reset();
  right.reset();
  remote.stop();
}
async function start() {
  clearTimeout(statusTimer);
  isRunning = true;
  try {
    await remote.hello();
    if (!isRunning) return;
    autonomy.settle();
    watchStatus();
    if (!isSettingLoudness) readLoudness();
    if (wantsVideo && videoState !== 'live' && videoState !== 'connecting') openVideo(); else showPose();
  } catch (error) {
    if (!isRunning) return;
    showLink('error', error.message);
    statusTimer = setTimeout(start, RETRY_MS);
  }
}
function suspend() {
  isRunning = false;
  clip?.stop();
  clearTimeout(statusTimer);
  cancelHolds();
  releaseSticks();
  if (!isAtHome) autonomy.leave();
  source?.close();
  source = null;
  camera?.disconnect();
  showPose();
}
function resume() {
  if (document.hidden) return;
  if (!isRunning) start();
  else if (wantsVideo && videoState === 'idle') openVideo(); // It was put off while the page was still hidden.
}
document.addEventListener('visibilitychange', () => document.hidden ? suspend() : resume());
window.addEventListener('pagehide', suspend); // Also sent by the app the moment it leaves the foreground.
window.addEventListener('offline', suspend);
window.addEventListener('online', resume);
window.addEventListener('pageshow', resume);
start();
