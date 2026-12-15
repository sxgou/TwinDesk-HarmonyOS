# Changelog

## 0.10.0 — 2026-12-05

Files travel between the two machines, the clipboard no longer needs a click on every launch on a
PC, and the settings moved into a sidebar.

- **File transfer, both directions.** **Choose files** (multi-select) or drop files on the send
  card; each file is offered to the other computer and streamed in 64 KiB base64 chunks with a
  running SHA-256. The other computer answers `file.accept`/`file.refuse`, shows its progress in its
  own UI, and reports where the file landed (`file.done`). The send card shows per-file state, progress, smoothed speed and a
  Cancel button; up to ten files may stream at once (`Files at once`, 1–10) and the rest wait in a
  queue.
- **Received files land in a real folder.** By default the purpose-made **TwinDesk** folder in
  Downloads; **Change…** picks another folder, whose access is persisted with `FILE_ACCESS_PERSIST`
  so it survives a restart, and **Use default** goes back. `READ_WRITE_DOWNLOAD_DIRECTORY` is
  requested on first use, and received files are staged in the app cache and copied into place once
  complete (a picker folder only opens files that already exist). If the chosen folder is gone the
  app says so and falls back to Downloads/TwinDesk.
- **Folders survive a batch.** A multi-file Send or paste on the other computer carries a `batch`
  id and each file's `rel` path; the receiving side recreates those folders (bounded to 8 levels, sanitised
  segments) and answers `files.done {batch, ok, where, files}` when the batch finishes. A sender
  that pauses its batch sends `file.cancel {pause:true}`, which ends the receiver quietly without a
  `files.done`.
- **Incoming transfers are verified and bounded in size.** Offers above the protocol's 16 TiB limit
  are refused as `too_big`; a chunk that would exceed the declared size, a short file at `file.end`
  and a SHA-256 mismatch all fail the transfer with `file.done ok:false`, remove the partial file
  and report the reason instead of leaving a truncated file behind. Undecodable chunks and storage
  errors take the same path.
- **No silent overwrites.** Every landing name is probed in its folder and, if taken, prefixed with
  a timestamp; only the final path segment is renamed, so recreated folders keep their names.
- **Ask before receiving** (off by default) makes an incoming file wait for **Receive**/**Refuse**
  on the PC before streaming starts; a timeout declines it.
- **Transfer history** keeps the last 50 received and sent files with direction, size, time and
  where they went; filter by **All / Received / Sent**, open the containing folder, or clear the
  records.
- **A finished receive is announced** with a toast and a system notification (permission asked
  once).
- **Transfers yield to the pointer.** The gap between chunks is adapted to the measured RTT so the
  1 s ping and the other computer's mouse events stay on time; **Prefer a smooth pointer** (on by
  default) can be turned off to favour transfer speed, which narrows the cap.
- **Persistent clipboard read on a PC.** `ohos.permission.READ_PASTEBOARD` is now declared and
  requested when **Share clipboard** is turned on. A 2in1/PC grants it silently and remembers the
  choice, so automatic sending works from the first copy; where it is refused, the Paste security
  button remains the way in. Turning the switch off drops the persistent flag.
- **Sidebar navigation.** The single long page became **Overview**, **Connection**, **Mouse &
  Keyboard**, **Clipboard**, **Files** and **General** sections, so the transfer card, transfer
  history, save location and the new settings have room; the status chips and the primary action
  stay on the overview.
- Internally: file transfer lives in `core/Files.ets` (transport, batching, destinations, history);
  `run-files.js` adds 30+ checks across sending, receiving, batching, cancellation, limits and path
  handling, using an in-memory CoreFileKit stub with real per-handle offsets. The tests spotted a
  real-API quirk: `fs.Stat.isDirectory()` is a method, not a property. The Files page moved out of
  `Index.ets` into `components/`: the palettes (`Theme.ets`), the transfer and history rows
  (`TransferWidgets.ets`, progress driven by `@ObjectLink` so streaming does not rebuild the row)
  and the page itself (`FilesSection.ets`), which keeps its state linked to the page.

## 0.9.8 — 2026-12-01

An install-blocking API level, a launch setting that never took effect, and a Paste click that could
do nothing without saying so.

- **Minimum API raised to 20** (`compatibleSdkVersion: 6.0.0(20)`) and **`deviceTypes` trimmed to
  `2in1`**. The HAP declared `minAPIVersion` 12 while `libentry.so` is linked `BIND_NOW` against the
  API-20 `OH_Input_*` injection symbols, so it could install on devices where the native module
  cannot even be loaded; tablets were listed although global input injection is a 2in1 capability.
- **Signing is no longer part of `build-profile.json5`.** The file carried one machine's
  `.p12`/`.p7b`/`.cer` paths and encrypted passwords. The checked-in build now produces an unsigned
  HAP (hvigor prints `No signingConfig found for product default`); the README explains how to add a
  local profile without committing it.
- **Connect on launch works.** HarmonyOS clears the injection grant on exit, so `aboutToAppear` never
  saw it and the session only started after a manual **Connect**. The first `onPageShow` now remembers
  the intent and connects as soon as the injection dialog is allowed; an explicit **Disconnect**
  cancels it, and returning from the background does not reconnect on its own.
- **The Paste click always answers.** It now says when there is no session
  (`clipboard.offline`), when the other computer is not accepting items (`clipboard.macOff`), when
  nothing new was copied (`clipboard.empty`) and when the system refused the read (`clipboard.refused`), instead
  of returning silently and leaving a green button on an offline screen.
- **Activity log in the connection-problem dialog.** `Log` collected 200 lines that nothing
  displayed; the dialog gained a Show/Hide log panel with the last 40 lines, fed by
  `Log.subscribe`.
- **Text contrast raised to WCAG AA.** `muted` — the colour of most 11 px hints — was 3.3:1 on the
  dark cards and 3.4:1 on white; it is now `#7d90a3` / `#58697c`. The light theme's `accent`,
  `accent2`, `ok`, `warn` and `bad` were darkened so that every foreground clears 4.5:1 on the
  surface, inset, chip, field and button it is actually drawn on (84 palette pairs checked). The
  Paste button's two fills became palette entries (`pasteOff` / `pasteOn` / `onPaste`): its green
  now carries white at 7.3:1 instead of 3.5:1, and no hard-coded hex is left in the card.
- **Every control is reachable with Tab.** `Forget`, `Details`, `Search again`, the Light/Dark and
  language chips, the Nearby computers rows and the log Show/Hide link were `Text`/`Row` nodes with
  only an `onClick`: Tab skipped them and Enter/Space did nothing. They are now `.focusable(true)` with an
  accent `focusBox` ring and an `onKeyEvent` that activates on Enter, Numpad Enter or Space
  (`Index.activates`). The decorative status dots are hidden from accessibility
  (`accessibilityLevel('no')`).
- **The address field takes what people paste.** `https://192.168.1.20/`, `192.168.1.20:47801` and
  `peer.local` all work now: the scheme, path and an inline port are split off, the host is checked
  (IPv4/IPv6/host name) and the port has to be 1–65535. A URL, a typo or a `0` port is refused with
  its own message instead of an opaque socket error, and the fields show the normalised values.
- **Dragging a speed slider no longer writes preferences 60 times a second.** The value is applied
  live to the pointer/wheel, but `Store.setNumber` only runs when the drag is not `Moving`.
- **Forget asks first.** It drops the token and the pinned fingerprint, so it now opens a
  confirmation dialog naming the other computer; the confirm button is red. Cancelling leaves the
  pairing.
- **The launch window matches the system colour mode.** `start_window_background` was a dark colour
  in `base` only, so a light-themed launch flashed dark. It is now the light background in `base`
  and `#0a0f14` in a `dark` qualifier; both variants are in the compiled resource index.
- **The page scrollbar is visible again** (`BarState.Auto` instead of `Off`), so a desktop window
  shows that there is more content below the fold.
- **The two dialogs behave like dialogs.** The pairing overlay and the problem dialog now close when
  the scrim is clicked (the pairing one goes through Cancel), put initial focus on their safe button
  (`pairCancel` / `detailsClose`) with `FocusController.requestFocus`, keep Tab inside the card with
  `focusScopeId(..., true)` + `focusScopePriority(PRIOR)`, and hand focus back to Connect when they
  close. A click on the card itself is swallowed, so it does not dismiss.
- **Narrow windows wrap instead of overflowing.** The status chips — up to five of them — were a
  `Row` ending in a `Blank()`, which overflows as soon as the row runs out of space; they are a
  wrapping `Flex` with 8 vp gaps now. The Appearance row and the Keyboard layout row drop their
  control onto a second line (text keeps a `minWidth`, the `Select` gets `maxWidth: 100%`) instead of
  squeezing the label to one character wide.
- **Appearance follows the system until you choose.** Both groups gained a **System** option
  (`appearance.auto`) and the stored values became tri-state (`themeMode`, `languageMode`); a build
  that only stored the old `darkMode` boolean / `language` code is migrated once, and the legacy keys
  are dropped. The system colour mode and language reach the page through `AppStorage` from
  `EntryAbility.onConfigurationUpdate`, so a system change repaints without restarting. Any system
  language starting with `zh` reads as 简体中文, everything else as English.
- **Keyboard layout names are translated** (`layout.us` … `layout.colemak`) instead of showing the
  English names in both languages.
- **The window has a minimum size** of 360 × 480 vp (`setWindowLimits` in `onWindowStageCreate`,
  scaled by the display density), so a 2in1 window cannot be dragged down to a strip where the cards
  collapse. A device that refuses the call keeps a freely resizable window.
- Removed five strings left over from the 0.9.4/0.9.5 clipboard UI (`clipboard.send`, `sendHint`,
  `auto`, `pull`, `pulled`).
- Internally: the theme/language derivation moved to `core/Appearance.ets` (pure, covered by the new
  `run-appearance.js` suite, 31 checks), and the unused `Inject.cancelAuthorization` — with its native
  `OH_Input_CancelInjection` bridge — along with `Store.setDeviceName`, `Strings.languageName` and the
  native `getPointer`/`setPointer` exports are gone. The test stubs were trimmed to match.

## 0.9.7 — 2026-12-01

The launch clipboard prompt was too much, so the switch is back with a coloured authorization
button.

- Removed the **Share clipboard?** launch prompt and its overlay.
- **Share clipboard** is a normal remembered switch again (off by default). When it is on, the card
  shows one Paste authorization button:
  - unapproved: deep burnt-red (`#9A3412`) with white text, on a warm inset background;
  - approved: green (`#0E9D68`) with **Clipboard authorized** and the automatic-send hint.
- The button stays visible while the switch is on, so authorization can be renewed after the
  temporary grant ends; turning the switch off hides it and stops the watcher.
- Status under it reports received/sent copies or a refusal.

## 0.9.6 — 2026-12-01

Clipboard moved into one launch prompt; the in-app switch and buttons are gone.

- On launch the first thing shown is **Share clipboard?** with a Paste security button and
  **Not now**. Choosing either asks for the screen-control grant; the Paste choice grants the
  clipboard read first, then the system dialog appears. This is one app popup plus the unavoidable
  system allow.
- A Paste click sends the current copy, arms the watcher and asks the other computer for its current
  copy. The prompt closes; copies then go both ways without further UI.
- No clipboard switch, no Send/Pull buttons, and no clipboard row in *This computer*.
- **Not now** leaves clipboard off for that run; the app still works. The prompt returns on the
  next launch, because HarmonyOS does not persist the clipboard grant for normal apps.

## 0.9.5 — 2026-12-01

Clipboard follows the switch.

- **Share clipboard** is the only setting and is remembered. Turning it on sends the policy, asks
  the other computer for its current copy (`clip.request`) and tries to arm automatic sending
  straight away.
- On launch with the switch on, the welcome does the same automatically: no need to open the
  clipboard settings again.
- Automatic sending stays on after the first Paste click; the prominent **Allow automatic sending**
  action only appears when the temporary HarmonyOS read grant is missing (which is one click per
  launch, since HarmonyOS does not persist it for normal apps).
- The status row shows whether automatic sending is on, the last copy, or that one Paste click is
  needed again.

## 0.9.4 — 2026-12-01

Other computer → HarmonyOS clipboard was confirmed working once the other computer's Clipboard
switch was on; this release makes the other direction obvious and easier.

- **Send this PC’s clipboard** moved into the status card at the top, next to the Paste security
  button, so it is visible as soon as the session is online. It was a small row at the bottom of
  *This computer* before.
- After the first Paste click, TwinDesk watches pasteboard updates and sends later copies without
  another click while the temporary read grant lasts (HarmonyOS ends it when the app is
  backgrounded). If it ends, the card asks for one more click.
- The clipboard hint now says exactly what has to be clicked; it no longer implies that sending is
  automatic from the start.

## 0.9.3 — 2026-12-01

Clipboard diagnosis and recovery.

- **Pull from other computer** sends `clip.request`, so a copy made before connecting (or before
  the switch was on) can be fetched without copying again.
- The clipboard row now reports the last event: received characters, sent, or the error. If the
  other computer's `clip.policy` says it does not accept clipboard items (its Clipboard master
  switch or Receive is off), a warning says so.
- The Paste security button now checks `PasteButtonOnClickResult.SUCCESS` before reading, as the
  clipboard API requires; a refused click is reported instead of reading an empty clipboard.
- Clipboard activity and failures are logged with lengths to hilog.
- README explains that TwinDesk's Clipboard master switch is off by default and must be enabled
  with Send/Receive.

## 0.9.2 — 2026-12-01

- Removed the input-injection row from **This computer**: the system dialog already asks for the
  grant, and the hero chip plus the warning under Connect still show when it is missing.

## 0.9.1 — 2026-12-01

Build and runtime fixes found by compiling and launching 0.9.0 on a HarmonyOS PC.

- Fixed the ArkTS error in `Discovery.ets` (an untyped object literal) that stopped
  `CompileArkTS`.
- The Appearance card (light/dark and language) was defined but not placed in the page; it is now
  at the top of the right column.
- Switching language now updates every string, including the step list, notes, theme buttons and
  status chips. Builders look their own strings up instead of receiving an already-translated value.
- Verified: signed HAP builds with hvigor, installs and launches on HAD-W32; English/中文 switching
  and the layout selector render and work; the injection grant dialog is asked on launch.

## 0.9.0 — 2026-11-30

Second-tier work, part two.

- **Languages**: English (default) and 简体中文, switched in **Appearance** and remembered. The
  page's strings now come from one table (`core/Strings.ets`); diagnostics stay English.
- **Keyboard layouts**: a **Keyboard layout** setting (US/UK, German, French, Spanish, Dvorak,
  Colemak) moves Ctrl/Cmd + a letter to this layout's key for that letter, so a shortcut works
  across different layouts. The other computer's input-method language (`k.kd im`) is shown as a
  status chip;
  `tx` falls back to the physical key because HarmonyOS cannot type arbitrary text globally.
- **Discovery**: listens for TwinDesk's UDP beacons on 47801 and lists **Nearby computers**; tapping
  one fills the address/port and starts pairing. Falls back to a direct probe on a random port if 47801
  is taken.
- **Clipboard text**: applies the other computer's copies to the HarmonyOS pasteboard; **Send
  clipboard** uses a Paste security button for the temporary read grant. Text only, 256 KB limit, echo prevention,
  opt-in with a switch.

## 0.8.0 — 2026-11-30

Second-tier work, part one.

- **Background keep-alive**: a continuous task of type `multiDeviceConnection` is requested when the
  page is up (`ohos.permission.KEEP_BACKGROUND_RUNNING`). While it is granted the process keeps
  running with the window in the background, so the session does not drop and the per-process
  injection grant stays valid. If the system refuses it, the app falls back to the old behaviour.
- **Tests in the repository**: `tools/tests/` builds the ArkTS core with TypeScript and runs the
  driven-side and session tests in Node, plus the optional cross-check against TwinDesk's own
  protocol implementation (`TWINDESK_SRC`). `npm test`.

## 0.7.2 — 2026-11-30

- The injection grant is now re-read every second, so the status chip follows the system dialog
  (and a revocation or another app taking the grant over). If the query fails, the status from the
  authorization callback is used instead of showing "not granted".
- The in-app **Grant input injection** button is gone: the system dialog is the only way to grant.
- **No auto-connect without the grant.** The app asks on launch; if it is not granted, the session
  waits for **Connect**, which asks again and connects as soon as the grant arrives.
- While the grant is missing, the status card shows a red line next to the primary action (amber
  while the dialog is up). A crossing refused for lack of the grant also asks again (at most once
  every 5 s), so the dialog appears exactly when the other computer tries to take over.

## 0.7.1 — 2026-11-30

- Input injection is requested automatically on launch (and before connecting) instead of requiring
  the in-app button; a dismissal still leaves the button for a retry.
- The UI says that HarmonyOS clears the grant when the app exits, so one "Allow" per launch is
  expected.

## 0.7.0 — 2026-11-30

The first "daily use" pass.

- **Details dialog**: when a connection fails, the status card offers **Details** with the error and
  the usual causes (other computer awake, same network, pairing, injection grant). Esc closes it.
- **Caps Lock follows the input** (`kvm.caps`): the client reads the system's Caps Lock switch and
  turns it to match the other computer's when a crossing happens, and reports its own when the
  pointer goes home.
- **Cursor lock** (`kvm.lock`) is shown as a chip while the other computer has the cursor locked here.
- **Latency**: the ping round trip is shown in the status chips.
- **Retries are visible**: “Automatic retry #n in ~Ns”, and the primary button becomes **Retry now**
  while a retry is pending.
- **Connect on launch**: an option to start the session as soon as the app opens (on by default for
  a paired computer).
- **Display changes** (resolution, display add/remove) are picked up through `display.on('change')`
  and reported to the other computer again.
- Smaller touches: Enter in the port field pairs, hover feedback on text actions.
- New app icon: two overlapping screens on a blue→teal gradient (layered icon + 144 px start icon).
- Removed the on-screen Activity panel and the per-event debug traces (wheel / click / drag). The
  useful lifecycle and error lines still go to `hilog` (`hdc hilog | grep TwinDesk`).

## 0.6.0 — 2026-11-26

- New layered app icon and start icon.
- Removed the on-screen Activity log panel and the per-event debug traces.

## 0.5.0 — 2026-11-26

- Shift + wheel sends PageUp / PageDown for terminals (HiShell, `less`) instead of a global
  "wheel pages in terminals" switch. Shift is released around the key so the terminal receives a
  plain PageUp / PageDown; the wheel alone keeps scrolling normally everywhere.

## 0.4.3 — 2026-11-26

- The terminal-wheel switch shows an amber reminder in the status card with a one-tap Undo, and a
  warning subtitle while it is on.

## 0.4.2 — 2026-11-26

- Wheel trace includes the pointer position (diagnostic only, removed in 0.7.0).

## 0.4.1 — 2026-11-26

- Traces for modified clicks and drags (diagnostic only, removed in 0.7.0).

## 0.4.0 — 2026-11-26

- Optional "wheel pages in terminals" mode (replaced by Shift + wheel in 0.5.0).

## 0.3.2 — 2026-11-26

- Wheel is injected in whole vp steps; fractional remainders are kept.

## 0.3.1 — 2026-11-26

- Warning cleanup: crypto and preferences calls are guarded, `showToast` moved to the UIContext
  prompt action, shape dots replaced by plain boxes.

## 0.3.0 — 2026-11-26

- Light theme and a light/dark switch (remembered).
- Fixed 8-digit colours to ArkUI's `#AARRGGBB` order, so shadows and the modal scrim show up.

## 0.2.1 — 2026-11-26

- Right and middle buttons (and the side buttons) mapped correctly: TwinDesk sends the platform
  order (left, right, middle, back, forward), the injection API uses (left, middle, right, forward,
  back).
- Wheel injected in vp (one line = 40 vp, pixel deltas pass through) with a wheel speed setting.

## 0.2.0 — 2026-11-26

- New UI: status card with the main action, a pairing modal, responsive two-column layout, light and
  dark palettes.

## 0.1.0 — 2026-11-26

- First working session: WSS on 47800 with certificate pinning, SAS pairing, `hello`/`welcome`,
  ping/reconnect, pointer, buttons, keyboard, wheel, edge return.
