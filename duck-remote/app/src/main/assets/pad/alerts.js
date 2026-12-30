import {t} from './words.js';
// Decides when the driver has to be told that the duck is too hot or nearly empty.

const HOT_C = 90, COOLED_C = 85;      // The duck's own software treats 95 as cooked: it slows down and walks worse.
const EMPTY_V = 6.9, RECOVERED_V = 7.1; // The voltage dips while walking, so clearing takes a bit more than raising.

/**
 * @param {{isHot: boolean, isEmpty: boolean}} before
 * @param {{cpu_temp_c?: number, battery_v?: number}} status
 */
export function nextAlerts(before, {cpu_temp_c: temperature, battery_v: voltage}) {
  return {
    isHot: Number.isFinite(temperature) && temperature >= (before.isHot ? COOLED_C : HOT_C),
    isEmpty: Number.isFinite(voltage) && voltage > 0 && voltage <= (before.isEmpty ? RECOVERED_V : EMPTY_V),
  };
}

/** What to show, or '' when all is well. Heat comes first: it is the more urgent one. */
export function alertText({isHot, isEmpty}, {cpu_temp_c: temperature, battery_v: voltage}) {
  if (isHot) return t('芯片 {0}°C 太烫，请关机凉一凉', Math.round(temperature));
  if (isEmpty) return t('电量快没了 {0}V，请充电', voltage.toFixed(1));
  return '';
}
