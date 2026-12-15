// UI strings: English and Chinese, argument filling, fallback.
'use strict';
const { Strings, LANGS } = require('./Strings.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};

check('English is the default table', Strings.get('en', 'status.connected') === 'Connected');
check('Chinese is available', Strings.get('zh', 'status.connected') === '已连接');
check('the language list has both', LANGS.length === 2 && LANGS[0].id === 'en' && LANGS[1].id === 'zh');
check('an unknown language falls back to English', Strings.get('xx', 'status.connected') === 'Connected');
check('an unknown key returns itself', Strings.get('en', 'no.such.key') === 'no.such.key');

check('one argument is filled', Strings.get('en', 'toast.paired', ['Studio Mac']) === 'Paired with Studio Mac');
check('Chinese fills too', Strings.get('zh', 'toast.paired', ['Studio Mac']) === '已与 Studio Mac 配对');
check('several arguments are filled',
  Strings.get('en', 'retry', ['2', '3']) === 'Automatic retry #2 in ~3 s',
  Strings.get('en', 'retry', ['2', '3']));
check('an English string keeps its typography',
  Strings.get('en', 'headline.code').includes('other computer’s'));
check('a Chinese string is Chinese',
  Strings.get('zh', 'chip.pointer.here') === '指针在这台电脑上');

console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
process.exit(failures === 0 ? 0 : 1);
