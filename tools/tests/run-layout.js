// Keyboard layout swap for Mac shortcuts (Ctrl/Cmd + a letter).
'use strict';
const { KeyLayout, layoutName, inputMethodName, LAYOUTS } = require('./KeyLayout.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};

const us = new KeyLayout();
check('US: Ctrl is tracked', us.resolve('ControlLeft', '', true) === 'ControlLeft');
check('US: Cmd+Z stays on KeyZ', us.resolve('KeyZ', 'z', true) === 'KeyZ');
check('US: and its key-up follows', us.resolve('KeyZ', 'z', false) === 'KeyZ');
check('US: Ctrl released', us.resolve('ControlLeft', '', false) === 'ControlLeft');

const de = new KeyLayout();
de.setLayout('de');
check('German layout is named', layoutName('de') === 'German QWERTZ');
de.resolve('MetaLeft', '', true);
check('German: Cmd+Z (Z place on a US Mac) goes to the German Z key', de.resolve('KeyZ', 'z', true) === 'KeyY', de.resolve('KeyZ', 'z', true));
check('German: its key-up goes to the same key', de.resolve('KeyZ', 'z', false) === 'KeyY');
check('German: Cmd+Y goes to the German Y key', de.resolve('KeyY', 'y', true) === 'KeyZ');
de.resolve('MetaLeft', '', false);
check('German: without Cmd the place is kept', de.resolve('KeyY', 'y', true) === 'KeyY');

const fr = new KeyLayout();
fr.setLayout('fr');
fr.resolve('ControlLeft', '', true);
check('French: Ctrl+A goes to the AZERTY A key', fr.resolve('KeyA', 'a', true) === 'KeyQ');
check('French: Ctrl+Q goes to the AZERTY Q key', fr.resolve('KeyQ', 'q', true) === 'KeyA');
check('French: Ctrl+W goes to the AZERTY W key', fr.resolve('KeyW', 'w', true) === 'KeyZ');
fr.resolve('ControlLeft', '', false);

const dvorak = new KeyLayout();
dvorak.setLayout('dvorak');
dvorak.resolve('ControlLeft', '', true);
check('Dvorak: z is on the / key', dvorak.resolve('KeyZ', 'z', true) === 'Slash', dvorak.resolve('KeyZ', 'z', true));
check('Dvorak: s is on the ; key too', dvorak.resolve('KeyS', 's', true) === 'Semicolon');
check('Dvorak: m stays on M', dvorak.resolve('KeyM', 'm', true) === 'KeyM');
check('Dvorak: w is on the , key', dvorak.resolve('KeyW', 'w', true) === 'Comma');
check('Dvorak: v is on the . key', dvorak.resolve('KeyV', 'v', true) === 'Period');
dvorak.resolve('ControlLeft', '', false);

const colemak = new KeyLayout();
colemak.setLayout('colemak');
colemak.resolve('ControlLeft', '', true);
check('Colemak: Ctrl+E goes to the Colemak E key', colemak.resolve('KeyE', 'e', true) === 'KeyK');
check('Colemak: Ctrl+K goes to the Colemak K key', colemak.resolve('KeyK', 'k', true) === 'KeyN');
colemak.resolve('ControlLeft', '', false);

const reset = new KeyLayout();
reset.setLayout('de');
reset.resolve('MetaLeft', '', true);
check('a remapped key is held', reset.resolve('KeyZ', 'z', true) === 'KeyY');
reset.reset();
check('reset forgets the held mapping', reset.resolve('KeyZ', 'z', false) === 'KeyZ');

check('unknown layout falls back to US', layoutName('nope') === 'US QWERTY');
check('every layout has 26 letters', LAYOUTS.every((l) => new Set(l.letters.split('').filter((c) => /[a-z]/.test(c))).size === 26), LAYOUTS.map((l) => l.id));
check('IME language: Simplified Chinese', inputMethodName('zh-Hans') === 'Chinese (Simplified)');
check('IME language: Japanese', inputMethodName('ja') === 'Japanese');
check('IME language: unknown is shown as is', inputMethodName('xx') === 'xx');

console.log(failures === 0 ? '\nall checks passed' : '\n' + failures + ' checks failed');
process.exit(failures === 0 ? 0 : 1);
