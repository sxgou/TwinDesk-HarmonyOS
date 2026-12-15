# Tests

The session logic is plain TypeScript, so it can be built and exercised in Node with stand-ins for
the HarmonyOS kits (`@kit.*`) and for the native injection bridge (`libentry.so`). No device is
needed.

```sh
cd tools/tests
npm install
npm test
```

What runs:

| Script | Checks |
| --- | --- |
| `run-kvm.js` | the driven side: entry on each edge, moves, return-edge resistance, refusals, button order, wheel in vp, Shift + wheel paging, key up/down, displays in points |
| `run-client.js` | pairing against a fake TwinDesk host: commit/reveal, the six-digit code, `pair.ok`, `hello`/`welcome`, `kvm.displays`, `ping`/`pong`, a crossing, `bad_token`, certificate pinning |
| `run-layout.js` | the shortcut layout swap (US, German, French, Dvorak, Colemak), key-up pairing, reset, IME names |
| `run-discovery.js` | UDP beacon parsing, de-duplication, invites, staleness, copies |
| `run-clip.js` | clipboard policy, incoming/outgoing text, echo prevention, size limit, refused reads |
| `run-files.js` | file transfer: offer/accept/refuse, 64 KiB chunks, SHA-256 verify, lone and batched receive, `files.done` counts, pause/cancel, Downloads vs picked folder with cache staging, free names, 16 TiB limit, `rel` sanitising, history and send limits |
| `run-strings.js` | English/Chinese strings, argument filling, fallbacks |
| `run-store.js` | saved computers: migrating the old single host, keeping several hosts, switching the active one, forgetting one without touching the others, damaged/stale entries |
| `run-appearance.js` | the theme/language modes: Auto follows the system, an explicit choice wins, and the pre-0.9.8 `darkMode`/`language` keys migrate once |
| `verify-protocol.js` | the wire constants and pairing hashes, compared with TwinDesk's own `shared/protocol.js` when `TWINDESK_SRC` points at a checkout |

`run-tests.js` copies `entry/src/main/ets/core/*.ets` to `.work/`, compiles them with TypeScript into
`.work/js`, lays out the kit stubs in `.work/node_modules`, and runs the scripts there. `.work/` is
generated and ignored.

To cross-check against TwinDesk:

```sh
TWINDESK_SRC=~/src/TwinDesk npm test
```

The harness is deliberately outside the HAP: `tools/` is not packaged by hvigor.
