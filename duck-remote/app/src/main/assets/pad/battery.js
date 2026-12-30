// Turns the pack voltage into what a driver understands.

// The duck's own scale (its firmware's BATTERY_EMPTY_V / BATTERY_FULL_V): a straight line between the two.
const EMPTY_V = 6.6, FULL_V = 8.2;
const LOWEST_PACK_V = 5.5; // Below this it is a bench supply or a bad reading, and a percentage would be a lie.
const STEP = 5;            // The voltage sags with every step the duck takes; finer numbers only flicker.

/** How full, 0 is empty and 1 is full (a fresh pack may be a little over), or null when the voltage says nothing about a battery. */
export const batteryShare = voltage => !Number.isFinite(voltage) || voltage < LOWEST_PACK_V ? null : (voltage - EMPTY_V) / (FULL_V - EMPTY_V);

/** 0-100 in steps of 5, or null when the voltage says nothing about a battery. */
export function batteryPercent(voltage) {
  const share = batteryShare(voltage);
  return share === null ? null : Math.round(Math.min(1, Math.max(0, share)) * 100 / STEP) * STEP;
}
