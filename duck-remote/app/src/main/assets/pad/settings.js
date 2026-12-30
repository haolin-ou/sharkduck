// How the controller looks and how hard it drives. The app itself keeps the choices: the page's own storage was lost on closing.

/** The allowed values; the first of each is the default. */
const CHOICES = {size: ['medium', 'small'], view: ['full', 'wide'],
  pace: ['normal', 'slow'],
  pose: ['on', 'off'],
  lang: ['hans', 'hant', 'en']}; // Stays last: the app reads it there.

/** 'small-wide-slow-on-en' → {size, view, pace, pose, lang}. Anything unknown or missing falls back to the default. */
export function readSettings(text = '') {
  const parts = text.split('-');
  return Object.fromEntries(Object.entries(CHOICES).map(([name, values], index) =>
    [name, values.includes(parts[index]) ? parts[index] : values[0]]));
}

export const writeSettings = settings => Object.keys(CHOICES).map(name => settings[name]).join('-');
