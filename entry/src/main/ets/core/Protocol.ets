// TwinDesk wire protocol, as used by the HarmonyOS client.
//
// The values here mirror shared/protocol.js of InukaAsith/TwinDesk (protocol version 1).
// Keep them in step: a mismatch is refused with "version_mismatch".

import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';

export const PROTOCOL_VERSION: number = 1;
export const DEFAULT_PORT: number = 47800;
export const PING_MS: number = 1000;
export const SILENCE_MS: number = 8000;
export const HELLO_TIMEOUT_MS: number = 4000;
export const SAS_LABEL: string = 'macshare-sas-v1';

/** Message types (field `t`) this client sends or handles. */
export class T {
  static readonly PAIR_START: string = 'pair.start';
  static readonly PAIR_NONCE: string = 'pair.nonce';
  static readonly PAIR_REVEAL: string = 'pair.reveal';
  static readonly PAIR_CONFIRM: string = 'pair.confirm';
  static readonly PAIR_OK: string = 'pair.ok';
  static readonly PAIR_CANCEL: string = 'pair.cancel';
  static readonly HELLO: string = 'hello';
  static readonly WELCOME: string = 'welcome';
  static readonly ERROR: string = 'error';
  static readonly PING: string = 'ping';
  static readonly PONG: string = 'pong';
  static readonly BYE: string = 'bye';
  static readonly KVM_LAYOUT: string = 'kvm.layout';
  static readonly KVM_TAKE: string = 'kvm.take';
  static readonly KVM_ACCEPT: string = 'kvm.accept';
  static readonly KVM_REFUSE: string = 'kvm.refuse';
  static readonly KVM_RELEASE: string = 'kvm.release';
  static readonly KVM_HOME: string = 'kvm.home';
  static readonly KVM_LINK: string = 'kvm.link';
  static readonly KVM_LOCK: string = 'kvm.lock';
  static readonly KVM_DISPLAYS: string = 'kvm.displays';
  static readonly KVM_CAPS: string = 'kvm.caps';
  static readonly K_MOVE: string = 'k.mm';
  static readonly K_MOD: string = 'k.mod';
  static readonly K_DOWN: string = 'k.md';
  static readonly K_UP: string = 'k.mu';
  static readonly K_WHEEL: string = 'k.wh';
  static readonly K_KEY_DOWN: string = 'k.kd';
  static readonly K_KEY_UP: string = 'k.ku';
  static readonly K_GESTURE: string = 'k.ge';
  static readonly CLIP: string = 'clip';
  static readonly CLIP_POLICY: string = 'clip.policy';
  static readonly CLIP_REQUEST: string = 'clip.request';
  static readonly CLIP_IMAGE: string = 'clip.image';
  static readonly CLIP_IMAGE_PART: string = 'clip.image.part';
  static readonly FILE_OFFER: string = 'file.offer';
  static readonly FILE_ACCEPT: string = 'file.accept';
  static readonly FILE_REFUSE: string = 'file.refuse';
  static readonly FILE_CHUNK: string = 'file.chunk';
  static readonly FILE_END: string = 'file.end';
  static readonly FILE_DONE: string = 'file.done';
  static readonly FILE_CANCEL: string = 'file.cancel';
  static readonly FILES_DONE: string = 'files.done';
}

/** Refusal reasons on kvm.refuse. */
export class Refuse {
  static readonly BUSY: string = 'busy';
  static readonly NOT_ALLOWED: string = 'not_allowed';
}

/**
 * One wire message. Only the fields a message carries are set; JSON.stringify
 * skips the undefined ones, which is exactly what the protocol expects.
 */
export class Msg {
  t: string = '';
  v?: number;
  id?: string;
  name?: string;
  os?: string;
  token?: string;
  commit?: string;
  nonce?: string;
  code?: string;
  macId?: string;
  macName?: string;
  ts?: number;
  rc?: number;
  message?: string;
  route?: number;
  mouse?: boolean;
  keyboard?: boolean;
  side?: string;
  offset?: number;
  pcSide?: string;
  along?: number;
  dx?: number;
  dy?: number;
  b?: number;
  mode?: string;
  on?: boolean;
  why?: string;
  crossingModifierV1?: boolean;
  crossingFlags?: number;
  displays?: DisplayInfo[];
  g?: string;
  ch?: string;
  tx?: string;
  im?: string;
  text?: string;
  accept?: boolean;
  images?: boolean;
  queue?: boolean;
  size?: number;
  index?: number;
  count?: number;
  seq?: number;
  data?: string;
  sha256?: string;
  ok?: boolean;
  path?: string;
  error?: string;
  /** A Send/paste batch's id; offers of one batch share it and the receiver answers files.done. */
  batch?: string;
  /** The file's path inside a batch, so its folders are recreated at the other end. */
  rel?: string;
  /** How a file was offered: send | paste | drag | release | rezume. */
  drop?: string;
  /** The first batch's id, when this is the rest of a paused or cut-off batch. */
  cont?: string;
  /** A file.cancel from a sender pausing its batch: the receiver ends quietly. */
  pause?: boolean;
  /** files.done: where the receiver put the batch. */
  where?: string;
  /** files.done: how many files of the batch landed. */
  files?: number;

  constructor(t: string) {
    this.t = t;
  }
}

/** A monitor as kvm.displays reports it: points, like the Mac's own coordinates. */
export class DisplayInfo {
  id: string = '';
  name: string = '';
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  scale: number = 1;
  primary: boolean = true;
}

export function utf8(text: string): Uint8Array {
  return util.TextEncoder.create('utf-8').encodeInto(text);
}

export function hex(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    const b = bytes[i];
    out += (b < 16 ? '0' : '') + b.toString(16);
  }
  return out;
}

export function fromHex(text: string): Uint8Array {
  let s = text;
  if (s.length % 2 !== 0) {
    s = '0' + s;
  }
  const out = new Uint8Array(s.length / 2);
  for (let i = 0; i < out.length; i++) {
    out[i] = parseInt(s.substring(i * 2, i * 2 + 2), 16);
  }
  return out;
}

export function normFingerprint(fp: string): string {
  return fp.replace(/:/g, '').toLowerCase();
}

async function digest(algorithm: string, data: Uint8Array): Promise<Uint8Array> {
  try {
    const md = cryptoFramework.createMd(algorithm);
    await md.update({ data: data });
    const out = await md.digest();
    return out.data;
  } catch (err) {
    throw new Error('Hashing failed: ' + (err as Error).message);
  }
}

export function sha256(data: Uint8Array): Promise<Uint8Array> {
  return digest('SHA256', data);
}

export function sha1(data: Uint8Array): Promise<Uint8Array> {
  return digest('SHA1', data);
}

export async function sha256Hex(data: Uint8Array): Promise<string> {
  return hex(await sha256(data));
}

export function randomBytes(length: number): Uint8Array {
  try {
    return cryptoFramework.createRandom().generateRandomSync(length).data;
  } catch (err) {
    throw new Error('Random generation failed: ' + (err as Error).message);
  }
}

export function randomHex(length: number): string {
  return hex(randomBytes(length));
}

export function base64(data: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(data);
}

/** The 6-digit code both sides show: sha256(label ‖ fp ‖ nw ‖ nm), first 4 bytes BE, mod 1e6. */
export async function sasCode(fp: string, nwHex: string, nmHex: string): Promise<string> {
  const label = utf8(SAS_LABEL);
  const fpBytes = fromHex(normFingerprint(fp));
  const nw = fromHex(nwHex);
  const nm = fromHex(nmHex);
  const all = new Uint8Array(label.length + fpBytes.length + nw.length + nm.length);
  let at = 0;
  all.set(label, at);
  at += label.length;
  all.set(fpBytes, at);
  at += fpBytes.length;
  all.set(nw, at);
  at += nw.length;
  all.set(nm, at);
  const h = await sha256(all);
  const n = ((h[0] << 24) >>> 0) + (h[1] << 16) + (h[2] << 8) + h[3];
  const code = (n % 1000000).toString();
  return '000000'.substring(code.length) + code;
}

export function isHex(value: string, minBytes: number, maxBytes: number): boolean {
  return new RegExp('^[0-9a-f]{' + (minBytes * 2) + ',' + (maxBytes * 2) + '}$').test(value) &&
    value.length % 2 === 0;
}
