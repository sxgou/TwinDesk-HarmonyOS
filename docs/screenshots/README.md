# Screenshots

UI captures of TwinDesk on a HarmonyOS PC. The device name, addresses and history entries are
illustrative.

| File | Screen |
| --- | --- |
| `overview.jpg` | Overview: connected status, file transfer and clipboard cards |
| `connect.jpg` | Connection: local address, pair by address, nearby discovery, saved computer |
| `files.jpg` | Files: send/receive settings and transfer history |
| `input.jpg` | Mouse & keyboard: pointer, wheel and keyboard layout |
| `general.jpg` | General: appearance, local name, history and about |

## How to capture

1. Open TwinDesk and connect to the other computer.
2. Take a screenshot with the system shortcut (`Ctrl` + `Shift` + `S` on most HarmonyOS PCs) or
   with `hdc shell snapshot_display -f /data/local/tmp/twindesk.jpeg` followed by
   `hdc file recv /data/local/tmp/twindesk.jpeg`.
3. Save the image in this folder and reference it from the root README.
