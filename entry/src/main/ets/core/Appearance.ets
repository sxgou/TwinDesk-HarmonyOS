// The Appearance card's two tri-state choices: a stored mode, the system's value, and the result.
//
// "auto" is what an install that never picked a theme or language has, so the app follows the
// system until the user chooses; an explicit choice then wins and is stored. The derivation lives
// here, away from the page, so the Node suite can cover it without a device.

export const MODE_AUTO: string = 'auto';
export const MODE_LIGHT: string = 'light';
export const MODE_DARK: string = 'dark';
export const MODE_EN: string = 'en';
export const MODE_ZH: string = 'zh';

const THEME_MODES: string[] = [MODE_AUTO, MODE_LIGHT, MODE_DARK];
const LANG_MODES: string[] = [MODE_AUTO, MODE_EN, MODE_ZH];

export function isThemeMode(value: string): boolean {
  return THEME_MODES.indexOf(value) >= 0;
}

export function isLangMode(value: string): boolean {
  return LANG_MODES.indexOf(value) >= 0;
}

/** The theme in force: an explicit choice wins, Auto follows the system. */
export function resolveDark(themeMode: string, systemDark: boolean): boolean {
  if (themeMode === MODE_DARK) {
    return true;
  }
  if (themeMode === MODE_LIGHT) {
    return false;
  }
  return systemDark;
}

/**
 * The UI language in force. The app ships English and Simplified Chinese, so every Chinese variant
 * (`zh-Hans`, `zh-Hant`, `zh-CN`, …) reads as Chinese and everything else as English.
 */
export function resolveLang(langMode: string, systemLanguage: string): string {
  if (langMode === MODE_EN || langMode === MODE_ZH) {
    return langMode;
  }
  return systemLanguage.toLowerCase().startsWith('zh') ? MODE_ZH : MODE_EN;
}

/**
 * The theme to use for a stored value. A value that is not one of the modes means the install
 * predates the tri-state setting (0.9.7 stored a `darkMode` boolean, and only when the user chose);
 * that choice is honoured once, otherwise the app follows the system.
 */
export function migrateThemeMode(stored: string, hasLegacy: boolean, legacyDark: boolean): string {
  if (isThemeMode(stored)) {
    return stored;
  }
  if (hasLegacy) {
    return legacyDark ? MODE_DARK : MODE_LIGHT;
  }
  return MODE_AUTO;
}

/** Same for the language, whose pre-0.9.8 value was the code itself ('en' or 'zh'). */
export function migrateLangMode(stored: string, hasLegacy: boolean, legacy: string): string {
  if (isLangMode(stored)) {
    return stored;
  }
  if (hasLegacy) {
    return isLangMode(legacy) ? legacy : MODE_AUTO;
  }
  return MODE_AUTO;
}

/** The string key of a theme chip's label, for the translated lookup inside the builder. */
export function themeLabelKey(mode: string): string {
  if (mode === MODE_DARK) {
    return 'appearance.dark';
  }
  if (mode === MODE_LIGHT) {
    return 'appearance.light';
  }
  return 'appearance.auto';
}
