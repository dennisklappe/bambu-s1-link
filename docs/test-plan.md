# Test plan

Honest status: part A runs automatically. Parts B to D have not been run yet. The scanner has not arrived.
Fill in part E as you go.

## A. Automated tests (`npm test`, `npm run typecheck`)

What they cover:
- Signal protocol: the real HTTP server on loopback with real requests: ping, status, attach, detach, status codes
  (400, 401, 403, 404, 413), heartbeat timeout detach. The usbip calls are mocked.
- The `usbip.exe` wrapper: a stand-in script (`tests/fakes/`) that prints what usbip-win2 prints (copied from its
  source) and behaves like its driver (device already gone, failed attach, a detach that fails once, a device the
  driver brings back). It is not usbip-win2 itself.
- Config validation: every checked setting gives a message that names the setting.
- The home service script writes the reason to `home.log` when it cannot start.
- Token: constant-time compare, bearer header parsing, config validation, token length.
- Helpers: bus id and VID:PID checks, Tailscale address check, MAC parsing, magic packet bytes, latency stats and
  verdict.
- Linux launcher: shell tests against the real PowerShell home server on loopback, with stub usbip commands.
- Lint: PSScriptAnalyzer (including Windows PowerShell 5.1 syntax compatibility), PowerShell syntax check,
  ShellCheck, and a check for characters the project does not use.

Run by hand, not in CI: `bash tests/vm/run-in-qemu.sh` (needs KVM and QEMU). It boots a throwaway Debian 13 VM
and runs `tests/vm/usbip-loopback.sh` in it as root: a real USB/IP round trip.
The Linux launcher shares an emulated USB tablet, the real home service (`S1Link-Home.ps1` under pwsh, with the
Linux `usbip` tool standing in for `usbip.exe`) attaches it over 127.0.0.1, the device enumerates a second time,
and both a clean exit and a hard kill of the launcher end with the device detached and unbound (the kill through the
heartbeat timeout). Last run 2026-11-30 on Debian 13, with the current detach code: 11 of 11 passed (with
nftables). This proves the shell launcher, the home service logic and the USB/IP flow on Linux; it says nothing
about usbip-win2, usbipd-win or the scanner.

Written but never run green: the Windows workflow (`.github/workflows/windows.yml`, started by hand). On a
Windows runner it runs the Pester tests under Windows PowerShell 5.1 and PowerShell 7, installs usbipd-win and
usbip-win2 and runs `tests/RealTools.Tests.ps1` against them (real commands, options, exit codes and output, the
firewall rule swap), and runs both installers twice and uninstalls them (`tests/windows/installer-smoke.ps1`). The
same can be done by hand on a spare Windows machine: `scripts\test.ps1` with `S1_REAL_TOOLS=1`, as administrator.
Expect the first run to find mistakes in these tests too.

What they do not cover: anything on real Windows (scheduled tasks, tray, firewall, usbip-win2, usbipd-win,
Moonlight, Wake-on-LAN on real hardware), the scanner, and real network conditions.

## B. Webcam end to end, at home, one LAN

Setup: both machines on the home LAN and in the tailnet. Any USB webcam on the laptop. Home config
`testMode: true` (opens the Windows Camera app). Laptop config `testMode: true`, `scannerVidPid` empty or the
webcam's.

| Step | Do | Expected |
|---|---|---|
| 1 | Home: run the installer, start the task | tray icon shows listening, no errors in the log |
| 2 | Laptop: `tailscale ping home-pc` | direct |
| 3 | Laptop: `S1Link-Laptop.ps1 -List` | the webcam is listed with bus id and VID:PID |
| 4 | Launcher with the webcam | binds the webcam, tray shows scanner seen |
| 5 | Check home status | `attached: true`, `scannerSeen: true` |
| 6 | Home PC | Windows Camera opens and shows the webcam image |
| 7 | Moonlight | opens and shows the home PC desktop with the camera image |
| 8 | Both trays | connected, latency under 10 ms |
| 9 | Tray Disconnect | home detaches, laptop unbinds, camera gone from the home PC |
| 10 | Start again, then pull the laptop network | home detaches after about 60 s |
| 11 | Home PC asleep, `wakeMethod broadcast` | it wakes, the launcher continues |
| 12 | Same, `wakeMethod ssh` from another network | it wakes (needs the always-on machine) |
| 13 | Wrong token | 401 in the log, nothing attached |

Checklist: all 13 steps done, notes written in part E.

## C. Hotspot test

Setup: laptop on a phone hotspot (the realistic worst case), home PC on its normal line.

1. Check `tailscale ping home-pc`. Note direct or relayed.
2. Run the hotspot test for 5 to 10 minutes: `src\laptop\Test-S1Link.ps1 -Minutes 10` (Windows, also `-IntervalMs`, `-OutDir`, writes into
   `results/` by default) or `bash src/linux/s1link-hotspot-test.sh -m 10` (Linux, options `-c`, `-m`, `-i`, `-o`). It pings the home service and records latency,
   drops and whether the path is direct or relayed (DERP).
3. Read the verdict:

| Verdict | Rule |
|---|---|
| GOOD | p95 at most 40 ms |
| OK | p95 at most 80 ms |
| POOR | p95 above 80 ms |
| FAIL | more than 2% drops, or 5 missed pings in a row |

These thresholds are rules of thumb, chosen before any scanner test. They may be wrong.

4. Then run the webcam test (part B steps 4 to 8) over the hotspot for 5 minutes. Watch frame rate in the Camera
   app, freezes, Moonlight smoothness, disconnects.
5. Repeat on another carrier or place if the first run is POOR or FAIL, and note direct versus DERP.

## D. Scanner test, when it arrives

Do in this order. Do not skip the baseline.
1. Baseline: scanner plugged straight into the home PC, scanner software, a normal scan of a known object. Record
   scan time and result. This is the reference for everything else.
2. Over LAN: scanner on the laptop, laptop and home PC on the same LAN, through the full chain. Same object.
3. Over the hotspot: same object, same scan settings.

Record for each: scan time, errors and their text, disconnects (and the heartbeat state), whether the app
saw the device at once, scan quality compared to the baseline, latency stats from the hotspot test, direct or relayed.

If the scanner software fails over LAN already, latency is not the only suspect: check drivers and usbip-win2 first
(troubleshooting.md).

## E. Results

| Date | Test | Network | Direct or DERP | p95 ms | Drops % | Result | Notes |
|---|---|---|---|---|---|---|---|
| | A automated | | | | | | |
| | B webcam LAN | LAN | | | | | |
| | C hotspot ping | hotspot | | | | | |
| | C webcam hotspot | hotspot | | | | | |
| | D baseline local | none | | | | | scan time: |
| | D scanner LAN | LAN | | | | | scan time: |
| | D scanner hotspot | hotspot | | | | | scan time: |

## Known limits

- The home PC must run Windows: the scanner software and usbip-win2 are Windows tools.
- usbip-win2 installs a kernel driver. Its README asks for a restore point first, and every USB device on the home
  PC drops out for a moment during the install. A release without Microsoft-signed drivers needs test signing mode.
- A sleeping or powered off home PC is not on Tailscale. Waking it from far away needs an always-on device at home,
  or a PC that never sleeps.
- One scanner, one laptop and one home PC per session.
- A relayed Tailscale connection (DERP) adds a lot of latency. Expect trouble unless the path is direct.
- After a full reboot the home PC needs auto logon, or the scanner software has no desktop to show on.
- macOS laptops are not supported yet: macOS has no built-in USB/IP server.
