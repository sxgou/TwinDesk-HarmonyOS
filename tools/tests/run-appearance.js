// Appearance: the stored theme/language mode, the system's value, and what wins.
'use strict';
const A = require('./Appearance.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};

// ---- modes ----
check('auto, light and dark are the theme modes',
  A.isThemeMode('auto') && A.isThemeMode('light') && A.isThemeMode('dark'));
check('a language code is not a theme mode', !A.isThemeMode('en') && !A.isThemeMode(''));
check('auto, en and zh are the language modes',
  A.isLangMode('auto') && A.isLangMode('en') && A.isLangMode('zh'));
check('light is not a language mode', !A.isLangMode('light'));

// ---- theme ----
check('Auto follows a dark system', A.resolveDark(A.MODE_AUTO, true) === true);
check('Auto follows a light system', A.resolveDark(A.MODE_AUTO, false) === false);
check('an explicit light beats a dark system', A.resolveDark(A.MODE_LIGHT, true) === false);
check('an explicit dark beats a light system', A.resolveDark(A.MODE_DARK, false) === true);
check('an unknown mode behaves like Auto', A.resolveDark('nope', true) === true);

// ---- language ----
check('Auto on a Simplified Chinese system is Chinese', A.resolveLang(A.MODE_AUTO, 'zh-Hans') === 'zh');
check('Auto on a Traditional Chinese system is Chinese too', A.resolveLang(A.MODE_AUTO, 'zh-Hant') === 'zh');
check('Auto on a bare zh is Chinese', A.resolveLang(A.MODE_AUTO, 'zh') === 'zh');
check('Auto on an English system is English', A.resolveLang(A.MODE_AUTO, 'en-US') === 'en');
check('Auto on a Japanese system is English', A.resolveLang(A.MODE_AUTO, 'ja-JP') === 'en');
check('Auto with no system language is English', A.resolveLang(A.MODE_AUTO, '') === 'en');
check('an explicit Chinese beats an English system', A.resolveLang(A.MODE_ZH, 'en-US') === 'zh');
check('an explicit English beats a Chinese system', A.resolveLang(A.MODE_EN, 'zh-Hans') === 'en');
check('an unknown mode behaves like Auto', A.resolveLang('nope', 'zh-Hans') === 'zh');

// ---- migration from the pre-0.9.8 keys ----
check('a stored theme wins over the legacy flag', A.migrateThemeMode('auto', true, true) === 'auto');
check('a legacy darkMode=true becomes dark', A.migrateThemeMode('', true, true) === 'dark');
check('a legacy darkMode=false becomes light', A.migrateThemeMode('', true, false) === 'light');
check('a fresh install follows the system', A.migrateThemeMode('', false, false) === 'auto');
check('a stored language wins over the legacy code', A.migrateLangMode('en', true, 'zh') === 'en');
check('a legacy language=zh stays Chinese', A.migrateLangMode('', true, 'zh') === 'zh');
check('a legacy language=en stays English', A.migrateLangMode('', true, 'en') === 'en');
check('garbage in the legacy language follows the system', A.migrateLangMode('', true, 'xx') === 'auto');
check('a fresh install follows the system language', A.migrateLangMode('', false, '') === 'auto');

// ---- labels ----
check('dark is labelled from the dark key', A.themeLabelKey(A.MODE_DARK) === 'appearance.dark');
check('light is labelled from the light key', A.themeLabelKey(A.MODE_LIGHT) === 'appearance.light');
check('auto is labelled from the auto key', A.themeLabelKey(A.MODE_AUTO) === 'appearance.auto');
check('an unknown mode is labelled as auto', A.themeLabelKey('nope') === 'appearance.auto');

console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
process.exit(failures === 0 ? 0 : 1);
