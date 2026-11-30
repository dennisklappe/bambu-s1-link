# Architecture

![Architecture: the scanner on the laptop is shared over USB/IP through Tailscale to the home PC, which streams its screen back](images/architecture.png)

Built on open source tools: [USB/IP](https://docs.kernel.org/usb/usbip_protocol.html)
([usbipd-win](https://github.com/dorssel/usbipd-win) on the laptop, [usbip-win2](https://github.com/vadimgrn/usbip-win2)
on the home PC), [Sunshine](https://github.com/LizardByte/Sunshine), [Moonlight](https://moonlight-stream.org) and
[Tailscale](https://tailscale.com). This repo adds the launcher, the home service and the tray icons.

## Components

Laptop (on site, next to the scanner):
- usbipd-win (Windows) or the kernel `usbip` (Linux): shares the USB device on tcp 3240.
- Launcher (`src/laptop/S1Link-Laptop.ps1`, or `src/linux/s1link-laptop.sh`): checks Tailscale, binds the
  scanner, wakes the home PC, signals the home PC, sends heartbeats, starts Moonlight, cleans up on exit.
- Tray (`src/tray/S1Link-Tray.ps1 -Role Laptop`): reads the state file and shows connected, scanner seen, latency.
- Moonlight: shows the home PC screen.

Home PC:
- usbip-win2 client (`usbip.exe`): attaches the shared device as a local USB device.
- Home service (`src/home/S1Link-Home.ps1`, scheduled task): HTTP signal endpoint, attach and detach, starts the
  scanner app (or the Windows Camera app in test mode), keeps Sunshine running, heartbeat watchdog.
- Tray (`src/tray/S1Link-Tray.ps1 -Role Home`).
- Sunshine: streams the screen to Moonlight.
- Scanner software, installed with its drivers.

Shared code: `src/common/S1Link.psm1` (config, token check, protocol, Wake-on-LAN, state file, latency stats).

## Ports

| Port | Protocol | Where | Purpose |
|---|---|---|---|
| 3240 | TCP | laptop | USB/IP server |
| 47321 | TCP | home PC | signal endpoint (`listenPort`) |
| 47984-48010 | TCP and UDP | home PC | Sunshine (stream and control) |

All of these are used only through Tailscale addresses. No port is opened to the internet.

## Data flow

- USB: scanner, laptop usbipd, Tailscale, home usbip-win2, virtual USB device on the home PC.
- Control: laptop launcher, HTTP with bearer token over Tailscale, home service.
- Screen and input: Sunshine on the home PC, Moonlight on the laptop, over Tailscale.

## Session

1. The launcher checks that Tailscale is up and finds the scanner (config VID:PID, or you pick from a list).
2. It binds the device in usbipd (or `usbip bind` on Linux).
3. It checks the home PC with `GET /v1/ping`. If there is no answer it sends Wake-on-LAN and waits up to
   `wakeTimeoutSec`, because a sleeping PC is not on Tailscale.
4. It sends `POST /v1/attach` with the bus id. The home service attaches the device from the request's source
   address and starts the scanner app.
5. It starts Moonlight. You work on the home PC.
6. It sends `GET /v1/ping` every `heartbeatSec`. Both sides write a state file for the tray.
7. On exit (or the tray's Disconnect) it sends `POST /v1/detach`, unbinds the device and stops.

## Failure handling

- Heartbeat timeout: if the home service hears nothing for `heartbeatTimeoutSec` while a device is attached, it
  detaches. A closed lid, a lost hotspot or a killed launcher all end this way.
- The launcher unbinds the device on exit (`unbindOnExit`), also after errors.
- If attach fails, the service answers 502 with the usbip output, and the launcher reports it.
- usbip-win2 retries a lost or failed connection on its own (in the driver, for about two hours). The home
  service looks the device up in `usbip port` before every detach, treats a device that is already gone as
  detached, and cancels the driver's retries (`usbip attach ... --stop`) after a detach or a failed attach.
  For 90 seconds after that it looks every 10 seconds whether the driver brought the device back anyway, and
  detaches it again if so.
- Stale state files (older than 30 s) show as "not running" in the tray.

## Security model

- Only reachable through Tailscale. The home service binds only to its Tailscale IPv4 address (`listenAddress:
  auto`). The firewall rule allows tcp 47321 from 100.64.0.0/10 only.
- Requests from outside Tailscale get 403. A wrong token gets 401, compared in constant time.
- The token is a second lock for devices on the tailnet that should not attach anything. Use Tailscale ACLs to
  limit which devices may reach the home PC.
- There is no host field in the attach request: the USB/IP server is always the sender, so the home PC cannot be
  told to connect somewhere else.
- The token is a secret. Keep it out of git. Plain HTTP is acceptable only because Tailscale encrypts the link.

Details: [protocol.md](protocol.md).
