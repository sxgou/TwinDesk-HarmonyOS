# Screenshots

Drop UI captures here and link them from the README. Nothing is included yet: the screens were
written without a device to run them on.

How to capture on the HarmonyOS PC:

1. Open TwinDesk and connect to the other computer (light and dark are separate shots).
2. Take a screenshot with the system shortcut (`Ctrl` + `Shift` + `S` on most HarmonyOS PCs) or with
   `hdc shell snapshot_display -f /data/local/tmp/twindesk.jpeg`
   followed by `hdc file recv /data/local/tmp/twindesk.jpeg`.
3. Save as `light.png`, `dark.png`, `pairing.png`, `settings.png` in this folder.

Useful shots: the connected status card, the pairing modal with the six digits, the settings cards
(injection, pointer, wheel), and the light theme.
