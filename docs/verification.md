# What has been verified, and how

This project was written without a HarmonyOS device or a working `hvigor` in the author's
environment. Everything that could be checked without one was; this file records what and how, so
the next person knows where to start.

## Built and run

- A signed HAP was built with hvigor (SDK 6.0) and installed on a HarmonyOS PC (HAD-W32).
- The page launches; the Appearance card switches English/简体中文 live (including steps, notes,
  theme buttons and chips) and remembers it; the layout selector renders; the clipboard switch and
  Paste security button render; the Files section renders with its sender, history and destination
  controls; the injection dialog is requested on launch and the card follows the grant.
- End-to-end input and file transfer with another computer (the TLS session, a crossing,
  clipboard, `file.*`) still depend on another computer running TwinDesk and were not re-run here.

## Compiler checks

- **Native library.** `napi_init.cpp` compiles cleanly (no errors, only unused-parameter warnings)
  against the API 26 native SDK:

  ```sh
  SDK=$HOME/.harmonybrew/Cellar/ohos-sdk-native/26.0.0.38
  $SDK/llvm/bin/clang++ -std=c++17 -fPIC -shared -O2 -Wall -Wextra \
    --target=aarch64-linux-ohos --sysroot=$SDK/sysroot -I$SDK/sysroot/usr/include \
    -o /tmp/libentry.so entry/src/main/cpp/napi_init.cpp \
    -L$SDK/sysroot/usr/lib/aarch64-linux-ohos -lace_napi.z -lohinput -lhilog_ndk.z
  ```

- **Non-UI ArkTS modules.** `Protocol`, `WsTransport`, `Store`, `Log`, `Inject`, `KvmDriven`,
  `TwinDeskClient`, `KeyLayout`, `Discovery`, `Clipboard`, `Files`, `Appearance` and `Strings` are
  plain TypeScript apart from their imports and pass `tsc --strict` when the `@kit.*` modules are
  replaced by declaration stubs. `Files` keeps the `@Observed` decorator; the test harness supplies
  the identity shim. The ArkUI page (`Index.ets`) cannot be checked that way.
- **Config files.** Every `.json5`/`.json` manifest parses.

## Behaviour checks (Node, against the real code)

Run them with `cd tools/tests && npm install && npm test` (see `tools/tests/README.md`). The core
modules are compiled to CommonJS and driven by simulations, using a stub injection bridge and a
fake TwinDesk host.

**`KvmDriven`** — entry on each side with an offset; moves accumulate in display units; the return
edge fires `kvm.home` only after the resistance; nothing is injected while home; `kvm.take` is
refused when *Accept input* is off or injection consent is missing; a repeated route is ignored and
a newer one re-places the pointer; keys and buttons are released on every transition; `k.wh`
conversion (line → 40 vp, pixel pass-through, the speed multiplier and the flip); the wire button
order (right/middle and back/forward swapped to the injection API's order); `kvm.displays` is
reported in points.

**`TwinDeskClient`** — `pair.start` carries version 1, `os: "linux"` and a commit that matches the
revealed nonce; the six digits equal `P.sasCode` from TwinDesk's own `shared/protocol.js` for the
same fingerprint and nonces; `pair.confirm`, `pair.ok`, `hello`, `welcome`, `kvm.displays`,
`ping`/`pong` and `kvm.take`/`kvm.accept` all behave; a `bad_token` error forgets the pairing; a
changed certificate stops a later connection before the token is sent, and the pinned one connects.

**Protocol constants** — every message type string, the protocol version, the port and the SAS
label were compared against `shared/protocol.js`; the SHA-256/commit/SAS and the RFC 6455
`Sec-WebSocket-Accept` computation were cross-checked against Node's `crypto`.

**`KeyLayout`** — Ctrl/Cmd + a letter is moved to the local layout's key for that letter on US,
German, French, Dvorak and Colemak layouts; the key-up follows the moved key; Shift alone does not
move keys; reset forgets held keys. **`DiscoveryBook`** — beacon parsing, address/port/name/fingerprint
updates, self/probe/broken datagrams ignored, invites first, ten-second staleness, copies.
**`ClipboardSync`** — policy on welcome, incoming text applied through the pasteboard stub, echo
prevention both ways, 256 KB limit, refused reads, pictures ignored.

**`Files`** — an offer is accepted or refused (user answer, missing destination, over 16 TiB);
outgoing chunks carry the file's bytes and an accurate digest; incoming chunks are counted, hashed
and verified, and a wrong size or SHA-256 is an error, not a kept file; a lone file lands in
Downloads/TwinDesk with a free name; a picked folder receives through cache staging and the temp is
removed; a batch from the other computer recreates its folders, sanitises `rel`, and answers
`files.done` exactly once with the right `ok`/`files` counts; `pause` ends a batch without `files.done`; cancel and disconnect
clean up partials; the send and history limits apply. The CoreFileKit stub reproduces the real
`isDirectory()` method, offset semantics and the async `copy()`.

**`Strings`** — English and Chinese tables, argument filling, unknown language/key fallbacks.

## Not verified

- The continuous background task (`multiDeviceConnection`): whether the system grants it to this app
  on a real PC, and whether the process then keeps its timers and the injection grant.
- The `TLSSocket` handshake against a real TwinDesk host (in particular
  `skipRemoteValidation`, `getRemoteCertificate` returning DER, and `message` delivery).
- Injection on a real 2in1: the coordinate space (display units, no `densityPixels` scaling),
  `[1, w-1]` clamping, the wheel `AXIS_BEGIN/UPDATE/END` sequence and the drag behaviour.
- The ArkUI layout, the agreement dialog and the Paste security button.
- UDP discovery against a real TwinDesk host (binding 47801, broadcast, beacons).
- Switching a real input method: only the other computer's language is shown.
- File transfer against a real TwinDesk host: `file.offer`/`accept`/`chunk`/`end`/`done` and
  `files.done`, the exact chunk pacing, and how the other computer names and saves a received batch.
  Only the simulated peer has been exercised.
- The Downloads permission and picked-folder URI persistence on a real profile; the cache-staging
  copy into a picked folder.

## A pitfall confirmed from the netstack source

`TLSSocket.on()` before `bind()` does nothing: `Monitor::On` looks the socket up in the event
manager's data, which only `bind()` fills in (`ExecBind` calls `manager->SetData(...)`), and returns
early when it is missing. The symptom is an established TLS connection, a request that is written
successfully, and then a timeout waiting for the upgrade response, because no listener exists to
receive it. The client therefore binds, subscribes and only then connects. This was found by reading
`communication_netstack` (`frameworks/js/napi/tls/src/monitor.cpp` and `tlssocket_exec.cpp`).

If something misbehaves, `hdc hilog | grep TwinDesk` is the first place to look: the client still
logs connections, pairing, refusals and injection failures there (the on-screen log panel was
removed for the release UI).
The two likeliest adjustments are the wheel's horizontal sign (see **Invert scrolling**) and the
pointer speed.
