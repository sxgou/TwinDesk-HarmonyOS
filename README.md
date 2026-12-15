# TwinDesk for HarmonyOS

<p align="center"><img src="entry/src/main/resources/base/media/startIcon.png" width="96" alt="TwinDesk icon"></p>

A HarmonyOS PC client for [TwinDesk](https://github.com/InukaAsith/TwinDesk): the host computer
keeps the keyboard and mouse, and pushes the pointer across the screen edge onto the HarmonyOS PC.
Keys and clicks follow the pointer, and pushing back through the same edge hands control back to
the other computer again.

The other computer runs the stock upstream TwinDesk app — it can be a Mac, a Windows PC or a Linux
computer. This project is only the HarmonyOS side.

```
   ┌────────────────┐   pointer crosses here   ┌──────────────┐
   │ Other computer │ ───────────────────────► │ HarmonyOS PC │
   │    (host)      │ ◄─────────────────────── │   (guest)    │
   └────────────────┘   push back to return    └──────────────┘
        owns input                              injects input
```

**Status: experimental but runnable.** The HAP builds with hvigor, installs and runs on a HarmonyOS
PC; the UI, language switch, layout selector, clipboard controls, file transfer and injection
dialog have been exercised on a real PC. End-to-end input and file transfer still need another
computer running TwinDesk on the same network. See [docs/verification.md](docs/verification.md) for
exactly what was tested, and [Limitations](#limitations). For a code-level handoff, see
[HANDOFF.md](HANDOFF.md).

## How it works

TwinDesk already has a "driven" side: a normal app that receives `k.mm` / `k.kd` / `k.md` and
injects them. On macOS and Windows that is a native helper; on Android it is the app itself. This
project implements the same guest role with:

| Part | File | Job |
| --- | --- | --- |
| Transport | `entry/src/main/ets/core/WsTransport.ets` | TLS + RFC 6455 WebSocket over `@ohos.net.socket` |
| Protocol | `entry/src/main/ets/core/Protocol.ets` | message types, pairing hash, 6-digit code |
| Session | `entry/src/main/ets/core/TwinDeskClient.ets` | pair, `hello`/`welcome`, ping, reconnect, pinning |
| Driven side | `entry/src/main/ets/core/KvmDriven.ets` | `kvm.take`, moves, buttons, wheel, keys, return edge |
| Clipboard | `entry/src/main/ets/core/Clipboard.ets` | `clip`/`clip.policy`, Paste-button grant, echo prevention |
| Files | `entry/src/main/ets/core/Files.ets` | `file.*`/`files.done`, chunks, SHA-256, batches, save locations, history |
| Injection | `entry/src/main/cpp/napi_init.cpp` | `OH_Input_Inject*` bridge, DOM code → `KEYCODE_*` |
| UI | `entry/src/main/ets/pages/Index.ets`, `entry/src/main/ets/components/` | sidebar, pairing, permissions, settings, clipboard; file page and transfer rows |

`@ohos.net.webSocket` is not used because it cannot expose the peer certificate, and TwinDesk
pins that certificate by SHA-256 and derives the pairing code from it. `TLSSocket` can.

Why the HarmonyOS side can only be the guest: the system gives ordinary apps no way to capture
global keyboard and mouse input, so this side cannot drive the other computer. It can inject input,
which is exactly what the guest role needs. The return edge is therefore detected from the position this
app itself injects — while it is driven, nothing else moves the pointer.

## Requirements

- HarmonyOS 6 on a PC / 2in1 device (API 20+, where `OH_Input_RequestInjection` exists).
- DevEco Studio 6.x with the HarmonyOS SDK, or a matching `hvigor` + SDK for CLI builds.
- TwinDesk on the other computer (macOS, Windows or Linux), from
  <https://github.com/InukaAsith/TwinDesk> (GPL-3.0).
- Both machines on the same network. TwinDesk listens on TCP **47800** (TLS, self-signed).

## Build

The bundle name is `com.hmflow.twindesk`. A HAP must be signed with a profile that allows that
bundle; generate one in DevEco Studio (see [Signing](#signing)).

In DevEco Studio:

1. **File → Open** this directory.
2. **File → Project Structure → Signing Configs** → *Automatically generate signature*.
3. Connect the PC (`hdc list targets` should show it) and press **Run**.

From the CLI, with `hvigorw` on `PATH`:

```sh
hvigorw --mode module -p product=default assembleHap
# unsigned output: entry/build/default/outputs/default/entry-default-unsigned.hap
hdc install entry/build/default/outputs/default/entry-default-signed.hap   # after Signing below
```

The CLI build stops at an *unsigned* HAP until a signing config is added (see [Signing](#signing));
with one, hvigor also writes `entry-default-signed.hap`.

The native part alone can be compile-checked without DevEco, if you have the native SDK:

```sh
SDK=$HOME/.harmonybrew/Cellar/ohos-sdk-native/26.0.0.38
$SDK/llvm/bin/clang++ -std=c++17 -fPIC -shared -O2 \
  --target=aarch64-linux-ohos --sysroot=$SDK/sysroot \
  -I$SDK/sysroot/usr/include \
  -o /tmp/libentry.so entry/src/main/cpp/napi_init.cpp \
  -L$SDK/sysroot/usr/lib/aarch64-linux-ohos \
  -lace_napi.z -lohinput -lhilog_ndk.z
```

### Signing

`build-profile.json5` deliberately carries **no** `signingConfigs` block: a profile is bound to one
machine and one developer certificate, and it stores (encrypted) passwords, so it must not be part of
the project. The check-in version builds an unsigned HAP and hvigor prints
`No signingConfig found for product default`.

To get an installable HAP, do one of these **without committing the result**:

- DevEco Studio: **File → Project Structure → Signing Configs** → *Automatically generate signature*.
  It writes a `signingConfigs` block into `build-profile.json5`; keep that addition out of version
  control (or delete it before committing), and leave `"signingConfig": "default"` in the `default`
  product only locally.
- Or reuse the profile you already have outside the repository
  (`~/.ohos/config/*.p12`, `*.p7b`, `*.cer`) by pasting an equivalent block yourself.

If the bundle name must stay `com.hmflow.twindesk`, the profile has to cover that bundle; otherwise
change `bundleName` in `AppScope/app.json5` to one your existing profile covers.

## On the other computer

1. Install and open TwinDesk. The PC connects out to it; nothing has to be started from the
   other computer.
2. When the PC asks to pair, TwinDesk shows the request with the six digits. Check that they match
   the PC's screen, then click **Allow**.
3. Open TwinDesk's **Settings → Mouse** tab and:
   - turn the tab's master switch on (**Cursor sharing**),
   - turn on **Use here, control there** (`Use Mouse and Keyboard on <this PC>`),
   - drag this PC's screen in the crossing map to the side of the other computer where it
     physically sits,
   - leave **Let it control this computer** off — this client never drives the other computer.

The same switches are in the menu bar under **Mouse & Keyboard**.

For clipboard text, open TwinDesk's **Settings → Clipboard** on the other computer and turn on
its tab's
master switch (it is off by default), then **Send** and **Receive**. *Instantly* is the useful mode;
*When you switch* only sends when the pointer crosses. If the other computer's Receive is off, this
app shows a warning under Clipboard text.

Command and Control are swapped by default for a PC guest: in **Settings → Keyboard**, **Swap Ctrl
and Command** ("Ctrl works as ⌘") means <kbd>⌘</kbd>+<kbd>C</kbd> on the other computer arrives here
as <kbd>Ctrl</kbd>+<kbd>C</kbd>. Turn it off to send the physical keys instead.

## On the HarmonyOS PC

1. Open **TwinDesk**. On launch HarmonyOS asks whether the app may inject input; allow it. The grant
   lasts for this run only (HarmonyOS clears it when the app exits), so it is one tap per launch.
   With **Connect on launch** on, the session now starts by itself as soon as you allow the dialog.
   Without the grant the other computer's crossings are refused and the status card says so in red.
   If you dismissed the dialog, press **Connect** to be asked once more.
2. Pair with the other computer. When both are on the same network it appears under **Nearby
   computers** within a few seconds — tap it. (TwinDesk announces itself over UDP 47801; the address
   and port 47800 can still be typed by hand.)
3. Compare the six digits with the other computer and press **Codes match**; then allow the
   pairing on that computer.
4. Press **Connect**.

The address bar stays at the top of the **Connection** page, so another computer can always be
paired from there. Every paired computer is kept under **Saved computers**: click a saved computer
to make it active and connect right away, or use **Forget** to remove just that one.

The **Appearance** card switches between light and dark colors, and between English and 简体中文.
**System** follows this PC's dark mode and display language until you pick one, and keeps following
it afterwards; an explicit choice is remembered and wins. **Keyboard layout** should be set to this
PC's hardware layout so shortcuts from the other computer (⌘+C, ⌘+Z, …) land on the letter keys this
layout actually uses. While the other computer is typing with an input method, the status chips show
its language (for example *Other computer input: Chinese (Simplified)*).

**Share clipboard** is a remembered switch (off by default). Turning it on asks for the persistent
`READ_PASTEBOARD` permission; on a PC / 2in1 the system grants it silently and remembers the choice
(Settings → Privacy & security), so copies go both ways from the first one without a click. Until
that permission is granted the card shows one Paste authorization button:

- unapproved, the button is deep burnt-red; tapping it grants the temporary clipboard read for
  this run, sends the current copy, starts watching and asks the other computer for its current
  copy;
- once approved, the same button turns green with **Clipboard authorized**, and copies go both ways
  without further clicks.

HarmonyOS can end a temporary grant when the app is backgrounded; the button then turns red again
and one tap renews it. Turning the switch off hides the button, stops the watcher and drops the
persistent flag.

### Files

The **Files** section sends and receives files over the existing session:

- **Send to the other computer**: **Choose files** (multi-select) or drag files onto the card.
  Each file is offered to the other computer; once accepted it streams with per-file progress,
  speed and a Cancel button.
  Up to ten files transfer at once; the rest wait in line.
- **Received from the other computer**: saved to **Downloads / TwinDesk** by default, or to a folder
  chosen with **Change…** (the choice is remembered and its access persisted). Files from a multi-file
  Send/paste keep their folder structure. **Ask before receiving** makes each incoming file wait
  for **Receive**/**Refuse**; a finished receive is announced with a toast and a notification.
- **Transfer history** keeps the last 50 files with direction, size and destination; filter it,
  open the containing folder, or clear it.
- **Prefer a smooth pointer** (on by default) slows the stream a little when it would make the
  pointer lag; turn it off to finish transfers faster.

The first receive asks for permission to write the Downloads directory. If it is refused, an
incoming file is declined with a reason instead of being written into the app's hidden storage, so
nothing is lost where the user cannot find it.

Then just push the other computer's pointer past the edge toward the HarmonyOS screen. To come back,
push it back through the same edge (24 points of resistance so a bounce does not hand control back
by accident). **Disconnect** or turning **Accept input from the other computer** off sends the pointer home.

If the wheel scrolls the wrong way on this machine, turn on **Invert scrolling**; **Wheel speed**
changes how far one notch goes. Terminals such as HiShell and `less` ignore wheel events but scroll
with PageUp / PageDown, so **hold Shift while you scroll** there: the wheel stays a normal scroll
everywhere else, and with Shift it sends a plain PageUp / PageDown (Shift is released around the
key so the terminal sees what its own scrollback shortcut sends).


> Keep the other computer awake. TwinDesk's input is only captured while it is running; a sleeping
> computer stops sending moves.

## Limitations

- **The UI has run, the link to another computer has not been re-tested here.** The HAP installs and
  launches on a HarmonyOS PC, but the TLS session and a real crossing still need another computer
  running TwinDesk; expect to iron out small details there.
- **Mouse, keyboard, clipboard text and files.** No clipboard pictures, audio, screen sharing or
  notifications beyond a finished transfer. Clipboard pictures are ignored and the Recent list is
  not kept. File transfer has not been re-run against a real TwinDesk host here; the Node suite
  drives it against a simulated peer.
- **One display.** The primary display's size is reported to the other computer, and injection
  targets the primary display's own coordinate space. Multi-monitor layouts and per-monitor DPI are not handled.
- **The other computer drives, the HarmonyOS PC is driven.** The reverse direction would need global
  input capture, which ordinary HarmonyOS apps do not have.
- **No trackpad gestures.** `k.ge` messages are ignored; pinch/swipe gestures do not reach the PC.
- **Pointer speed multiplies with the other computer's.** TwinDesk scales moves by its own speed
  setting before sending, and this app scales them again by its slider. Leave one at 1.00×. TwinDesk
  passes deltas through unchanged, so on a scaled display the pointer may feel slower or faster than
  on the other computer; the slider is there for that.
- **Discovery is local-network only.** TwinDesk's UDP beacons (47801) are read on the current
  network; Bluetooth discovery and the other computer's *invite* flow are not implemented.
- **Background behaviour depends on the continuous task.** The app requests a continuous task
  (`multiDeviceConnection`) when it opens, so the session's timers and the per-process injection
  grant survive while the window is in the background; the system shows its usual "running"
  notification. If the device refuses the task, minimising may still freeze the app and the other
  computer drops the session after 8 s (it reconnects when the window returns).
- **Injection consent is per app and can be revoked** by the system; the PC then refuses crossings
  until it is granted again.
- **Non-Latin alphabet layouts** (`tx`) fall back to the physical key: HarmonyOS has no public API
  for typing arbitrary text globally. Input-method languages (`im`) are reported in the UI, but only
  an input-method app may switch the active method, so enable that language on this PC yourself.
- **Clipboard reading in the background** needs `ohos.permission.READ_PASTEBOARD`. On a PC / 2in1
  the persistent grant is what makes copies flow without a click; where the system withholds it,
  sending this PC's copy falls back to the Paste security button. Incoming copies need no
  permission.

## Security

- TLS 1.2 with the other computer's self-signed certificate, accepted *only* by fingerprint
  pinning: the SHA-256 of the DER certificate is stored at pairing time and compared on every later connection.
  A mismatch aborts before the token is sent.
- Pairing uses TwinDesk's numeric comparison: a 6-digit code from
  `sha256("macshare-sas-v1" ‖ fingerprint ‖ guest nonce ‖ host nonce)`, shown on both screens.
  Both people must confirm, and the user on the other computer must also allow it.
- The long-lived token is stored in app preferences (`preferences`), not in plain files.
- Any code on the LAN can still reach port 47800 and attempt to pair; the six digits and the
  approval on the other computer are the defence, exactly as upstream.

## Tests

The session logic is plain TypeScript and is exercised outside the HAP with stand-ins for the
HarmonyOS kits:

```sh
cd tools/tests
npm install
npm test
```

See `tools/tests/README.md`. Set `TWINDESK_SRC` to a TwinDesk checkout to also cross-check the wire
constants and pairing hashes against its implementation.

## Screenshots

Captured on a HarmonyOS PC in Chinese; device names, addresses and history entries are illustrative.

| Overview | Connection |
| --- | --- |
| <a href="docs/screenshots/overview.jpg"><img src="docs/screenshots/overview.jpg" width="420" alt="Overview"></a> | <a href="docs/screenshots/connect.jpg"><img src="docs/screenshots/connect.jpg" width="420" alt="Connection"></a> |
| **Files** | **Mouse & keyboard** |
| <a href="docs/screenshots/files.jpg"><img src="docs/screenshots/files.jpg" width="420" alt="Files"></a> | <a href="docs/screenshots/input.jpg"><img src="docs/screenshots/input.jpg" width="420" alt="Mouse and keyboard"></a> |
| **General** | |
| <a href="docs/screenshots/general.jpg"><img src="docs/screenshots/general.jpg" width="420" alt="General"></a> | |

More captures and capture instructions are in [`docs/screenshots/`](docs/screenshots/).

## Layout

```
AppScope/app.json5                     bundle name, icon, label
build-profile.json5                    products, SDK versions
entry/src/main/module.json5            abilities, INTERNET permission, 2in1/tablet
entry/src/main/ets/entryability/       UIAbility, keep-screen-on, background task
entry/src/main/ets/pages/Index.ets     the page: state, pages, overlays, navigation
entry/src/main/ets/components/         Theme (palettes), TransferWidgets (job/history rows),
                                       FilesSection (the Files page)
entry/src/main/ets/core/               transport, protocol, session, driven side, discovery,
                                       clipboard, keyboard layouts, appearance modes, UI strings
entry/src/main/cpp/                    NAPI input injection
entry/src/main/cpp/types/libentry/     TypeScript declarations for the .so
docs/protocol-notes.md                 the TwinDesk subset this client speaks
docs/verification.md                   what was checked without a device
HANDOFF.md                             code-level handoff for the next engineer/agent
tools/tests/                           Node test suite (npm test)
```

## Licence

GPL-3.0. The protocol, the pairing scheme and the input semantics come from
[TwinDesk](https://github.com/InukaAsith/TwinDesk) by Inuka Asith, also GPL-3.0. See `LICENSE`.
