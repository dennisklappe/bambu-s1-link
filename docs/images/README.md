# Images

The README images. All are drawn by code, no photos and no vendor logos.

| File | What | Source |
|---|---|---|
| `banner.png`, `social-preview.png` | README banner and the GitHub social preview (1280x640) | `banner.svg` |
| `flow.png` | the five steps of a session | `flow.svg` |
| `architecture.png` | components, ports and links | `architecture.svg` |
| `terminal.png` | output of the Linux launcher | `terminal.svg`, `src/data/launcher-run.txt` |
| `tray.png` | tray tooltip, menu and status window | `tray.svg`, `src/data/tray.json` |

## Rendered from mock data

`terminal.png` and `tray.png` show the program's own output, but from a mock run, not from a real scanner session:

- `src/capture-launcher.sh` runs the real Linux launcher against the real home signal server (the PowerShell
  module) on one Linux machine, with stand-in `usbip` and `tailscale` commands. Its output is
  `src/data/launcher-run.txt`, so the latency is loopback latency.
- The tray texts in `src/data/tray.json` come from the real tray functions (`Get-S1TrayStatus`,
  `Format-S1StatusText`), run by `src/tray-data.ps1` on the state of that run plus two sample states (not attached,
  home PC unreachable). The icons, menu, window and taskbar around them are drawn.

Real screenshots and photos from the webcam and scanner tests (docs/test-plan.md) will replace these.

## Regenerate

```sh
bash docs/images/src/capture-launcher.sh         # optional: new launcher output and states
pwsh -File docs/images/src/tray-data.ps1         # optional: new tray texts
python3 docs/images/src/make_images.py          # writes the SVG files
CHROME=/path/to/chromium docs/images/src/render.sh   # SVG to PNG at 2x, needs the Archivo and JetBrains Mono fonts
magick docs/images/banner.png -background '#16232B' -flatten -resize 1280x640 docs/images/social-preview.png
```
