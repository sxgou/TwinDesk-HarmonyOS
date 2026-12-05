// Cross-checks the ArkTS protocol helpers against TwinDesk's own JS implementation.
// Run from this directory: node verify.protocol.js
'use strict';
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

// Point TWINDESK_SRC at an InukaAsith/TwinDesk checkout to compare against its own implementation.
// Without it, only the self-checks below run (the client/state tests still cover the behaviour).
const source = process.env.TWINDESK_SRC;
let P = null;
if (!source) {
  console.log('TWINDESK_SRC is not set; protocol cross-check skipped.');
} else {
  try {
    P = require(path.join(source, 'shared/protocol.js'));
  } catch (err) {
    console.log('Could not load ' + source + '/shared/protocol.js; cross-check skipped.');
  }
}

// ---- copies of Protocol.ets, written in JS ----
const SAS_LABEL = 'macshare-sas-v1';
const hex = (bytes) => Array.from(bytes, (b) => (b < 16 ? '0' : '') + b.toString(16)).join('');
const fromHex = (text) => {
  let s = text;
  if (s.length % 2 !== 0) s = '0' + s;
  const out = new Uint8Array(s.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(s.substring(i * 2, i * 2 + 2), 16);
  return out;
};
const normFingerprint = (fp) => fp.replace(/:/g, '').toLowerCase();
const sha256 = (data) => crypto.createHash('sha256').update(Buffer.from(data)).digest();

function sasCode(fp, nwHex, nmHex) {
  const label = Buffer.from(SAS_LABEL, 'utf8');
  const fpBytes = Buffer.from(normFingerprint(fp), 'hex');
  const nw = Buffer.from(nwHex, 'hex');
  const nm = Buffer.from(nmHex, 'hex');
  const all = new Uint8Array(label.length + fpBytes.length + nw.length + nm.length);
  let at = 0;
  all.set(label, at); at += label.length;
  all.set(fpBytes, at); at += fpBytes.length;
  all.set(nw, at); at += nw.length;
  all.set(nm, at);
  const h = sha256(all);
  const n = ((h[0] << 24) >>> 0) + (h[1] << 16) + (h[2] << 8) + h[3];
  const code = (n % 1000000).toString();
  return '000000'.substring(code.length) + code;
}

function commitOf(nonceHex) {
  return hex(sha256(Buffer.from(nonceHex, 'hex')));
}

// ---- tests ----
let failures = 0;
const check = (name, ok) => {
  console.log((ok ? 'ok   ' : 'FAIL ') + name);
  if (!ok) failures++;
};

if (P) {
  for (let i = 0; i < 200; i++) {
    const fp = crypto.randomBytes(i % 2 ? 32 : 20).toString('hex');
    const nw = crypto.randomBytes(16).toString('hex');
    const nm = crypto.randomBytes(16).toString('hex');
    check(`sas #${i}`, sasCode(fp, nw, nm) === P.sasCode(fp, nw, nm));
  }
}

// Node's fingerprint256 has colons and upper case; the guest strips both.
const der = crypto.randomBytes(400);
const colons = crypto.createHash('sha256').update(der).digest('hex').match(/../g).join(':').toUpperCase();
check('fingerprint normalisation', normFingerprint(colons) === hex(crypto.createHash('sha256').update(der).digest()));

if (P) {
  for (let i = 0; i < 50; i++) {
    const nw = crypto.randomBytes(16).toString('hex');
    check(`commit #${i}`, commitOf(nw) === P.commitOf(nw));
  }
}

// The WebSocket accept value (RFC 6455 section 1.3).
const key = 'dGhlIHNhbXBsZSBub25jZQ==';
const accept = crypto.createHash('sha1').update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11', 'utf8').digest('base64');
check('ws accept', accept === 's3pPLMBiTxaQ9kYGzzhZRbK+xOo=');

// TwinDesk's message type strings, against the client's constants.
const T = {
  PAIR_START: 'pair.start', PAIR_NONCE: 'pair.nonce', PAIR_REVEAL: 'pair.reveal',
  PAIR_CONFIRM: 'pair.confirm', PAIR_OK: 'pair.ok', PAIR_CANCEL: 'pair.cancel',
  HELLO: 'hello', WELCOME: 'welcome', ERROR: 'error', PING: 'ping', PONG: 'pong', BYE: 'bye',
  KVM_LAYOUT: 'kvm.layout', KVM_TAKE: 'kvm.take', KVM_ACCEPT: 'kvm.accept',
  KVM_REFUSE: 'kvm.refuse', KVM_RELEASE: 'kvm.release', KVM_HOME: 'kvm.home',
  KVM_LINK: 'kvm.link', KVM_LOCK: 'kvm.lock', KVM_DISPLAYS: 'kvm.displays', KVM_CAPS: 'kvm.caps',
  K_MOVE: 'k.mm', K_CROSSING_MODIFIERS: 'k.mod', K_DOWN: 'k.md', K_UP: 'k.mu', K_WHEEL: 'k.wh',
  K_KEY_DOWN: 'k.kd', K_KEY_UP: 'k.ku', K_GESTURE: 'k.ge',
};
if (P) {
  for (const [name, value] of Object.entries(T)) {
    check(`type ${name}`, P.T[name] === value);
  }
  check('protocol version', P.PROTOCOL_VERSION === 1);
  check('port', P.PORT === 47800);
  check('sas label', P.SAS_LABEL === SAS_LABEL);
}

console.log(failures === 0 ? '\nall checks passed' : `\n${failures} FAILED`);
process.exit(failures === 0 ? 0 : 1);
