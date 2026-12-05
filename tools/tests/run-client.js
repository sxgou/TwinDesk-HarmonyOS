// Drives the real TwinDeskClient (compiled to JS) against a fake Mac.
'use strict';
const crypto = require('crypto');
const { preferences } = require('@kit.ArkData');
const entry = require('libentry.so');
const { WsTransport } = require('./WsTransport.js');
const { Store } = require('./Store.js');
const { TwinDeskClient } = require('./TwinDeskClient.js');

// The host side of the pairing hash, in plain Node: sha256(nonce) and the SAS code.
const P = {
  commitOf: (nonceHex) => crypto.createHash('sha256').update(Buffer.from(nonceHex, 'hex')).digest('hex'),
  sasCode: (fp, nwHex, nmHex) => {
    const label = Buffer.from('macshare-sas-v1', 'utf8');
    const h = crypto.createHash('sha256')
      .update(label)
      .update(Buffer.from(fp.replace(/:/g, '').toLowerCase(), 'hex'))
      .update(Buffer.from(nwHex, 'hex'))
      .update(Buffer.from(nmHex, 'hex'))
      .digest();
    return String(h.readUInt32BE(0) % 1000000).padStart(6, '0');
  }
};

let failures = 0;
const check = (name, ok, extra) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name + (ok || extra === undefined ? '' : '  ' + JSON.stringify(extra)));
  if (!ok) failures++;
};
const tick = () => new Promise((r) => setTimeout(r, 5));
const last = (arr) => arr[arr.length - 1];

const statuses = [];
const codes = [];
const places = [];
let saved = null;
let forgotten = 0;

Store.init({});

const client = new TwinDeskClient({
  onStatus: (s, m) => statuses.push([s, m]),
  onPairCode: (c) => codes.push(c),
  onPaired: (h) => { saved = h; },
  onForgotten: () => { forgotten++; },
  onWhere: (w) => places.push(w),
  onLock: () => {},
  onRtt: () => {},
  onRetry: () => {},
  onNeedAuthorization: () => {},
  onInputMethod: () => {},
});

const FP = 'a1'.repeat(32);

(async () => {
  // ---- pairing ----
  await client.pair('10.0.0.9', 47800);
  await tick();
  const ws = last(WsTransport.instances);
  check('connected to the typed address', ws.host === '10.0.0.9' && ws.port === 47800);

  const start = last(ws.find('pair.start'));
  check('pair.start sent', !!start, ws.sent);
  check('version 1', start.v === 1);
  check('claims linux', start.os === 'linux');
  check('has an id and a name', typeof start.id === 'string' && start.id.length === 32 && typeof start.name === 'string', start);
  check('commit is 32 bytes of hex', /^[0-9a-f]{64}$/.test(start.commit));

  const hostNonce = crypto.randomBytes(16).toString('hex');
  ws.deliver({ t: 'pair.nonce', nonce: hostNonce });
  await tick();
  const reveal = last(ws.find('pair.reveal'));
  check('pair.reveal sent', !!reveal, ws.sent);
  check('commitment matches the revealed nonce', P.commitOf(reveal.nonce) === start.commit);
  check('revealed nonce is 16 bytes', /^[0-9a-f]{32}$/.test(reveal.nonce));
  const expectedCode = P.sasCode(FP, reveal.nonce, hostNonce);
  check('the same six digits as the Mac', codes.length === 1 && codes[0] === expectedCode, [codes[0], expectedCode]);
  check('status is pairing', last(statuses)[0] === 'pairing', last(statuses));

  client.confirmPair();
  const confirm = last(ws.find('pair.confirm'));
  check('pair.confirm sent', !!confirm);
  check('status is waiting', last(statuses)[0] === 'waiting', last(statuses));

  // The Mac's user allows it.
  const issued = crypto.randomBytes(32).toString('hex');
  ws.deliver({ t: 'pair.ok', token: issued, macId: crypto.randomBytes(8).toString('hex'), macName: 'Studio Mac', os: 'mac' });
  await tick();
  const hello = last(ws.find('hello'));
  check('hello follows pair.ok', !!hello, ws.sent);
  check('hello carries the token', hello.token === issued);
  check('hello repeats id and os', hello.id === start.id && hello.os === 'linux');
  check('the pairing was saved', saved !== null && saved.name === 'Studio Mac' && saved.fp === FP, saved);
  check('the token was persisted', preferences.__store.get('hostToken') === saved.token);

  ws.deliver({ t: 'welcome', v: 1, macId: 'x', macName: 'Studio Mac', os: 'mac' });
  await tick();
  check('online after welcome', last(statuses)[0] === 'online', last(statuses));
  const displays = last(ws.find('kvm.displays'));
  check('monitors reported', !!displays && displays.displays.length === 1 && displays.displays[0].w > 0, displays);
  const policy = last(ws.find('clip.policy'));
  check('welcome sends a clipboard policy', !!policy && policy.t === 'clip.policy', ws.sent);
  check('clipboard is off until the user turns it on', policy && policy.accept === false);

  // ---- ping/pong ----
  const pingsBefore = ws.find('ping').length;
  ws.deliver({ t: 'ping', ts: 123 });
  const pong = last(ws.find('pong'));
  check('answers ping with pong', !!pong && pong.ts === 123, pong);

  // ---- a crossing ----
  ws.deliver({ t: 'kvm.take', route: 3, mouse: true, keyboard: true, side: 'left', offset: 0.5 });
  const accept = last(ws.find('kvm.accept'));
  check('kvm.accept answered', !!accept && accept.route === 3, accept);
  check('pointer injected on entry', entry.__calls.some((c) => c[0] === 'move'));
  check('UI shows driven', last(places) === 'driven', places);

  ws.deliver({ t: 'k.mm', dx: 30, dy: 0 });
  // The move coalescer folds moves that arrive within 8 ms of the previous injection
  // into a timer flush; let it fire before judging what reached the injector.
  await new Promise((r) => setTimeout(r, 10));
  ws.deliver({ t: 'k.kd', code: 'KeyV' });
  ws.deliver({ t: 'k.ku', code: 'KeyV' });
  check('moves and keys reach the injector',
    entry.__calls.filter((c) => c[0] === 'move').length >= 2 &&
    entry.__calls.some((c) => c[0] === 'key' && c[1] === 'KeyV' && c[2] === true), entry.__calls);

  // ---- the Mac takes it back by itself ----
  ws.deliver({ t: 'kvm.release', route: 4 });
  check('release goes home', last(places) === 'home', places);
  check('nothing is left held', entry.__calls.some((c) => c[0] === 'releaseAll'));

  // ---- bad token ----
  ws.deliver({ t: 'error', code: 'bad_token', message: 'Not paired with this Mac' });
  await tick();
  check('bad token forgets the pairing', preferences.__store.get('hostToken') === undefined);
  check('the page was told', forgotten === 1);
  check('status is offline', last(statuses)[0] === 'offline', last(statuses));

  // ---- certificate pinning on a later connection ----
  // Store a host, then answer with a different certificate.
  preferences.__store.set('hostToken', 'aa'.repeat(32));
  preferences.__store.set('hostId', 'bb'.repeat(8));
  preferences.__store.set('hostName', 'Studio Mac');
  preferences.__store.set('hostAddress', '10.0.0.9');
  preferences.__store.set('hostPort', 47800);
  preferences.__store.set('hostFp', FP);
  statuses.length = 0;

  const second = new TwinDeskClient({
    onStatus: (s, m) => statuses.push([s, m]),
    onPairCode: () => {},
    onPaired: () => {},
    onForgotten: () => {},
    onWhere: () => {},
    onLock: () => {},
    onRtt: () => {},
    onRetry: () => {},
    onNeedAuthorization: () => {},
  onInputMethod: () => {},
  });
  WsTransport.fingerprint = 'ff'.repeat(32);
  await second.connect();
  await tick();
  const ws2 = last(WsTransport.instances);
  check('a changed certificate stops the connection', ws2.find('hello').length === 0 && ws2.closed);
  check('and says why', /certificate changed/i.test(last(statuses)[1]), last(statuses));

  // ---- the right certificate connects ----
  WsTransport.fingerprint = FP;
  statuses.length = 0;
  const third = new TwinDeskClient({
    onStatus: (s, m) => statuses.push([s, m]),
    onPairCode: () => {},
    onPaired: () => {},
    onForgotten: () => {},
    onWhere: () => {},
    onLock: () => {},
    onRtt: () => {},
    onRetry: () => {},
    onNeedAuthorization: () => {},
  onInputMethod: () => {},
  });
  await third.connect();
  await tick();
  const ws3 = last(WsTransport.instances);
  check('the pinned certificate connects', ws3.find('hello').length === 1, ws3.sent);
  third.disconnect();

  client.disconnect();
  console.log(failures === 0 ? '\nall checks passed' : `\n${failures} FAILED`);
  process.exit(failures === 0 ? 0 : 1);
})().catch((err) => {
  console.error(err);
  process.exit(1);
});
