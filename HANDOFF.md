# TwinDesk HarmonyOS client — handoff

Last updated: 2026-12-05  
Project version: **0.10.0** (`versionCode` 1000026)  
Bundle: `com.hmflow.twindesk`  
Target: HarmonyOS 6 / PC 2-in-1 (API 20+, tested on HAD-W32)

This document is for the next engineer/agent picking up this repository. It records what is
implemented, why some things look odd, how to build and test, and which experiments must not be
repeated.

---

## 1. What this project is

A standalone HarmonyOS PC client for [TwinDesk](https://github.com/InukaAsith/TwinDesk). The other
computer runs stock TwinDesk as the **host** (it owns the keyboard/mouse); this app is the **guest**:
it receives `kvm.take`, `k.mm`, `k.md`, `k.wh`, `k.kd`/`k.ku`, injects them locally, and sends
`kvm.home` when the pointer is pushed back through the same edge.

Scope today:

- mouse and keyboard input;
- return edge;
- Caps Lock sync, cursor lock, RTT, retries;
- background keep-alive;
- automatic discovery of other computers on UDP 47801;
- keyboard-layout shortcut remapping and the other computer's input-method status;
- text clipboard (other computer ↔ HarmonyOS);
- file transfer both ways (send/receive, batches, history, notifications);
- English + Simplified Chinese UI, light/dark.

Out of scope so far: clipboard images, audio, screen sharing, trackpad gestures (`k.ge`), multiple
other computers, multi-monitor, BLE discovery.

The app **cannot** drive the other computer: ordinary HarmonyOS apps have no global input
capture.

---

## 2. Current status

Working and seen on a real HarmonyOS PC (HAD-W32):

- pairing (6-digit SAS + certificate pinning) against a real TwinDesk host;
- `hello`/`welcome`, ping/pong, automatic reconnect;
- cursor crossings both ways, buttons, wheel, Shift+wheel PageUp/PageDown;
- Caps Lock sync, cursor lock, latency chip;
- English/中文 switching (including builders), light/dark theme;
- keyboard-layout selector and status for the other computer's input method;
- UDP discovery list;
- other computer → HarmonyOS clipboard (once its Clipboard switch is on);
- HarmonyOS → other computer clipboard after one Paste click, then automatic while the grant lasts;
- persistent `READ_PASTEBOARD` on a PC / 2in1: granted silently on switch-on and remembered, with
  the PasteButton fallback kept for profiles that refuse it;
- file transfer UI: picker/drag, send queue, receive prompt, destination picker, history, the
  Files section renders and switches correctly on the device;
- signed HAP builds, installs and launches.

File transfer against a real TwinDesk host (`file.offer` → `accept` → chunks → `file.end` →
`files.done`) has **not** been re-run end to end; the Node suite drives it against a simulated peer. See §11.

Uncertain / needs device confirmation:

- background continuous task (`multiDeviceConnection`): the app requests it, but hilog shows
  `resource_schedule_service/APP_NAP ... is not in system exemption list`. It may be refused; the
  app falls back to normal lifecycle. Do not promise background survival.
- clipboard grant lifetime across background/relaunch varies; the UI handles both (red button when
  the grant is missing, green when armed).

---

## 3. Quick start

### Build

DevEco Studio is the normal route. A CLI toolchain is available on this machine:

```sh
cd ~/Projects/TwinDesk-HarmonyOS

DEVECO_SDK_HOME=<harmonyos-sdk> \
  <harmonyos-sdk>/../hvigor/bin/hvigorw \
  --mode module -p product=default assembleHap --no-daemon
```

Output (unsigned: the committed `build-profile.json5` has no `signingConfigs`):

```
entry/build/default/outputs/default/entry-default-unsigned.hap
```

Signing is local-only by design. Add your own profile — DevEco's *Automatically generate signature*
writes the block into `build-profile.json5`, or reuse the one under
`~/.ohos/config/` (`apl: normal`, no ACLs) — and never commit it. With a
`signingConfig` set, hvigor also emits `entry-default-signed.hap`.

The product's `compatibleSdkVersion` is **`6.0.0(20)`**: the `OH_Input_*` injection symbols do not
exist below API 20 and `libentry.so` is linked `BIND_NOW` (checked with `llvm-readelf -d`), so a lower
minimum would make the HAP install on devices where the native module cannot even be loaded. For the
same reason `deviceTypes` is `["2in1"]` only.

### Install / launch

```sh
HDC=<harmonyos-sdk>/default/openharmony/toolchains/hdc

$HDC list targets
# if the target dropped:
$HDC tconn 127.0.0.1:<device-port>

$HDC install -r entry/build/default/outputs/default/entry-default-signed.hap  # needs a local signing config
$HDC shell aa force-stop com.hmflow.twindesk
$HDC shell aa start -a EntryAbility -b com.hmflow.twindesk
```

Screenshots:

```sh
$HDC shell snapshot_display -f /data/local/tmp/shot.jpeg
$HDC file recv /data/local/tmp/shot.jpeg ~/shot.jpeg
```

`uitest dumpLayout -p /data/local/tmp/layout.json` gives device-pixel component bounds and is much
more reliable than guessing coordinates from a 1920-wide preview of a 3120-wide screenshot.

### Tests

```sh
cd tools/tests
node run-tests.js          # or: npm test
```

Do **not** run `tsc` on the ArkUI page: `@Entry`/`@Component`/`struct` are not TypeScript. The page
must be checked with hvigor. Core modules are plain TypeScript and are covered by the Node tests.

### Native compile check

See README's command; it compiles `entry/src/main/cpp/napi_init.cpp` against the API 26 NDK.

---

## 4. Code map

```
entry/src/main/ets/entryability/EntryAbility.ets
    Store init, keep screen on, continuous task (multiDeviceConnection).

entry/src/main/ets/pages/Index.ets
    The page: state, responsive layout, pairing/details overlays, chips, settings, clipboard
    switch + Paste authorization, discovery list, i18n lookup, and the thin builders that place
    the components below.

entry/src/main/ets/components/Theme.ets
    Palette interface and the DARK/LIGHT tables (contrast-checked hex values).

entry/src/main/ets/components/TransferWidgets.ets
    JobProgressView (bar/bytes/speed, driven by @ObjectLink), FileJobRow, TransferRecordRow.

entry/src/main/ets/components/FilesSection.ets
    The Files page: send card (picker/drag, live queue, mouse-first, files-at-once), receive card
    (destination, ask-before-receive), history card with filters. State is @Link-ed to Index, so
    the page still owns the one copy; callbacks are plain function members (no @Link for actions).
    A callback may not be named onDrop: it would override CustomComponent's built-in attribute.

entry/src/main/ets/core/Protocol.ets
    Wire constants, Msg/DisplayInfo, SAS hash/code, base64/hex helpers, sha1/sha256.
    Clipboard types/fields live here too.

entry/src/main/ets/core/WsTransport.ets
    TLSSocket + handwritten RFC 6455 (text frames, ping/pong, close, fragmentation).
    Exposes the peer certificate fingerprint.

entry/src/main/ets/core/TwinDeskClient.ets
    Pairing, hello/welcome, ping/pong, reconnect, certificate pinning, routes k.* to KvmDriven
    and clip* to ClipboardSync.

entry/src/main/ets/core/KvmDriven.ets
    Driven-side state machine: entry/return, moves, buttons, wheel, keys, layout remap,
    input-method callback, Caps Lock, release-all.

entry/src/main/ets/core/KeyLayout.ets
    Local hardware layout table and Ctrl/Cmd+letter shortcut remap. Also input-method labels.

entry/src/main/ets/core/Discovery.ets
    UDP 47801 discovery: pure DiscoveryBook + socket wrapper. Beacons/probes, 10 s staleness.

entry/src/main/ets/core/Clipboard.ets
    Clipboard text: policy, incoming `clip`, automatic send after a PasteButton grant, pull request.
    See section 8; this is the most policy-sensitive module.

entry/src/main/ets/core/Files.ets
    File transfer both ways: `file.offer/accept/refuse/chunk/end/done/cancel`, `files.done`,
    64 KiB chunks, SHA-256 at the end, batches with `rel`, pause, destination (Downloads/TwinDesk or
    a persisted folder URI), cache staging, transfer history. See section 8a.

entry/src/main/ets/core/Inject.ets
    NAPI wrapper for libentry.so.

entry/src/main/ets/core/Store.ets
    Guarded preferences (device id, host record, settings).

entry/src/main/ets/core/Log.ets
    In-memory log + console.info('TwinDesk: ...'). UI no longer shows an activity log.

entry/src/main/ets/core/Strings.ets
    English/中文 table for the page. Use keys, never literals, in builders.

entry/src/main/ets/core/Appearance.ets
    Theme/language modes: "auto" follows the system, an explicit choice wins, and the pre-0.9.8
    `darkMode`/`language` keys migrate once. Pure (no kit imports), so run-appearance.js covers it.
```

Native:

```
entry/src/main/cpp/napi_init.cpp
    OH_Input injection, keycode map, caps lock query, RequestInjection callback.
```

Docs: `README.md`, `CHANGELOG.md`, `docs/protocol-notes.md`, `docs/verification.md`,
`tools/tests/README.md`.

---

## 5. Session / protocol invariants

- WSS to the other computer on TCP **47800**, JSON messages with `t`.
- Certificate is self-signed; `skipRemoteValidation` is set and the SHA-256 DER fingerprint is
  pinned instead. Never send the token before the fingerprint check.
- `hello` claims `os: "linux"` and omits `il` (no tdv2 UDP input lane).
- HarmonyOS TLSSocket order is **bind → subscribe → connect → send**. `on()` before `bind()`
  silently does nothing. This was a real bug source.
- Ping every 1000 ms; the other computer drops after 8000 ms silence. A `kvm.take` must be accepted
  within 1000 ms.
- Reconnect: capped backoff 0.5 → 10 s, not while pairing.
- `kvm.displays` reports the primary display in **points** (vp), `scale = densityPixels`.
- Injection coordinates use the numbers `display.getDefaultDisplaySync()` reports directly; do not
  multiply by `densityPixels` again. Clamp to `[1, w-1]` / `[1, h-1]`, set both display and global
  coordinates.
- Wire button order is left/right/middle/back/forward; OHOS injection order is 0/1/2/3/4, so map
  `[0,2,1,4,3]`.
- Wheel: wire values are DOM-style; line mode ×40 vp; pixel mode passes through; dy is flipped for
  injection; accumulate to whole vp. Shift+wheel in a terminal sends plain PageUp/PageDown, with
  Shift released around the key.
- Caps Lock is read through `OH_Input_CreateKeyState`/`GetKeySwitch`; `KEY_SWITCH_ON = 2`.
- `k.kd` carries `ch` (letter typed on the other computer) and `im` (input-method language). Ctrl/Cmd+letter
  shortcuts are remapped to this PC's layout's key for that letter. `tx` is not typed: HarmonyOS
  has no global text-typing API, so fall back to the physical key.
- Files use the `file.*` family, not `fx`/`fx2`. A batch is an offer with `batch` (non-empty string)
  and `count` (integer ≥ 1); each file carries `rel` (relative path, split on `/`, every segment
  sanitised) and the receiver reports `files.done {batch, ok, where, files}` exactly once, when its
  completed count equals `count`. `file.cancel {id, pause:true}` abandons a batch without sending
  `files.done`; every other cancel sends it.
- Chunks are base64, 64 KiB of raw bytes; `file.end` carries the SHA-256 of the whole file and the
  receiver verifies both the byte count and the digest before moving the staged part file into
  place. Largest accepted file is 16 TiB. Rel paths are limited to 8 segments.
- Incoming files never go to the app's private storage. The destination is the user's chosen folder
  (persisted URI) or `Environment.getUserDownloadDir()/TwinDesk`; when the destination is not
  writable the offer is refused rather than saved somewhere the user cannot find it.

---

## 6. Startup / session flow

1. `EntryAbility.onCreate` → `Store.init`, log start.
2. `onWindowStageCreate` → load `pages/Index`, keep screen on, request the continuous task.
3. Page `aboutToAppear`: load settings/host, create `TwinDeskClient`, start discovery, start the
   1 s auth poll.
4. Page `onPageShow`: refresh display/auth, ask for input injection once per launch (system dialog),
   and — on the first show only — set `pendingConnect` when `autoConnect` + paired, because the grant
   has just been cleared by the exit and `aboutToAppear` therefore never sees it.
5. If paired + auto-connect + injection granted → connect. Otherwise the user presses Connect; a
   missing grant asks again and connects when granted (the same `pendingConnect` path finishes it).
6. After `welcome`: send displays, clipboard policy, start ping; if clipboard is on, try to arm and
   send one `clip.request`.
7. `onClose`: release held input, stop timers, mark clipboard disconnected, schedule reconnect.

---

## 7. Discovery

- Listens on UDP **47801** for TwinDesk beacons:
  `{t:"beacon", v:1, id, name, port, fp, os}`.
- Sends a broadcast probe `{t:"probe", v:1, id}`; hosts answer unicast to the sender port.
- If 47801 is busy, the wrapper reopens on a random port and relies on probe replies.
- `DiscoveryBook` is pure and tested; it ignores self/probe/broken/other-version datagrams, keeps
  devices for 10 s, sorts invites first, normalises `::ffff:` addresses.
- UI shows **Nearby computers** only while unpaired; tapping one fills address/port and starts
  pairing.
- Not implemented: BLE discovery, Accepting invites, mesh.

---

## 8. Clipboard (read this before changing it)

### Protocol

- On welcome, if the switch is on: `clip.policy {accept:true, images:false, queue:false}`.
- Incoming: `clip {text}`; write to the system pasteboard. Text only; 256 KB (`CLIP_MAX_BYTES`);
  ignore `clip.image*`; remember incoming text so it is not echoed back.
- Outgoing: `clip {text}`; remember last sent.
- Pull: `clip.request`; TwinDesk answers with its current copy if changed.
- The other computer's Clipboard master switch is **off by default**; Send and Receive are
  separate. Without the master switch nothing works in either direction. The UI shows a warning
  when that computer's policy says `accept:false`.

### HarmonyOS restriction (the important part)

`pasteboard.getData()` is protected by `ohos.permission.READ_PASTEBOARD`, a restricted permission.
The app declares it in `module.json5` and requests it from the user when **Share clipboard** is
turned on. On a PC / 2in1 the system grants it silently and remembers the choice, so copies go both
ways from the first one after that. If the profile or device refuses the request, the PasteButton
security control still provides a temporary per-run read; that fallback is kept and is what the red
button represents.

What was tried and must not be repeated:

- **Do not "fix" a 9568289 install failure by deleting the declaration.** An earlier
  `apl:normal`, `permissions:{}, acls:[]` profile did fail with
  `9568289 install failed due to grant request permissions failed` for `READ_PASTEBOARD`. That is
  obsolete: the signing profile now in use carries the ACL, and the app declares and requests the
  permission successfully. If an install fails this way, inspect the profile in use; removing the
  declaration only hides the problem and breaks background clipboard reads.
- Trying to merge the clipboard grant into the system input-injection dialog. The screen-control
  dialog is owned by the system input service; third-party permissions cannot be added to it.
- Treating a normal Toggle/Button click as authorization. It is not; only PasteButton counts for the
  temporary grant.
- Programmatically clicking PasteButton. There is no API, and synthetic clicks do not satisfy the
  security-control contract.

### Current UI contract (0.10.0)

- One remembered **Share clipboard** switch, default **off** (`Store` key `clipboard`).
- Switch off → no policy, no watcher, `clipboard.setPersistent(false)`, no authorization row.
- Switch on → `abilityAccessCtrl.createAtManager().requestPermissionsFromUser(host,
  ['ohos.permission.READ_PASTEBOARD'])`:
  - granted (the PC / 2in1 case, usually silently): `setPersistent(true)`, the row reads green
    "Clipboard authorized", and the watcher starts; no PasteButton is needed.
  - not granted: the deep burnt-red PasteButton row appears (`#9A3412`, white text, "Allow
    clipboard access"), and one successful click grants a temporary read for this run.
- Clicking the PasteButton (`PasteButtonOnClickResult.SUCCESS`) calls `authorizeClipboard()`:
  `setEnabled(true)` → policy + `clip.request` + best-effort `arm()`; then `sendLocal()` reads the
  current clipboard, starts the pasteboard `update` watcher, and sends it.
- Later copies are sent by `autoSend()` while the grant lasts. If a read fails, `stopWatching()`
  emits `manual`; the page turns the button red and shows "click Paste once again".
- The switch is **not** an authorization for the temporary path; it requests the persistent
  permission and reveals the PasteButton only when that is missing.
- Do not reintroduce the 0.9.6 launch clipboard prompt; it stacked a second dialog on top of the
  injection dialog and was rejected.

---

## 8a. Files (read this before changing it)

`core/Files.ets` implements TwinDesk's `file.*` family and the `files.done` batch answer. It is
plain TypeScript (the `@Observed` decorator is the only ArkUI-ism) and has its own suite,
`run-files.js`.

### Message flow

| Message | Fields | Meaning |
| --- | --- | --- |
| `file.offer` | `id`, `name`, `size`, `index`, `count`, optional `batch`, `rel` | propose a file; `index`/`count` number it inside its batch |
| `file.accept` | `id` | receiver opens the destination and starts taking chunks |
| `file.refuse` | `id`, `why` | `storage` (no writable destination), `too_big`, user refusal, etc. |
| `file.chunk` | `id`, `seq`, `data` (base64) | 64 KiB of raw bytes per message |
| `file.end` | `id`, `sha256` | sender's digest; receiver verifies byte count + digest |
| `file.done` | `id`, `ok`, `path` or `error` | receiver's verdict for that file |
| `file.cancel` | `id`, optional `pause` | either side aborts; `pause` is batch-level |
| `files.done` | `batch`, `ok`, `where`, `files` | receiver's final answer for a whole batch |

- The receiver answers `file.done` for every offer and `files.done` **exactly once**, when its
  completed count equals the batch's `count`. A paused batch is different: the sender ends it
  quietly and no `files.done` is sent.
- `ok` on `files.done` is true only when every file landed; `files` is the count that did.
- Rel paths: split on `/`, each segment cleaned, traversal dropped, depth capped at
  `MAX_REL_DEPTH`, and the file's own name is the fallback. The top folder of a batch is uniquified
  against what is already on disk.
- Size limit is 16 TiB (`FILE_MAX_BYTES`); an offer above it is refused rather than truncated.
- A lone file sent by this app is offered as `index:1, count:1`; outgoing batches are not
  implemented (the other computer's batches are).

### Destination and staging

- Default destination: `Environment.getUserDownloadDir() + '/TwinDesk'`.
- Optional destination: a folder picked with `fileShare`; its URI is stored and its permission
  persisted. A picker folder will only open files that already exist, so incoming bytes are written
  to the app cache (`cacheDir()/id.part`) and `fs.copy()`ed into the folder when `file.end` arrives;
  the temp is deleted afterwards.
- **Never app-private storage as a fallback.** If the destination cannot be opened, the offer is
  refused with `why:"storage"` and the batch counts it as failed. Do not "fix" this by writing into
  the sandbox — the user could not find the file.
- No silent overwrite: `freeName()` picks a fresh name inside the destination.

### Pacing and integrity

- Chunks are sent with a small inter-chunk gap, adjusted by RTT (2–40 ms, or ≤10 ms in
  fast-transfer mode) so pings and mouse events do not queue behind file bytes. The gap also yields
  the UI thread between base64/masking work.
- The whole file is hashed while streaming; `file.end` carries the digest and the receiver
  re-hashes as chunks arrive (hash updates chained in arrival order). A mismatch discards the
  partial and reports an error — never a "done" with a corrupt file.
- Send limit (1–10 concurrent) and history limit (last 50) are settings; `applySendLimit()` and
  `applyHistoryLimit()` apply them live. Starting a new send above the limit drops the oldest.
- Transfer history stores direction, name, size, time and destination in `Store`; the Files card
  filters it, opens the containing folder, deletes one record, or clears it.
- On disconnect, in-flight rows are dropped without touching finished ones; batch counters die
  with the link, since no `files.done` can arrive.

---

## 9. Keyboard layouts / input methods

- `KeyLayout.ets` has US/UK, German, French, Spanish, Dvorak, Colemak letter maps.
- With Ctrl/Cmd held, `ch` (the letter the other computer typed) is looked up in the local layout and
  the injected code is the local key for that letter. Key-up follows the same mapped key.
- Without Ctrl/Cmd, physical `code` is correct: the receiver's layout decides the character.
- Layout is a setting, stored as `keyboardLayout`; default `us`. HarmonyOS has no public API for the
  active hardware layout, hence the selector.
- `im` from `k.kd` is shown as a status chip ("Other computer input: Chinese (Simplified)"). This side
  cannot switch the system input method; HarmonyOS only lets an input-method app do that. `tx` is not
  typed; physical key fallback.

---

## 10. UI / i18n notes

- `Index.ets` is the page; reusable UI lives in `components/`. Keep the existing palette/builders
  rather than restyling.
- The Files page is `components/FilesSection.ets`: sender (picker/drag), live queue, receiver
  prompt, destination row, history with filters. It follows the same rules as the rest: keys not
  literals, focusable Text/Row with `onKeyEvent`, palette contrast.
- The destination picker returns a URI; call `fileShare.persistPermission()` on it, and
  `fileShare.activatePermission()` at launch so a remembered folder still opens. If activation
  fails, drop the stored URI and fall back to Downloads — do not keep offering a dead folder.
- Transfer notifications need `notificationManager.isNotificationEnabled()` +
  `requestEnableNotification()`; the toast is the fallback when notifications are off.
- `Strings.ets` holds English (default) and 简体中文. The choice is stored as `language`; default
  `en`, invalid values fall back to `en`.
- **Builders must take keys, not translated strings.** `@Builder` parameters are not reactive to
  `this.lang`; passing `this.t('x')` meant steps/notes/theme labels did not change when switching
  language. `noteRow(key)`, `stepRow(number,key)`, `chip(key,...)`, `themeOption(key,...)` look up
  the string inside the builder.
- The Appearance card must be included in `build()`; it was once defined but not placed, leaving
  language/theme unreachable.
- `PasteButton` is system-rendered and its text is "粘贴"/"Paste"; backgroundColor/fontColor/
  borderRadius/fontSize are settable, but its label cannot be customised. Put explanatory text
  beside it.
- Language switching was verified live in English and Chinese; the appearance card is at the top of
  the right column.
- The connection-problem dialog (`detailsOverlay`) carries the **activity log**: `Log.subscribe`
  feeds a bounded 40-line view (`LOG_VIEW_LINES`) behind Show/Hide. Keep it wired — it is the only
  diagnostics channel a user can read, since `Log` otherwise only writes to hilog.
- The Paste click must answer: `authorizeClipboard()` reports "connect first", "the other computer is not
  accepting", "nothing new" and "the system refused" instead of returning silently. Those are the
  `clipboard.offline` / `clipboard.macOff` / `clipboard.empty` / `clipboard.refused` strings.
- **Any new click target must be reachable by keyboard.** `Forget`, `Details`, `Search again`, the
  theme/language chips, the Nearby computers rows and the log Show/Hide link are `Text`/`Row` nodes so
  they keep their layout, and a `Text` is not focusable in ArkUI. The pattern is
  `.focusable(true).focusBox(this.focusRing()).onKeyEvent(... this.activates(event) ...)`, with the
  action also in `onClick`; `activates()` covers Enter, Numpad Enter and Space, because a non-BUTTON
  component gets no default activation. Decorative dots carry `.accessibilityLevel('no')`.
- Palette contrast is a rule, not a taste: every foreground has to clear 4.5:1 on the background it
  is drawn on (surface, surfaceDeep, inset, chip, field, button, okSoft/dangerSoft/accentSoft, the
  Paste fills). `muted` is deliberately lighter/darker than it looks like it needs to be for that
  reason; re-check with a contrast calculation before lowering it.
- The address field is forgiving on input and strict before dialling: `splitHostPort()` drops a
  scheme, a path and an inline `host:port`, `isPlausibleHost()` accepts IPv4 / IPv6 / host names
  (underscores included, because NetBIOS names have them), and `startPair()` refuses anything else
  plus ports outside 1–65535 with `toast.badAddress` / `toast.badPort`. Do not put a `parseInt`
  fallback back in — a `0` port used to reach the socket layer.
- Slider persistence is split: the value goes to `KvmDriven` on every frame, `Store.setNumber` only
  when `SliderChangeMode` is not `Moving`. Keep that shape or a drag writes preferences per frame.
- `Forget` goes through `confirmForget()` (system alert dialog, red confirm) because it drops the
  token *and* the pinned fingerprint; `forget()` itself stays the silent primitive that the
  `bad_token` path also uses.
- `start_window_background` has two variants: `base/element/color.json` (light) and
  `dark/element/color.json` (`#0a0f14`). It follows the *system* colour mode, which is the best a
  static launch resource can do; the in-app theme is a separate stored preference (see §12).
- The two overlays (`pairOverlay`, `detailsOverlay`) are modal by construction: the scrim `Column`
  carries the dismiss `onClick`, the card carries an empty `onClick` so the click does not reach the
  scrim, the card is a focus group (`focusScopeId(id, true)` + `focusScopePriority(id,
  FocusPriority.PRIOR)`) so Tab cycles inside it, and `focusIn(key)` (a one-turn `setTimeout` around
  `getFocusController().requestFocus`) moves focus to the safe button (`pairCancel` /
  `detailsClose`) because the node does not exist before the state change is rendered. Closing hands
  focus back to `primaryAction`. A `Text`/`Row` dialog would not do: the dismissal and the group are
  what make it behave.
- Layouts that hold a variable number of children must wrap, not use a shrinking `Blank()`: the
  status chips are a `Flex({ wrap: FlexWrap.Wrap, space: { main: LengthMetrics.vp(8), cross:
  LengthMetrics.vp(8) } })`. Rows that hold a fixed-width control (the 164 vp `Select`, the port
  field) are `Flex` with `wrap` and a `minWidth` on the text side, so the control moves to the next
  line on a narrow 2in1 window instead of squeezing the label.
- Appearance is tri-state: `themeMode` / `languageMode` hold `auto` | `light`/`dark` | `en`/`zh`, and
  `auto` is the "never chosen" default. `effectiveDark()` / `effectiveLang()` derive the value in
  force, so `palette()` and `t()` stay reactive; do not cache them in `@State` (that was the old
  `dark` / `lang` pair, which could not follow the system). The system side arrives as
  `@StorageProp('systemDark' / 'systemLanguage')`, published by `EntryAbility.syncSystemConfig()`
  from `context.config` and refreshed in `onConfigurationUpdate` — components have no
  `onConfigurationUpdate` of their own in this SDK. A system language starting with `zh` maps to
  `zh` (so `zh-Hant` reads Simplified); everything else is English.
- `loadAppearance()` migrates the pre-0.9.8 `darkMode` boolean and `language` code once and then
  deletes them (`Store.has()` distinguishes "never chosen" from "chosen as default"). If the
  Appearance keys are ever renamed again, migrate in the same place.
- The 2in1 window minimum is set in `EntryAbility.applyWindowLimits()` — `WindowLimits` is in
  **pixels**, so the 360 × 480 vp constant is multiplied by `densityPixels`; a device without
  `Window.SessionManager` just rejects the promise and the window stays freely resizable.

---

## 11. Tests

`tools/tests/` builds the core with TypeScript and runs in Node with stubs for `@kit.*` and
`libentry.so`. Run `node run-tests.js` from that directory. `.work/` is generated and ignored.

Suites:

- `run-kvm.js` — driven side, edges, wheel, Shift paging, buttons, layout remap, IME event.
- `run-client.js` — pairing against a fake TwinDesk host, welcome, ping, crossing, token/pinning,
  policy.
- `run-layout.js` — each layout, key-up pairing, reset, IME names.
- `run-discovery.js` — beacon parsing, dedupe, invites, staleness, IPv4-mapped addresses.
- `run-clip.js` — policy, receive/send, echo prevention, auto-send, size limit, refused reads,
  `clip.request`.
- `run-strings.js` — English/Chinese, argument filling, fallback.
- `run-appearance.js` — theme/language modes: Auto follows the system, an explicit choice wins,
  the label keys, and the legacy-key migration.
- `run-files.js` — offer/accept/refuse, chunk streaming, SHA-256 verify, lone and batched receive,
  `files.done` counting, pause, cancel, destination selection (Downloads vs picked folder with
  cache staging), free-name behaviour, size limit, rel sanitising, history limits, disconnect.
- `verify-protocol.js` — constants/SAS vs TwinDesk when `TWINDESK_SRC` is set.

Passing as of 0.10.0. Native `napi_init.cpp` also compiles clean. Core modules compile under
`tsc --strict` with the stubs in `tools/tests/stubs/kits.d.ts` (also mirrored in
`a scratch directory outside the project` for ad-hoc checks). The CoreFileKit stub models the
real quirks: `statSync().isDirectory()` is a **method**, `writeSync` takes `ArrayBuffer | string`,
and `copy()` is async.

When changing the page, **run hvigor**. The page cannot be typechecked by tsc.

---

## 12. Known limitations / open work

- **Clipboard:** text only, 256 KB, no pictures/queue. The other computer's Clipboard master
  switch must be on. On a PC / 2in1 the persistent `READ_PASTEBOARD` grant removes the per-run click; if it is refused, one Paste click
  per run is still needed.
- **Files:** the whole flow is implemented and Node-tested, but has not been run end-to-end against
  a real TwinDesk host in this round. Outgoing *batches* are not implemented (a multi-select becomes
  independent lone offers); incoming batches from the other computer are handled. A paused receiving
  batch ends and is not resumed. Destination must be writable; there is no app-storage fallback by design.
- **Background:** continuous task may be refused (`APP_NAP ... not in system exemption list`).
  Verify by minimising for 15–20 s and checking that the session stays online. Files stream over the
  same session, so a refused task can also freeze a transfer when the window is hidden.
- **Trackpad gestures (`k.ge`)** are ignored. Implementing zoom/back/forward/overview is tier-2 work.
- **Multiple host computers** are not modelled; `Store` has a single `host*` record.
- **One display** only; primary display in its own coordinate space, no multi-monitor/DPI mapping.
- **Discovery** is IPv4 LAN only; no BLE, invitations, mesh.
- **Non-Latin alphabets (`tx`)** fall back to physical keys; IME language is display-only.
- **Pointer speed** multiplies with TwinDesk's own speed; recommend leaving one at 1.00×.
- **System permissions:** input injection is per launch; the injection dialog wording is
  system-owned ("允许使用您的屏幕？"). Clipboard read is persistent when granted, otherwise
  Paste-button-temporary. Download-directory write and the picked-folder URI are requested when the
  user first sends/receives.
- No audio, screen sharing, or notifications beyond the file-transfer completion notice.
- The HAP is built with a local debug profile; `versionName` shown by `bm dump` can look empty, which
  is a dump quirk, not a version failure.

Potential next steps, in rough priority:

1. Obtain a `READ_PASTEBOARD` ACL profile → make the switch the only clipboard control.
2. Add `k.ge` gestures (zoom = Ctrl+`=`/`-`, back/forward, overview) with device testing.
3. Multi-host support (a host list, per-host token/fingerprint, UI).
4. Device-verify the continuous task; if refused, investigate `dataTransfer`/other modes or accept.
5. Add more end-to-end tests against a real TwinDesk host (TLS, crossing, clipboard).

---

## 13. Hard-won pitfalls / do-not-repeat list

1. **ArkTS forbids untyped object literals.** `const x = { ... }` fails with
   `arkts-no-untyped-obj-literals`. Give it an interface/class, e.g. `interface ProbeWire` in
   `Discovery.ets`.
2. **`READ_PASTEBOARD` is declared and requested now.** The old "do not add it, install fails
   9568289" rule applied to an `apl:normal`, `permissions:{}, acls:[]` profile and is obsolete —
   the current profile carries the ACL. If an install fails with 9568289, check the profile in use,
   not the declaration. Keep the PasteButton fallback for profiles that refuse the grant.
3. **Do not try to combine permissions into the system injection dialog.** It is system-owned.
4. **PasteButton onClick receives `(event, result)`.** Check
   `PasteButtonOnClickResult.SUCCESS`; a zero-arg handler ignores the grant result.
5. **Do not programmatically click or fake the PasteButton.** Security-component rules reject it.
6. **TLSSocket: bind before `on()`.** Otherwise events never arrive.
7. **Builders and language:** pass keys, look up inside the builder.
8. **Appearance card must be in `build()`.**
9. **Clipboard update listener can echo.** Set `lastApplied` before `setData`, and check
   `lastSent`/`lastApplied` in `sendText`.
10. **Only mark a copy sent when `connected`.** Otherwise a copy made while offline is recorded as
    sent and never goes on reconnect.
11. **`k.kd` without `im` means "no input method".** Clear the chip on a typed key with no `im`.
12. **Device coordinates are 3120×2080**; screenshots shown at 1920 wide need a 1.625 scale for
    `uitest uiInput click`. Use `dumpLayout` instead.
13. **DevEco/hvigor warnings** about `createMd`/`createRandom` syscap and `READ_PASTEBOARD` are
    static warnings; the declared permission is covered by the profile now, and the syscap warnings
    are expected on a PC-only build.
14. **`hdc` target may drop** after a few minutes; `hdc tconn 127.0.0.1:<device-port>` reconnects. Check
    `hdc list targets` before installing.
15. **`fs.Stat.isDirectory()` is a method.** Writing `if (stat.isDirectory)` is always truthy and
    ArkTS rejects it (`condition will always return true`, 10505001). Call it.
16. **`fs.writeSync(fd, data)` takes `ArrayBuffer | string`**, not `Uint8Array`, in this SDK's
    declarations. Pass the chunk's `ArrayBuffer` (or `buffer.slice(...)`), and keep the stub in
    `tools/tests` in step with that signature.
17. **A picker folder only opens files that already exist.** Incoming bytes therefore go to
    `cacheDir()/id.part` and are `fs.copy()`ed into the chosen folder at `file.end`; do not try to
    `openSync` a not-yet-created path inside the picked folder. Clean the temp on every failure path.
18. **Do not cache the destination per transfer.** `receiveLocation()` is re-read for each batch, so
    changing the folder (or losing its permission) takes effect without a restart; a dead stored URI
    is dropped by the page at activation.

---

## 14. Verification checklist for future changes

1. `node tools/tests/run-tests.js` → all suites pass.
2. `tsc --strict` over the core modules with the stubs → no errors.
3. Native `napi_init.cpp` compile command from README → no errors.
4. hvigor `assembleHap` → BUILD SUCCESSFUL, no ArkTS errors.
5. Install and launch on HAD-W32:
   - page renders; Appearance card present;
   - English/中文 switch updates steps, notes and chips;
   - injection dialog appears, card follows the grant;
   - Share clipboard switch off by default; on requests the persistent permission and usually reads
     green at once, otherwise shows the red Paste button; clicking it turns green;
   - Files section: send a file via picker and via drag, watch progress and cancel one; receive a
     file into Downloads/TwinDesk, then change the folder and receive again; turn **Ask before
     receiving** on and answer both ways; check history filter/open/delete/clear;
   - if another computer with TwinDesk is available: pair/connect, cross both ways, wheel,
     Shift+wheel, clipboard both ways, a file each way (single and multi-file batch from the other
     computer's Send/paste).
6. Check hilog for JS exceptions; system warnings (`FeatureManager`, `APP_NAP`, `TFO`) are not app
   crashes.

---

## 15. Environment / housekeeping

- Project: `~/Projects/TwinDesk-HarmonyOS`, its own Git repository on
  `main` (initial commit `21a1676`). Work in this project's `.git`.
- `.gitignore` keeps generated trees (`build/`, `.hvigor/`, `oh_modules/`, `node_modules/`,
  `tools/tests/.work/`, `.cxx/`, `.idea/`, `.deveco/`, `.bitfun/`) and all signing material
  (`*.p12`, `*.p7b`, `*.cer`, keys, `signingConfigs/`) out. Do not force-add any of them.
- Signing profile lives outside the project under `~/.ohos/config/` and is
  **not referenced** by the committed `build-profile.json5`: the product builds unsigned until a
  profile is added locally. Re-adding the `signingConfigs` block is a one-off DevEco action; do not
  commit it (it contains encrypted passwords and machine paths).
- `tools/tests/node_modules` exists locally for the test run; it is ignored.
- `CHANGELOG.md` is the authoritative version history; bump `versionName`/`versionCode` in
  `AppScope/app.json5` and add an entry for every shipped change.
- Current artifact: `entry/build/default/outputs/default/entry-default-unsigned.hap` (0.10.0) from
  the check-in profile; a signed HAP needs the local signing block above.
