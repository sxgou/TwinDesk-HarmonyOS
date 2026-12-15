# TwinDesk protocol, as this client speaks it

Reference: `docs/protocol.md` and `shared/protocol.js` in
[InukaAsith/TwinDesk](https://github.com/InukaAsith/TwinDesk). This note lists only the subset the
HarmonyOS client implements, plus the reasons behind a few choices.

## Session

- One WSS connection to the other computer, TCP **47800**. Its certificate is self-signed; the
  client
  sets `skipRemoteValidation` and pins the SHA-256 of the DER certificate instead.
- **Order matters on HarmonyOS:** `bind()` first, then `on('message'/'close'/'error')`, then
  `connect()`, then `send()`. `on()` registers its listener in an event manager that `bind()`
  creates; called earlier, it is silently ignored, and the symptom is a host that never answers
  because the upgrade response has nowhere to go.
- Messages are JSON objects with a `t` field.
- `ping`/`pong` every 1000 ms; the other computer drops a socket after 8000 ms of silence, and
  while it is driving it goes home after 2000 ms without a message from this side. The 1 s ping covers both.
- Reconnect is attempted with a capped backoff (0.5 s → 10 s) after an unexpected close, but not
  while pairing.

## Pairing (guest side)

```
guest                                    host (other computer)
  |  pair.start {v:1, id, name, os, commit}  |
  | ---------------------------------------> |
  |             pair.nonce {nonce}           |
  | <--------------------------------------- |
  |  pair.reveal {nonce: nw}                 |
  | ---------------------------------------> |
  |   both show sasCode(fp, nw, nm)          |
  |  pair.confirm                            |
  | ---------------------------------------> |
  |     (the user on the host clicks Allow)  |
  |  pair.ok {token, macId, macName, os}     |
  | <--------------------------------------- |
  |  hello {v:1, id, name, os, token}        |
  | ---------------------------------------> |
  |  welcome {v, macId, macName, ...}        |
  | <--------------------------------------- |
```

- `commit = sha256(hexToBytes(nw))`, hex. The host checks it against the revealed `nw`.
- `sasCode(fp, nw, nm) = sha256("macshare-sas-v1" ‖ fpBytes ‖ nwBytes ‖ nmBytes)`; the first four
  bytes as a big-endian uint32, modulo 1 000 000, zero-padded to six digits.
- `fp` is the lowercase hex SHA-256 of the certificate DER, colons removed (Node's
  `X509Certificate.fingerprint256` without the colons).
- `os` is `"linux"`. TwinDesk only special-cases phones (`android`/`ios`) and `ios` as
  un-drivable; `linux` is a normal computer, gets the plain Ctrl/Cmd mapping and no phone paths.
- The token is a bearer secret: it is sent only after the certificate fingerprint matches the one
  stored at pairing time.

## Left out on purpose

- The `tdv2` UDP input lane: `hello` simply has no `il` field, so moves and events stay on the WSS
  connection. Fewer moving parts, and no need for the native lane code.
- `fx`/`fx2` (the fast file lane — extra parallel/UDP streams). Files themselves travel on the
  session through `file.*` (see **Files** below), but the fast lane is not implemented. Clipboard
  pictures, audio, screen sharing, `kvm.identify`, portals and mesh are also out.
- Clipboard text is the small exception: `clip` in, `clip.policy`/`clip.request` out; no queue and
  no `clip.image*`.
- `k.ge` (trackpad gestures) and `k.mod` (crossing modifier state). Ignoring `k.mod` is safe: the
  host only arms its crossing-modifier watch when this side claims `crossingModifierV1` in
  `kvm.accept`, which it does not.
- Bluetooth discovery, invite beacons and mesh. Plain UDP discovery v2 is read for the nearby list:
  `{t:"beacon", v:1, id, name, port, fp, os}` on UDP 47801, plus a broadcast `probe` now and then.
- `k.kd`/`k.ku` carry `ch` (the letter the key types on the other computer) and `im` (its input-method
  language). `ch` is used with Ctrl/Cmd to move a shortcut to this layout's letter key; `im` is
  shown in the UI. `tx` is not typed: HarmonyOS has no global text-typing API, so the physical key
  is used, like TwinDesk's helpers without `type: true`.

## Files

The slow lane, over the same WSS connection. Message types:

| Message | Fields | Direction | Meaning |
| --- | --- | --- | --- |
| `file.offer` | `id`, `name`, `size`, `index`, `count`, `batch?`, `rel?` | both | propose one file |
| `file.accept` | `id` | receiver → sender | destination open, send chunks |
| `file.refuse` | `id`, `why` | receiver → sender | `storage`, `too_big`, user refusal |
| `file.chunk` | `id`, `seq`, `data` | sender → receiver | base64 of up to 64 KiB raw bytes |
| `file.end` | `id`, `sha256` | sender → receiver | final digest of the whole file |
| `file.done` | `id`, `ok`, `path` / `error` | receiver → sender | per-file verdict |
| `file.cancel` | `id`, `pause?` | both | abort a file (or a batch, with `pause`) |
| `files.done` | `batch`, `ok`, `where`, `files` | receiver → sender | final verdict for a batch |

- `size` is in bytes; the protocol's ceiling is 16 TiB (2^44), and this client refuses anything
  larger. `sha256` is lowercase hex of the complete file.
- `file.chunk.data` is standard base64. 64 KiB of raw bytes becomes ~87 KiB of base64, comfortably
  under TwinDesk's frame limit.
- A single file carries `index: 1, count: 1`. A batch from the other computer shares one non-empty
  `batch` string across its offers, with `count` the number of files and `index` the file's place in it. `rel` is
  the file's path relative to the batch root, `/`-separated; the receiver keeps those folders and
  sanitises every segment (no `..`, no absolute paths, depth capped).
- The receiver sends `file.done` for every offer that reaches a terminal state (landed, refused,
  cancelled/error) and sends `files.done` **once**, when the number of terminal files equals the
  batch's `count`. `files.done.ok` is true only if every file landed; `where` is the folder used;
  `files` is the number that landed.
- `file.cancel {id, pause:true}` is how a sender abandons a whole batch (the other computer's
  "pause"/stop):
  the receiver drops the batch quietly and sends **no** `files.done`. Every other cancel still counts
  toward the batch and ends with `files.done`.
- Incoming files are verified against `size` and `sha256` before being kept; a mismatch discards the
  partial. The receiver never overwrites: a taken name gets a numeric suffix.
- This client implements sending lone files and receiving lone files or batches. It does not
  originate batches; a multi-select send is a series of `count:1` offers.

## Driven side

On connect the client sends `kvm.displays`:

```json
{"t":"kvm.displays","displays":[{"id":"0","x":0,"y":0,"w":1280,"h":800,"scale":2,"primary":true,"name":"HarmonyOS"}]}
```

`w`/`h` are the primary display in **points** (vp), integers, which is what the other computer's
crossing map expects. `scale` is `densityPixels`.

When the other computer's pointer reaches the shared edge it sends:

```json
{"t":"kvm.take","route":7,"mouse":true,"keyboard":true,"crossingModifierV1":true,
 "crossingFlags":0,"side":"left","offset":0.42}
```

- `side` is already **this machine's** entry side (the host sends `opposite(pcSide)`), and `offset`
  is the fraction along that edge. The client places the pointer there and injects it.
- It must answer at once, or the other computer gives up after 1000 ms:

```json
{"t":"kvm.accept","route":7}
```

- If injection is not granted, or the user turned *Accept input* off, the answer is
  `{"t":"kvm.refuse","route":7,"why":"not_allowed"}`. (`busy` is for "already driving someone",
  which cannot happen here.)

Then the other computer sends relative input:

> **Button order differs.** TwinDesk's wire order is the platform one: 0 left, 1 right, 2 middle,
> 3 back, 4 forward (see `linux-helper/src/inject.c`, `XBUTTON = {1,3,2,8,9}`). The injection API
> uses the DOM order 0 left, 1 middle, 2 right, 3 forward, 4 back, so right and middle are swapped
> on the way in, as are the two side buttons.

| Message | Fields | Handling |
| --- | --- | --- |
| `k.mm` | `dx`, `dy` | added to the tracked position (in the display's own units, one unit per delta), × the speed slider, then injected |
| `k.md` / `k.mu` | `b` (0 left, 1 **right**, 2 **middle**, 3 back, 4 forward) | mapped to the injection API's order (0 left, 1 middle, 2 right, 3 forward, 4 back) |
| `k.wh` | `dx`, `dy`, `mode: "line"|"pixel"` | `AXIS_BEGIN → AXIS_UPDATE → AXIS_END` in vp; one line is ×40 vp, pixel deltas pass through, `dy` flipped (wire is DOM sign), whole-vp steps. With Shift held, one notch (or ~160 px) sends PageUp/PageDown instead (Shift released around the key), for terminals that ignore the wheel |
| `k.kd` / `k.ku` | `code` (DOM `KeyboardEvent.code`), optional `ch`/`tx`/`im` | mapped to `KEYCODE_*` and injected; the extras are ignored |

`kvm.release {route}` (the other computer went home by its own means) ends driven mode locally.

### Returning

The return edge is the entry edge: the two screens touch along exactly one side. While driven, the
only thing that moves the pointer is this app's own injection, so its tracked position is the real
position; when it is pushed more than 24 points (converted to display units) past that edge, the
client sends

```json
{"t":"kvm.home","route":7,"offset":0.51}
```

and stops injecting. `offset` is this machine's fraction along the shared edge; the other computer
maps it onto its own side with `KvmMap.land()`, which keeps it inside the part of its edge that actually
touches this display, so an approximation is safe.

Held keys and buttons are released on every transition (`kvm.home`, `kvm.release`, disconnect), so
a key cannot stay stuck down on the PC if the session ends mid-chord.

## Injection notes

- Coordinates passed to `OH_Input_InjectMouseEventGlobal` are in the same space as the size
  `display.getDefaultDisplaySync()` reports: send `width`/`height` straight through and do *not*
  multiply by `densityPixels`. Rescaling is the classic cause of a pointer that lands at a
  different place depending on the display scale.
- `x = 0` or `y = 0` is rejected with 401, so every position is clamped to `[1, w-1] × [1, h-1]`.
- `actionTime` must be `-1` so the system stamps the event; a Unix timestamp breaks long-press and
  drag recognition.
- `displayX/displayY` and `globalX/globalY` must both be set.
- A wheel step needs the full `AXIS_BEGIN → AXIS_UPDATE → AXIS_END` sequence.
- Injection requires consent via `OH_Input_RequestInjection` (API 20+, PC/2in1). `RequestInjection`
  returning 3900005/3900006/3900007 is not an error: it means "being granted", "asked too soon" or
  "already granted".
