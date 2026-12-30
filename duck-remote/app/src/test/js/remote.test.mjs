import test from 'node:test';
import assert from 'node:assert/strict';
import {Remote, LOUDNESS, nearestLoudness} from '../../main/assets/pad/remote.js';
import {nextAlerts, alertText} from '../../main/assets/pad/alerts.js';
import {batteryPercent} from '../../main/assets/pad/battery.js';
import {RunTime, leftText} from '../../main/assets/pad/run-time.js';
import {homeFacts} from '../../main/assets/pad/facts.js';
import {readSettings, writeSettings} from '../../main/assets/pad/settings.js';
import {Autonomy, autonomyText} from '../../main/assets/pad/autonomy.js';
import {pickClipType, uprightSize, clockText} from '../../main/assets/pad/capture.js';
import {readPose, PoseLink} from '../../main/assets/pad/pose-link.js';
import {readFileSync, readdirSync} from 'node:fs';
import {t, tr, nameFrom, toTraditional, setLanguage} from '../../main/assets/pad/words.js';
import {ENGLISH} from '../../main/assets/pad/english.js';
import {MiniBox, BIN_AFTER_MS, nearestFree, readSpot, writeSpot} from '../../main/assets/pad/mini-box.js';
import {stickVector} from '../../main/assets/pad/stick.js';

const wait = ms => new Promise(done => setTimeout(done, ms));
function setup(answer = () => ({})) {
  const sent = [], events = [];
  const remote = new Remote({
    fetch: async (path, options) => {
      const body = options.body ? JSON.parse(options.body) : null;
      sent.push({path, ...body});
      const {status = 200, delay = 0, ...data} = answer(path, body) || {};
      if (delay) await wait(delay);
      return {ok: status < 400, status, json: async () => ({accepted: status < 400, ...data})};
    },
    onStop: () => events.push('stop'), onError: message => events.push(message), onMode: mode => events.push(mode),
  });
  return {remote, sent, events, frames: () => sent.filter(row => row.action === 'webpad_state')};
}

test('a held stick repeats, and letting go sends neutral at once and then nothing', async () => {
  const {remote, frames} = setup();
  remote.setAxes({ly: -1});
  await wait(350);
  assert.ok(frames().length >= 3);
  assert.equal(frames()[0].frame.axes.ly, -1);
  const before = frames().length;
  remote.setAxes({ly: 0});
  await wait(5);
  assert.equal(frames().length, before + 1);
  assert.equal(frames().at(-1).frame.axes.ly, 0);
  await wait(250);
  assert.equal(frames().length, before + 1);
});

test('both sticks work together', async () => {
  const {remote, frames} = setup();
  remote.setAxes({ly: -1});
  remote.setAxes({rx: .5});
  await wait(150);
  assert.deepEqual([frames().at(-1).frame.axes.ly, frames().at(-1).frame.axes.rx], [-1, .5]);
  remote.setAxes({ly: 0});
  await wait(150);
  assert.deepEqual([frames().at(-1).frame.axes.ly, frames().at(-1).frame.axes.rx], [0, .5]);
  await remote.stop();
});

test('letting go does not wait for a slow frame, and no movement follows', async () => {
  const {remote, sent, frames} = setup((path, body) => ({delay: body?.frame?.axes.ly ? 200 : 0}));
  remote.setAxes({ly: -1});
  await wait(30);
  await remote.stop();
  assert.equal(sent.at(-1).path, '/api/mobile/release');
  await wait(350);
  assert.equal(frames().length, 1);
});

test('letting go before the first connection finishes never moves the duck', async () => {
  const {remote, frames} = setup((path, body) => ({delay: body?.action === 'connect' ? 60 : 0}));
  remote.setAxes({ly: -1});
  remote.setAxes({ly: 0});
  await wait(150);
  assert.equal(frames().length, 0);
});

test('a rejected frame stops driving, centres the sticks and reports why', async () => {
  const {remote, sent, events} = setup((path, body) => body?.frame?.axes.ly ? {status: 409, error: '还没起立'} : {});
  remote.setAxes({ly: -1});
  await wait(250);
  assert.deepEqual(events, ['stop', '还没起立']);
  assert.equal(sent.at(-1).path, '/api/mobile/release');
});

test('a button is always released, even when the press fails', async () => {
  const {remote, sent} = setup((path, body) => body?.frame?.buttons.length ? {status: 503, error: 'x'} : {});
  await assert.rejects(remote.tap('select'));
  assert.equal(sent.at(-1).path, '/api/mobile/release');
});

test('a button is pressed, then seen coming back up, without a cancelling release', async () => {
  const {remote, sent, frames} = setup();
  await remote.tap('select');
  assert.deepEqual(frames().map(row => row.frame.buttons), [['select'], []]);
  assert.ok(!sent.some(row => row.path.endsWith('release')));
});

test('a quack while driving is one press and keeps the duck walking', async () => {
  const {remote, frames} = setup();
  remote.setAxes({ly: -1});
  await wait(30);
  remote.call();
  await wait(350);
  assert.equal(frames().filter(row => row.frame.axes.rt === 1).length, 1);
  assert.deepEqual([frames().at(-1).frame.axes.ly, frames().at(-1).frame.axes.rt], [-1, 0]);
  await remote.stop();
});

test('a button press ends stick movement first and sequence numbers only grow', async () => {
  const {remote, sent, frames} = setup();
  remote.setAxes({ly: -1});
  await wait(20);
  await remote.tap('y');
  const last = frames().at(-2);
  assert.deepEqual([last.frame.buttons, last.frame.axes.ly], [['y'], 0]);
  const order = sent.map(row => row.seq);
  assert.deepEqual(order, [...order].sort((a, b) => a - b));
});

test('play dead is cancelled when the app is left; other skills need no release', async () => {
  const {remote, sent} = setup((path, body) => body?.skill === 'play_dead' ? {play_dead_hold_ms: 5000} : {});
  await remote.skill('roulade');
  await remote.stop();
  assert.ok(!sent.some(row => row.path.endsWith('release')));
  await remote.skill('play_dead');
  await remote.stop();
  assert.equal(sent.at(-1).path, '/api/mobile/release');
});

test('leaving while a button is being prepared cancels the button', async () => {
  const {remote, frames} = setup((path, body) => ({delay: body?.action === 'connect' ? 60 : 0}));
  const tapping = remote.tap('start');
  await wait(10);
  await remote.stop();
  await tapping;
  assert.equal(frames().length, 0);
});

test('stick vector is limited to the circle and can be horizontal only', () => {
  assert.deepEqual(stickVector(30, 0, 60), {x: .5, y: 0});
  const far = stickVector(300, -400, 50);
  assert.ok(Math.abs(Math.hypot(far.x, far.y) - 1) < 1e-9 && far.y < 0);
  assert.deepEqual(stickVector(30, 50, 60, true), {x: .5, y: 0});
});

test('head mode: after a network stall the duck is asked first and never walks', async () => {
  let mode = 'head', isStalled = false;
  const {remote, frames, events} = setup((path, body) => {
    if (body?.frame?.axes.ly && !isStalled) { isStalled = true; setTimeout(() => { mode = 'drive'; }, 600); return {delay: 750, input_mode: 'head'}; }
    return {input_mode: mode};
  });
  await remote.tap('start');
  const before = frames().length;
  remote.setAxes({ly: -1});
  await wait(1200);
  assert.equal(frames().slice(before).filter(row => row.frame.axes.ly).length, 1);
  assert.ok(events.includes('摇杆模式变了，请松手再推'));
  assert.equal(events.at(-1), 'drive');
});

test('a late failure of an old let-go does not release a new hold', async () => {
  let neutrals = 0;
  const {remote, sent} = setup((path, body) =>
    body?.frame && !body.frame.axes.ly && ++neutrals === 1 ? {delay: 150, status: 409, error: 'old'} : {});
  remote.setAxes({ly: -1});
  await wait(20);
  remote.setAxes({ly: 0});
  remote.setAxes({ly: -1});
  await wait(300);
  assert.ok(!sent.some(row => row.path.endsWith('release')));
  await remote.stop();
});

test('a button pressed while driving keeps the mode: neutral first, no release', async () => {
  const {remote, sent} = setup();
  remote.setAxes({ly: -1});
  await wait(20);
  assert.equal(await remote.tap('y'), true);
  assert.ok(!sent.some(row => row.path.endsWith('release')));
});

test('leaving between press and release of a button reports it as not done', async () => {
  const {remote, frames} = setup((path, body) => ({delay: body?.frame?.buttons.length ? 50 : 0}));
  const tapping = remote.tap('select');
  await wait(20);
  await remote.stop();
  assert.equal(await tapping, false);
  assert.equal(frames().length, 1);
});

test('a quack does not make the app forget a running play-dead', async () => {
  const {remote, sent} = setup((path, body) => body?.skill ? {play_dead_hold_ms: 5000} : {});
  await remote.skill('play_dead');
  remote.call();
  await wait(150);
  await remote.stop();
  assert.equal(sent.at(-1).path, '/api/mobile/release');
});

test('the stop button tells the duck even when nothing is held', async () => {
  const {remote, sent} = setup();
  await remote.stopNow();
  assert.deepEqual(sent.map(row => row.path), ['/api/mobile/release']);
});

test('the stop button ends driving at once: one release, then no more movement', async () => {
  const {remote, sent, events} = setup();
  remote.setAxes({ly: -1});
  await wait(150);
  const before = sent.length;
  await remote.stopNow();
  await wait(250);
  assert.deepEqual(sent.slice(before).map(row => row.path), ['/api/mobile/release']);
  assert.ok(sent.at(-1).seq > sent[before - 1].seq);
  assert.equal(events.at(-1), 'stop');
});

test('the stop button cancels a button press that is still under way', async () => {
  const {remote, frames} = setup((path, body) => ({delay: body?.action === 'connect' ? 50 : 0}));
  const tapping = remote.tap('start');
  await wait(20);
  await remote.stopNow();
  assert.equal(await tapping, false);
  assert.equal(frames().length, 0);
});

test('the stop button asks twice and then reports that the duck did not confirm', async () => {
  const {remote, sent} = setup(() => ({status: 500, error: 'down'}));
  await assert.rejects(remote.stopNow());
  assert.equal(sent.length, 2);
});

test('loudness is read and set, and reports what the duck confirms', async () => {
  const {remote, sent} = setup((path, body) => ({audio: {volume: body.volume ?? 53}}));
  assert.equal(await remote.loudness(), 53);
  assert.equal(await remote.loudness(20), 20);
  assert.deepEqual(sent.map(row => [row.action, row.volume]), [['get_volume', undefined], ['set_volume', 20]]);
});

test('changing the loudness while driving does not interrupt the stick', async () => {
  const {remote, events, frames} = setup((path, body) => body?.action === 'set_volume' ? {delay: 150, audio: {volume: body.volume}} : {input_mode: 'drive'});
  remote.setAxes({ly: -1});
  await wait(120);
  const before = frames().length;
  await remote.loudness(100);
  assert.ok(frames().length > before);
  assert.ok(frames().every(row => row.frame.axes.ly === -1));
  assert.ok(!events.includes('stop'));
  await remote.stop();
});

test('an unconfirmed loudness is an error', async () => {
  const {remote} = setup(() => ({audio: {volume: null}}));
  await assert.rejects(remote.loudness(50), /音量/);
});

test('the nearest offered loudness is shown', () => {
  assert.deepEqual([0, 20, 53, 80, 100].map(volume => LOUDNESS[nearestLoudness(volume)].name), ['小', '小', '中', '大', '大']);
});

test('shutting down lets go of the stick first and needs a confirmation', async () => {
  const {remote, sent, events} = setup(path => path.endsWith('shutdown') ? {shutdown_requested: true} : {});
  remote.setAxes({ly: -1});
  await wait(130);
  await remote.shutDown();
  const paths = sent.map(row => row.path);
  assert.ok(paths.indexOf('/api/mobile/release') < paths.indexOf('/api/mobile/shutdown'));
  assert.ok(events.includes('stop'));
  const after = sent.length;
  await wait(250);
  assert.equal(sent.length, after);
  await assert.rejects(setup().remote.shutDown(), /关机/);
});

test('heat and an empty battery raise an alert that does not flicker', () => {
  const calm = {isHot: false, isEmpty: false};
  assert.deepEqual(nextAlerts(calm, {cpu_temp_c: 89, battery_v: 7.4}), calm);
  const hot = nextAlerts(calm, {cpu_temp_c: 90, battery_v: 7.4});
  assert.equal(hot.isHot, true);
  assert.equal(nextAlerts(hot, {cpu_temp_c: 87, battery_v: 7.4}).isHot, true);
  assert.equal(nextAlerts(hot, {cpu_temp_c: 84, battery_v: 7.4}).isHot, false);
  const empty = nextAlerts(calm, {cpu_temp_c: 60, battery_v: 6.8});
  assert.equal(empty.isEmpty, true);
  assert.equal(nextAlerts(empty, {battery_v: 7.0}).isEmpty, true);
  assert.equal(nextAlerts(empty, {battery_v: 7.3}).isEmpty, false);
  assert.deepEqual(nextAlerts(calm, {cpu_temp_c: null, battery_v: 0}), calm);
  assert.match(alertText({isHot: true, isEmpty: true}, {cpu_temp_c: 103.9, battery_v: 6.8}), /104°C/);
  assert.match(alertText(empty, {battery_v: 6.8}), /6\.8V/);
  assert.equal(alertText(calm, {}), '');
});

test('the battery percentage follows the duck firmware scale in steps of five', () => {
  assert.deepEqual([8.4, 8.2, 7.9, 7.4, 6.6, 6].map(batteryPercent), [100, 100, 80, 50, 0, 0]);
  assert.deepEqual([undefined, NaN, 0, 5].map(batteryPercent), [null, null, null, null]);
});

/** Drives for some minutes, one reading every 5 seconds, the voltage swaying with each step. */
function drain(runTime, {from, perMinute, minutes, start = 1e9}) {
  for (let second = 0; second <= minutes * 60; second += 5)
    runTime.report(from - perMinute * second / 60 + (second % 15 ? 0.03 : -0.06), start + second * 1000);
}
test('the time left is unknown at first, then follows how fast the battery falls', () => {
  const learned = [], runTime = new RunTime('', minutes => learned.push(minutes));
  drain(runTime, {from: 8.2, perMinute: 0.02, minutes: 8}); // A full pack is 1.6 V, so 80 minutes.
  assert.equal(runTime.minutesLeft, null);
  drain(runTime, {from: 8.04, perMinute: 0.02, minutes: 12, start: 1e9 + 8 * 60_000 + 5000});
  assert.ok(Math.abs(learned[learned.length - 1] - 80) <= 6, String(learned));
  assert.ok(Math.abs(runTime.minutesLeft - 60) <= 7, String(runTime.minutesLeft));
});
test('the pace learned before is used at once, and nonsense is not', () => {
  const known = new RunTime('80', () => {});
  known.report(7.4, 1e9);
  assert.equal(Math.round(known.minutesLeft), 40);
  known.report(undefined, 1e9 + 1000);
  assert.equal(Math.round(known.minutesLeft), 40);
  for (const full of [undefined, '', '3', '9999', 'x']) {
    const runTime = new RunTime(full, () => {});
    runTime.report(7.4, 1e9);
    assert.equal(runTime.minutesLeft, null);
  }
});
test('a steady or charging battery and a long silence teach nothing', () => {
  const learned = [], runTime = new RunTime('80', minutes => learned.push(minutes));
  drain(runTime, {from: 7.5, perMinute: 0, minutes: 20});
  drain(runTime, {from: 7.5, perMinute: -0.03, minutes: 20, start: 2e9});
  drain(runTime, {from: 8.1, perMinute: 0.02, minutes: 8, start: 3e9});
  drain(runTime, {from: 7.0, perMinute: 0.02, minutes: 8, start: 4e9});
  assert.deepEqual(learned, []);
});
test('the drop when the duck starts to walk is not taken for an emptying battery', () => {
  for (const idle of [3, 5, 8]) {
    const learned = [], runTime = new RunTime('', minutes => learned.push(minutes));
    drain(runTime, {from: 7.8, perMinute: 0, minutes: idle});
    drain(runTime, {from: 7.6, perMinute: 0, minutes: 15 - idle, start: 1e9 + idle * 60_000 + 5000});
    assert.deepEqual(learned, [], String(idle));
  }
});
test('the time left is told in rough steps', () => {
  assert.deepEqual([null, 0, 3, 52, 58, 61, 84, 118].map(leftText), ['', '约5分', '约5分', '约50分', '约1小时', '约1小时', '约1小时20分', '约2小时']);
  assert.equal(homeFacts({battery_v: 7.9}, calm, 'live', '约50分').battery.note, '还能用约50分');
  assert.equal(homeFacts({battery_v: 6.9}, calm, 'live', '约15分').battery.note, '不多了，早点充');
});

const calm = {isHot: false, isEmpty: false};
test('the start page shows a healthy duck as fine', () => {
  const facts = homeFacts({battery_v: 7.9, hottest_servo_c: 38.4, cpu_temp_c: 62}, calm, 'live');
  assert.deepEqual(facts.battery, {value: '约 80%', note: '够用', isBad: false});
  assert.deepEqual(facts.heat, {value: '芯片 62°C', note: '舵机 38°C', isBad: false});
  assert.equal(facts.eye.value, '画面正常');
});

test('the start page warns about heat, an empty battery and a missing picture', () => {
  const facts = homeFacts({battery_v: 6.8, hottest_servo_c: 38, cpu_temp_c: 104}, {isHot: true, isEmpty: true}, 'error');
  assert.deepEqual([facts.battery.isBad, facts.heat.isBad, facts.eye.isBad], [true, true, true]);
  assert.equal(homeFacts({battery_v: 7, cpu_temp_c: 84}, calm, 'live').heat.note, '有点热，少玩一会');
});

test('the start page never claims anything it was not told', () => {
  const facts = homeFacts({}, calm, 'idle');
  assert.deepEqual([facts.battery.value, facts.heat.value, facts.eye.value], ['—', '—', '还没打开']);
  assert.deepEqual(homeFacts({battery_v: 5, hottest_servo_c: 30}, calm, 'connecting').battery, {value: '5.0V', note: '看不出电量', isBad: false});
});

test('looks are kept as one word and damaged values fall back to the default', () => {
  const defaults = {size: 'medium', view: 'full', pace: 'normal', pose: 'on', lang: 'hans'};
  assert.deepEqual(readSettings(undefined), defaults);
  assert.deepEqual(readSettings('huge-<b>'), defaults);
  assert.deepEqual(readSettings('small-odd-slow'), {size: 'small', view: 'full', pace: 'slow', pose: 'on', lang: 'hans'});
  const chosen = {lang: 'en', pose: 'off', pace: 'slow', view: 'wide', size: 'small'};
  assert.equal(writeSettings(chosen), 'small-wide-slow-off-en');
  assert.deepEqual(readSettings(writeSettings(chosen)), chosen);
  assert.equal(readSettings('large-wide-slow-off-en').size, 'medium'); // The largest size is gone.
});

/** A duck that walks by itself; `fail(action, count)` may throw instead of answering. */
function walkingDuck({active = 'none', fail = () => {}, delay = {}} = {}) {
  const duck = {active, asked: [], person: {available: true, reason: ''}};
  duck.api = async (path, {action}, options) => {
    duck.asked.push(action + (options.keepalive ? '!' : ''));
    const count = duck.asked.filter(name => name === action).length;
    if (delay[action]) await wait(delay[action]);
    fail(action, count);
    if (action === 'person' || action === 'explore') duck.active = action;
    if (action === 'stop') duck.active = 'none';
    return {accepted: true, active: duck.active, person: duck.person};
  };
  return duck;
}
const failure = status => Object.assign(new Error('failed'), {status});

test('stop ends every kind of walking by itself, also when the computer started it', async () => {
  for (const active of ['explore', 'laser', 'person']) {
    const duck = walkingDuck({active}), autonomy = new Autonomy(duck.api);
    autonomy.active = active;
    await autonomy.stop();
    assert.deepEqual(duck.asked, ['stop']);
    assert.equal(autonomy.active, 'none');
  }
});
test('stop finds walking that has not been reported yet', async () => {
  const duck = walkingDuck({active: 'explore'}), autonomy = new Autonomy(duck.api);
  autonomy.active = 'none';
  await autonomy.stop();
  assert.deepEqual(duck.asked, ['status', 'stop']);
  assert.equal(duck.active, 'none');
});
test('stop sends no extra command to a duck that is not walking by itself', async () => {
  const duck = walkingDuck(), autonomy = new Autonomy(duck.api);
  await autonomy.stop();
  assert.deepEqual(duck.asked, ['status']);
});
test('stop works with older duck software, and never claims success without a clear answer', async () => {
  await new Autonomy(walkingDuck({fail: () => { throw failure(404); }}).api).stop();
  const silent = new Autonomy(walkingDuck({fail: () => { throw failure(503); }}).api);
  silent.report('none');
  await assert.rejects(silent.stop());
  const unclear = walkingDuck({active: 'unknown'});
  await new Autonomy(unclear.api).stop();
  assert.deepEqual(unclear.asked, ['status', 'stop']);
  const noCheck = walkingDuck({active: 'explore', fail: action => { if (action === 'status') throw failure(503); }});
  await new Autonomy(noCheck.api).stop();
  assert.equal(noCheck.active, 'none');
});
test('stop is repeated once and rejects when the duck never confirms', async () => {
  const once = walkingDuck({active: 'person', fail: (action, count) => { if (count === 1) throw failure(503); }});
  const first = new Autonomy(once.api);
  first.active = 'person';
  await first.stop();
  assert.deepEqual(once.asked, ['stop', 'stop']);
  const never = new Autonomy(walkingDuck({active: 'person', fail: () => { throw failure(503); }}).api);
  never.active = 'person';
  await assert.rejects(never.stop());
  const unknown = new Autonomy(walkingDuck({fail: () => { throw failure(503); }}).api);
  await assert.rejects(unknown.stop()); // Never heard from the duck: do not claim it stands still.
});
test('a stop pressed while following starts wins, even when it overtakes the start', async () => {
  const duck = walkingDuck({delay: {person: 40}}), autonomy = new Autonomy(duck.api);
  const starting = autonomy.follow();
  const stopping = autonomy.stop();
  assert.equal(autonomy.mayWalk, true);
  await stopping;
  assert.equal(await starting, false);
  assert.deepEqual(duck.asked, ['person', 'stop', 'stop']);
  assert.equal(duck.active, 'none');
});
test('a failed start is followed by a stop', async () => {
  const duck = walkingDuck({fail: action => { if (action === 'person') throw failure(undefined); }});
  await assert.rejects(new Autonomy(duck.api).follow(), /failed/);
  assert.deepEqual(duck.asked, ['person', 'stop']);
});
test('leaving the app ends following once, but not what others started', async () => {
  const duck = walkingDuck(), autonomy = new Autonomy(duck.api);
  assert.equal(await autonomy.follow(), true);
  autonomy.active = 'none'; // A report from just before the start.
  autonomy.leave();
  autonomy.leave();
  await wait(5);
  assert.deepEqual(duck.asked, ['person', 'stop!']);
  autonomy.report('explore');
  autonomy.leave();
  assert.equal(duck.asked.length, 2);
  assert.equal(await new Promise(done => { autonomy.report('none'); done(autonomy.active); }), 'none');
  const other = walkingDuck(), phone = new Autonomy(other.api);
  await phone.follow();
  phone.report('person');
  phone.report('explore'); // Stopped at the computer, which then started something else.
  phone.leave();
  assert.deepEqual(other.asked, ['person']);
});
test('a stop that got lost while leaving is sent again after coming back', async () => {
  let isOffline = false;
  const duck = walkingDuck({fail: () => { if (isOffline) throw failure(undefined); }}), autonomy = new Autonomy(duck.api);
  await autonomy.follow();
  isOffline = true;
  autonomy.leave();
  await wait(5);
  assert.equal(duck.active, 'person');
  isOffline = false;
  autonomy.settle();
  await wait(5);
  assert.equal(duck.active, 'none');
  autonomy.settle();
  assert.deepEqual(duck.asked, ['person', 'stop!', 'stop!']);
});
test('leaving during the start stops the duck once the start is through', async () => {
  const duck = walkingDuck({delay: {person: 40}}), autonomy = new Autonomy(duck.api);
  const starting = autonomy.follow();
  autonomy.leave();
  assert.equal(await starting, false);
  await wait(5);
  assert.equal(duck.active, 'none');
});
test('silence after walking keeps the warning; silence before does not raise one', () => {
  const autonomy = new Autonomy(async () => ({}));
  autonomy.report(undefined);
  assert.deepEqual([autonomy.isLive, autonomy.isCertain], [false, true]);
  autonomy.report('person');
  autonomy.report(null);
  assert.deepEqual([autonomy.isLive, autonomy.isCertain], [true, false]);
  autonomy.report('none');
  assert.deepEqual([autonomy.isLive, autonomy.isCertain], [false, true]);
});
test('the reason why following cannot start is in plain words', async () => {
  const duck = walkingDuck(), autonomy = new Autonomy(duck.api);
  assert.equal(await autonomy.whyNotFollow(), '');
  duck.person = {available: false, reason: '请先进入运动模式并等待机器人就绪。'};
  assert.match(await autonomy.whyNotFollow(), /起立/);
  duck.person = {available: false, reason: '模型缺失'};
  assert.equal(await autonomy.whyNotFollow(), '模型缺失');
  duck.active = 'explore';
  assert.match(await autonomy.whyNotFollow(), /先按停止/);
  assert.match(await new Autonomy(walkingDuck({fail: () => { throw failure(404); }}).api).whyNotFollow(), /太旧/);
});
test('the line about walking by itself follows what the duck sees', () => {
  const say = (follow, policy_enabled = true) => autonomyText('person', {follow, policy_enabled});
  assert.equal(autonomyText('none'), '');
  assert.equal(autonomyText(null), '');
  assert.match(autonomyText('explore'), /到处走/);
  assert.match(autonomyText('laser'), /红点/);
  assert.match(say(null), /准备/);
  assert.match(say({camera: 'mediad is not answering'}), /认不了/);
  assert.match(say({camera: 'looking at x'}), /正在找人/);
  assert.match(say({seen: {person: 1}}), /看见你/);
  const locked = {target: 'person', seen: {person: 1}, walk: true, head: true, twist: [0.1, 0, 0]};
  assert.match(say(locked), /看着你/);
  assert.match(say({...locked, seen: {person: 0}}), /看不到/);
  assert.match(say({...locked, clipped: true}), /脚/);
  assert.match(say(locked, false), /只转头/);
  assert.match(say({...locked, twist: [0, 0, 0]}), /跟前/);
});
test('clips prefer mp4 and fall back to what the phone can make', () => {
  assert.match(pickClipType(() => true), /mp4/);
  assert.match(pickClipType(type => type.startsWith('video/webm')), /webm/);
  assert.equal(pickClipType(() => false), null);
});
test('a sideways picture is kept upright', () => {
  assert.deepEqual(uprightSize(640, 480, 90), {width: 480, height: 640});
  assert.deepEqual(uprightSize(640, 480, 270), {width: 480, height: 640});
  assert.deepEqual(uprightSize(640, 480, 180), {width: 640, height: 480});
});
test('the clip clock counts minutes and seconds', () => {
  assert.deepEqual([0, 9999, 61000, 600000].map(clockText), ['0:00', '0:09', '1:01', '10:00']);
});
const POSE = JSON.stringify({j: Array(15).fill(0.1), g: [0, 0, -1], y: 1});
test('a pose keeps what is known and refuses nonsense', () => {
  assert.deepEqual(readPose(POSE), {joints: Array(15).fill(0.1), gravity: [0, 0, -1], yaw: 1});
  assert.deepEqual(readPose(JSON.stringify({j: [null, 'x', ...Array(13).fill(0)], g: [1], y: null})),
    {joints: [null, null, ...Array(13).fill(0)], gravity: null, yaw: null});
  for (const text of ['', 'null', '{}', '{"j":[1]}']) assert.equal(readPose(text), null);
});
function poseSetup() {
  const sockets = [], states = [], poses = [];
  const link = new PoseLink({
    open: () => { const socket = {isClosed: false, close() { this.isClosed = true; }}; sockets.push(socket); return socket; },
    onPose: pose => poses.push(pose), onState: state => states.push(state),
  });
  return {link, sockets, states, poses};
}
test('the pose link reports live, stale and missing, and tries again', context => {
  context.mock.timers.enable({apis: ['setTimeout']});
  const {link, sockets, states, poses} = poseSetup();
  link.start();
  link.start();
  assert.equal(sockets.length, 1);
  sockets[0].onclose();
  assert.deepEqual(states, ['missing']);
  context.mock.timers.tick(4000);
  sockets[1].onopen();
  sockets[1].onmessage({data: POSE});
  assert.deepEqual([states.at(-1), poses.length], ['live', 1]);
  context.mock.timers.tick(2000);
  context.mock.timers.tick(200);
  assert.deepEqual([states.at(-1), sockets[1].isClosed], ['stale', false]);
  sockets[1].onmessage({data: POSE}); // Only quiet for a while: the same connection goes on.
  assert.deepEqual([states.at(-1), sockets.length], ['live', 2]);
  for (const ms of [2000, 200, 30000]) context.mock.timers.tick(ms);
  assert.equal(sockets[1].isClosed, true);
  context.mock.timers.tick(4000);
  assert.equal(sockets.length, 3);
  context.mock.timers.tick(5000); // No answer at all.
  assert.deepEqual([states.at(-1), sockets[2].isClosed], ['missing', true]);
});
test('a stopped pose link stays quiet', context => {
  context.mock.timers.enable({apis: ['setTimeout']});
  const {link, sockets, states, poses} = poseSetup();
  link.start();
  sockets[0].onopen();
  link.stop();
  sockets[0].onmessage({data: POSE});
  sockets[0].onclose();
  context.mock.timers.tick(20000);
  assert.deepEqual([sockets.length, states.length, poses.length, sockets[0].isClosed], [1, 0, 0, true]);
  link.start();
  assert.equal(sockets.length, 2);
});
test('the small box stays where it is put, on screen and off the controls', () => {
  const area = {x: 0, y: 0, width: 640, height: 360}, size = {width: 100, height: 100};
  const stick = {x: 30, y: 200, width: 130, height: 130};
  assert.deepEqual(nearestFree({x: 300, y: 100}, size, area, [stick]), {x: 300, y: 100});
  assert.deepEqual(nearestFree({x: 900, y: -50}, size, area, []), {x: 540, y: 0});
  const moved = nearestFree({x: 40, y: 180}, size, area, [stick]);
  assert.ok(moved.y + 100 <= 200 || moved.x >= 160);
  assert.equal(nearestFree({x: 0, y: 0}, size, area, [area]), null);
});
test('the place of the small box survives being kept, and nonsense is the first place', () => {
  assert.equal(writeSpot({x: 0.4567, y: 1.2}), '457-1000');
  assert.deepEqual(readSpot('457-1000'), {x: 0.457, y: 1});
  for (const text of [undefined, '', 'a-b', '1', '-5-3', '99999-1']) assert.deepEqual(readSpot(text), {x: 0, y: 0.2});
});
/** A stand-in for an element that can be touched. */
function fakeElement(extra = {}) {
  const classes = new Set(), handlers = {};
  return {classes, offsetWidth: 100, offsetHeight: 100, style: {setProperty() {}}, setPointerCapture() {},
    classList: {add: name => classes.add(name), remove: name => classes.delete(name), toggle: (name, isOn) => isOn ? classes.add(name) : classes.delete(name)},
    addEventListener: (type, handler) => { handlers[type] = handler; },
    touch: (type, clientX, clientY) => handlers[type]({pointerId: 1, clientX, clientY}), ...extra};
}
function boxSetup(context) {
  context.mock.timers.enable({apis: ['setTimeout']});
  Object.assign(globalThis, {innerWidth: 800, innerHeight: 400});
  const box = fakeElement(), done = [];
  const bin = fakeElement({hidden: true, getBoundingClientRect: () => ({left: 0, right: 800, top: 0, bottom: 38})});
  new MiniBox(box, {home: {x: 0, y: 0}, isOn: () => true, bin, onHome: () => done.push('home'), onDrop: () => done.push('drop'),
    layout: () => ({area: {x: 0, y: 0, width: 800, height: 400}, obstacles: []})});
  return {box, bin, done};
}
test('a box held and let go over the bin is dropped', context => {
  const {box, bin, done} = boxSetup(context);
  box.touch('pointerdown', 50, 50);
  assert.equal(bin.hidden, true);
  context.mock.timers.tick(BIN_AFTER_MS);
  assert.equal(bin.hidden, false);
  box.touch('pointermove', 400, 20);
  assert.ok(bin.classes.has('open') && box.classes.has('over-bin'));
  box.touch('pointerup', 400, 20);
  assert.deepEqual([done, bin.hidden, bin.classes.size, box.classes.size], [['drop'], true, 0, 0]);
});
test('a box is only moved when let go elsewhere, too soon, or when the phone takes the touch', context => {
  const {box, bin, done} = boxSetup(context);
  for (const [held, end, x, y] of [[BIN_AFTER_MS, 'pointerup', 600, 100], [BIN_AFTER_MS - 1, 'pointerup', 400, 20], [BIN_AFTER_MS, 'pointercancel', 400, 20]]) {
    box.touch('pointerdown', 50, 50);
    context.mock.timers.tick(held);
    box.touch('pointermove', x, y);
    box.touch(end, x, y);
    context.mock.timers.tick(BIN_AFTER_MS);
    assert.equal(bin.hidden, true);
  }
  assert.deepEqual(done, ['home', 'home', 'home']);
});
const PAD = new URL('../../main/assets/pad/', import.meta.url);
/** Every Chinese text in the page and the scripts, apart from the word lists themselves. */
function chineseTexts() {
  const isChinese = text => /[\u4e00-\u9fff]/.test(text);
  const html = readFileSync(new URL('index.html', PAD), 'utf8').replace(/<div[^>]*translate="no">.*?<\/div>/g, '');
  const texts = [...html.matchAll(/>([^<]+)</g), ...html.matchAll(/aria-label="([^"]+)"/g)].map(match => match[1].trim());
  for (const name of readdirSync(PAD).filter(file => file.endsWith('.js') && !/^(words|english|three|pose\.js)/.test(file))) {
    const code = readFileSync(new URL(name, PAD), 'utf8').replace(/^\s*\/\/.*$/gm, '');
    assert.ok(![...code.matchAll(/`[^`]*`/g)].some(([text]) => isChinese(text)), name + ' has a Chinese template text');
    texts.push(...[...code.matchAll(/'((?:[^'\\\n]|\\.)*)'/g)].map(match => match[1]));
  }
  return texts.flatMap(text => text.split(' · ')).filter(isChinese);
}
test('every text has an English one with the same blanks', () => {
  const matchedOnly = ['进入运动模式']; // Looked for in the duck's own words, never shown.
  const missing = chineseTexts().filter(text => !(text in ENGLISH) && !matchedOnly.includes(text));
  assert.deepEqual([...new Set(missing)], []);
  const blanks = text => [...text.matchAll(/\{\d\}/g)].map(String).sort().join();
  for (const [text, english] of Object.entries(ENGLISH)) {
    assert.equal(blanks(english), blanks(text), text);
    assert.doesNotMatch(english, /[\u4e00-\u9fff]/);
  }
});
test('texts follow the chosen language', () => {
  try {
    assert.equal(tr('没录成 · 还没有画面'), '没录成 · 还没有画面');
    setLanguage('hant');
    assert.equal(tr('录像存进相册了'), '錄影存進相簿了');
    assert.equal(t('芯片 {0}°C 太烫，请关机凉一凉', 90), '晶片 90°C 太燙，請關機涼一涼');
    setLanguage('en');
    assert.equal(tr('没录成 · 还没有画面'), 'Not recorded · No picture yet');
    assert.equal(tr('没录成 · 别的原因'), 'Not recorded · 别的原因');
    assert.deepEqual([nameFrom('开心', 'e_happy'), nameFrom('前滚翻', 'roulade'), nameFrom('', 'big_wave')], ['happy', 'Roll', 'big wave']);
    setLanguage('nonsense');
    assert.equal(t('停止'), '停止');
  } finally { setLanguage('hans'); }
});
test('no simplified character is left in traditional texts', () => {
  for (const text of Object.keys(ENGLISH)) assert.doesNotMatch(toTraditional(text), /[们这来时对开关连过还没钟头电脑录网页鸭启觉弯转里]|准备|松手/, text);
});
