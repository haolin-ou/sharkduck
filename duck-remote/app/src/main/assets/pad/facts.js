// What the start page says about the duck before anyone drives it.
import {t} from './words.js';
import {batteryPercent} from './battery.js';

const LOW_PERCENT = 35;
const WARM_C = 80;
const UNKNOWN = {value: '—', note: '正在读取', isBad: false};
const degrees = value => Math.round(value) + '°C';

function batteryFact(voltage, isEmpty, left) {
  const percent = batteryPercent(voltage);
  if (percent === null) return Number.isFinite(voltage) ? {value: voltage.toFixed(1) + 'V', note: '看不出电量', isBad: false} : UNKNOWN;
  if (isEmpty) return {value: t('约 {0}%', percent), note: '快没电了，先充电', isBad: true};
  return {value: t('约 {0}%', percent), note: percent <= LOW_PERCENT ? '不多了，早点充' : left ? t('还能用{0}', left) : '够用', isBad: false};
}

function heatFact(servo, chip, isHot) {
  if (!Number.isFinite(servo) && !Number.isFinite(chip)) return UNKNOWN;
  const value = Number.isFinite(chip) ? t('芯片 {0}', degrees(chip)) : t('舵机 {0}', degrees(servo));
  if (isHot) return {value, note: '太烫，先关机凉凉', isBad: true};
  if (chip >= WARM_C) return {value, note: '有点热，少玩一会', isBad: false};
  return {value, note: Number.isFinite(chip) && Number.isFinite(servo) ? t('舵机 {0}', degrees(servo)) : '正常', isBad: false};
}

const EYE = {
  live: {value: '画面正常', note: '进去就能看到', isBad: false},
  error: {value: '没有画面', note: '进去后可以重试', isBad: true},
  connecting: {value: '正在连接', note: '稍等几秒', isBad: false},
};

/**
 * @param {{battery_v?: number, hottest_servo_c?: number, cpu_temp_c?: number}} status
 * @param {{isHot: boolean, isEmpty: boolean}} alerts
 * @param {string} videoState
 * @param {string} left how long the battery may still last, or ''
 */
export function homeFacts(status, alerts, videoState, left = '') {
  return {
    battery: batteryFact(status.battery_v, alerts.isEmpty, left),
    heat: heatFact(status.hottest_servo_c, status.cpu_temp_c, alerts.isHot),
    eye: EYE[videoState] ?? {value: '还没打开', note: '进去后可以打开', isBad: false},
  };
}
