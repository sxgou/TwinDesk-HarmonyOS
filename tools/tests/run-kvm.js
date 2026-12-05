// Drives the real KvmDriven module (compiled to JS) with a stub injection bridge.
'use strict';
const entry = require('libentry.so');
const { Msg, T } = require('./Protocol.js');
const { KvmDriven } = require('./KvmDriven.js');

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

const sent = [];
let where = 'home';
let imLang = '';
const kvm = new KvmDriven((m) => sent.push(JSON.parse(JSON.stringify(m))), (w) => { where = w; }, () => {}, () => {}, (im) => { imLang = im; });
const moves = () => entry.__calls.filter((c) => c[0] === 'move');
const lastSent = () => sent[sent.length - 1];

kvm.configure(2560, 1600, 2);
check('setScreen gets the display numbers unchanged', entry.__state.screen[0] === 2560 && entry.__state.screen[1] === 1600, entry.__state.screen);

// ---- entry ----
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 7, mouse: true, side: 'left', offset: 0.5, crossingModifierV1: true }));
check('take accepted', lastSent().t === T.KVM_ACCEPT && lastSent().route === 7, lastSent());
check('mode is driven', kvm.where === 'driven' && where === 'driven');
const placed = moves()[moves().length - 1];
check('placed at the left edge, half way down', placed[1] === 1 && Math.abs(placed[2] - 800) <= 1, placed);

// The placement just injected; the move coalescer holds moves that arrive within
// MIN_INJECT_GAP_MS (8 ms) of the previous injection for a timer flush, so let the
// gap elapse and the next move go straight through.
sleep(10);

const before = moves().length;
kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 100, dy: 0 }));
check('move injected', moves().length === before + 1);
const afterMove = moves()[moves().length - 1];
check('moved 100 units right', Math.abs(afterMove[1] - 101) <= 1, afterMove);
check('no home while inside', sent.every((m) => m.t !== T.KVM_HOME));

// ---- keyboard ----
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'KeyC' }));
const keyDown = entry.__calls.filter((c) => c[0] === 'key').pop();
check('key down injected', keyDown && keyDown[1] === 'KeyC' && keyDown[2] === true, keyDown);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'KeyC' }));
const keyUp = entry.__calls.filter((c) => c[0] === 'key').pop();
check('key up injected', keyUp && keyUp[1] === 'KeyC' && keyUp[2] === false, keyUp);

// A German Mac's Cmd+Z (the Y place there, ch 'z') must press this PC's Z key.
kvm.setKeyboardLayout('de');
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'MetaLeft', ch: '' }));
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'KeyZ', ch: 'z' }));
const remappedDown = entry.__calls.filter((c) => c[0] === 'key').pop();
check('a shortcut is moved to this layout\'s letter key', remappedDown && remappedDown[1] === 'KeyY' && remappedDown[2] === true, remappedDown);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'KeyZ', ch: 'z' }));
const remappedUp = entry.__calls.filter((c) => c[0] === 'key').pop();
check('and its key-up goes to the same key', remappedUp && remappedUp[1] === 'KeyY' && remappedUp[2] === false, remappedUp);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'MetaLeft', ch: '' }));
kvm.setKeyboardLayout('us');

kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'KeyA', ch: 'a', im: 'zh-Hans' }));
check('the Mac input method is reported', imLang === 'zh-Hans', imLang);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'KeyA', ch: 'a' }));
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'KeyB', ch: 'b' }));
check('a typed key without im clears the input method', imLang === '', imLang);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'KeyB', ch: 'b' }));

// ---- wheel: wire dy +1 (DOM "down") must inject -1 (API "up") ----
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: 1, mode: 'line' }));
check('one line down is -40 vp', entry.__calls.find((c) => c[0] === 'wheel')[2] === -40, entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: -1, mode: 'line' }));
check('one line up is +40 vp', entry.__calls.find((c) => c[0] === 'wheel')[2] === 40, entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: -80, mode: 'pixel' }));
check('pixel deltas pass through', entry.__calls.find((c) => c[0] === 'wheel')[2] === 80, entry.__calls);
kvm.wheelSpeed = 2;
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: -10, mode: 'pixel' }));
check('wheel speed scales', entry.__calls.find((c) => c[0] === 'wheel')[2] === 20, entry.__calls);
kvm.wheelSpeed = 1;
kvm.invertScroll = true;
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: 1, mode: 'line' }));
check('invert flips the wheel', entry.__calls.find((c) => c[0] === 'wheel')[2] === 40, entry.__calls);
kvm.invertScroll = false;

// Shift + wheel pages in terminals, with Shift released around the key
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'ShiftLeft' }));
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: 1, mode: 'line' }));
const seq = entry.__calls.filter((c) => c[0] === 'key');
const tail = seq.slice(-4);
check('shift+wheel down pages down with shift restored',
  tail.length === 4 &&
  tail[0][1] === 'ShiftLeft' && tail[0][2] === false &&
  tail[1][1] === 'PageDown' && tail[1][2] === true &&
  tail[2][1] === 'PageDown' && tail[2][2] === false &&
  tail[3][1] === 'ShiftLeft' && tail[3][2] === true, tail);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: -1, mode: 'line' }));
const seqUp = entry.__calls.filter((c) => c[0] === 'key');
check('shift+wheel up pages up', seqUp.some((c) => c[1] === 'PageUp' && c[2] === true), seqUp);
kvm.handle(Object.assign(new Msg(T.K_KEY_UP), { code: 'ShiftLeft' }));
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_WHEEL), { dx: 0, dy: 1, mode: 'line' }));
check('without shift the wheel stays an axis scroll',
  entry.__calls.some((c) => c[0] === 'wheel') && !entry.__calls.some((c) => c[0] === 'key'), entry.__calls);

// ---- button ----
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 0 }));
check('left button is OHOS 0', entry.__calls.some((c) => c[0] === 'button' && c[1] === 0 && c[2] === true), entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 1 }));
check('right button is OHOS 2', entry.__calls.some((c) => c[0] === 'button' && c[1] === 2 && c[2] === true), entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 2 }));
check('middle button is OHOS 1', entry.__calls.some((c) => c[0] === 'button' && c[1] === 1 && c[2] === true), entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 3 }));
check('back button is OHOS 4', entry.__calls.some((c) => c[0] === 'button' && c[1] === 4 && c[2] === true), entry.__calls);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 4 }));
check('forward button is OHOS 3', entry.__calls.some((c) => c[0] === 'button' && c[1] === 3 && c[2] === true), entry.__calls);
kvm.handle(Object.assign(new Msg(T.K_UP), { b: 1 }));
kvm.handle(Object.assign(new Msg(T.K_UP), { b: 2 }));
kvm.handle(Object.assign(new Msg(T.K_UP), { b: 3 }));
kvm.handle(Object.assign(new Msg(T.K_UP), { b: 4 }));

// ---- return edge ----
// Each move gets a real gap first: two synchronous moves would leave the coalescer's
// flush on a timer that Atomics.wait (a full thread block) can never let fire, wedging
// injectPending for the rest of the script.
sent.length = 0;
for (let i = 0; i < 10; i++) {
  sleep(10);
  kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: -80, dy: 0 }));
  if (kvm.where === 'home') break;
}
const home = sent.find((m) => m.t === T.KVM_HOME);
check('kvm.home sent', !!home, sent);
check('home carries the route and an offset', home && home.route === 7 && typeof home.offset === 'number', home);
check('mode is home', kvm.where === 'home' && where === 'home');
check('keys and buttons released', entry.__calls.some((c) => c[0] === 'releaseAll'));

entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 10, dy: 10 }));
kvm.handle(Object.assign(new Msg(T.K_KEY_DOWN), { code: 'KeyA' }));
check('home swallows input', entry.__calls.length === 0, entry.__calls);

// ---- refusal ----
kvm.acceptInput = false;
sent.length = 0;
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 8, side: 'left', offset: 0.5 }));
check('refused when not accepting', lastSent().t === T.KVM_REFUSE && lastSent().why === 'not_allowed', lastSent());
kvm.acceptInput = true;

entry.__state.auth = 0;
sent.length = 0;
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 9, side: 'right', offset: 0.25 }));
check('refused without injection consent', lastSent().t === T.KVM_REFUSE, lastSent());
entry.__state.auth = 2;

// ---- other edges ----
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 10, side: 'top', offset: 0.25 }));
const topPlace = moves()[moves().length - 1];
check('entered at the top edge', topPlace[2] === 1 && Math.abs(topPlace[1] - 640) <= 1, topPlace);

sent.length = 0;
const rejectsBefore = entry.__calls.length;
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 10, side: 'top', offset: 0.9 }));
check('a repeated route is ignored', sent.length === 0 && entry.__calls.length === rejectsBefore);
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 11, side: 'bottom', offset: 0.75 }));
const bottomPlace = moves()[moves().length - 1];
check('a newer route re-places the pointer', bottomPlace[2] === 1599 && Math.abs(bottomPlace[1] - 1920) <= 1, bottomPlace);

kvm.handle(Object.assign(new Msg(T.KVM_RELEASE), { route: 11 }));
check('release ends driven mode', kvm.where === 'home');

// ---- drag latch kick: a precise drag stays 1:1, a fling gets one boost per press ----
kvm.handle(Object.assign(new Msg(T.KVM_TAKE), { route: 12, mouse: true, offset: 0.5 }));
sleep(10);
entry.__calls.length = 0;
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 0 }));
for (let i = 0; i < 6; i++) {
  sleep(30);
  kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 3, dy: 0 }));
}
const slowX = moves()[moves().length - 1][1];
check('a slow drag stays 1:1', Math.abs(slowX - 19) <= 1, slowX);

sleep(30);
kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 25, dy: 0 }));
const kickX = moves()[moves().length - 1][1];
check('a fling arms the kick and jumps ahead', Math.abs(kickX - 71) <= 1, kickX);

sleep(150);
kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 10, dy: 0 }));
const afterX = moves()[moves().length - 1][1];
check('after the kick window movement is 1:1 again', Math.abs(afterX - 81) <= 1, afterX);

kvm.handle(Object.assign(new Msg(T.K_UP), { b: 0 }));
kvm.handle(Object.assign(new Msg(T.K_DOWN), { b: 0 }));
for (let i = 0; i < 3; i++) {
  sleep(30);
  kvm.handle(Object.assign(new Msg(T.K_MOVE), { dx: 3, dy: 0 }));
}
const freshX = moves()[moves().length - 1][1];
check('a fresh slow press never kicks', Math.abs(freshX - 90) <= 1, freshX);
kvm.handle(Object.assign(new Msg(T.K_UP), { b: 0 }));

kvm.handle(Object.assign(new Msg(T.KVM_LINK), { on: false }));
check('link switch recorded', kvm.linkOn === false);

const displays = kvm.displays();
check('displays reported in points', displays.displays[0].w === 1280 && displays.displays[0].h === 800 && displays.displays[0].scale === 2, displays);

console.log(failures === 0 ? '\nall checks passed' : `\n${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
