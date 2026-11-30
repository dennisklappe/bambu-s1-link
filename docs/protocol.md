# Signal protocol (v1)

The laptop tells the home PC what to do over a small HTTP API. It only ever travels inside Tailscale, which
already encrypts and authenticates the traffic between the two machines (WireGuard). The shared token is a second
lock: a device on your tailnet that does not know the token cannot attach anything.

Code: `src/common/S1Link.psm1` (`Invoke-S1Request` for the server, `Invoke-S1Signal` for the PowerShell client),
`src/linux/s1link-laptop.sh` (curl client). Tests: `tests/S1Link.Tests.ps1`.

## Transport

- Plain HTTP on `http://<home Tailscale IP>:47321/` (port: `listenPort`). With `listenAddress: auto` the home
  service binds only to its Tailscale IPv4 address, never to the LAN or the internet.
- Requests from an address outside Tailscale (100.64.0.0/10, fd7a:115c:a1e0::/48) get 403, loopback excepted
  (for tests). `allowNonTailscale: true` turns this off; only use it for a test on a LAN you trust.
- Every request carries `Authorization: Bearer <token>`. Wrong or missing token: 401 after a short delay. The
  token is compared in constant time (SHA-256 of both sides, then a byte-wise XOR). Source address and token are
  checked before the body is read. The clients never use a proxy.
- Bodies are JSON, at most 8 KB (413 above that). Responses are JSON with at least `ok`.

## Endpoints

| Method and path | Body | What it does |
|---|---|---|
| `GET /v1/ping` | none | Liveness and latency probe. Returns `ok`, `version`, `time`, `attached`. |
| `GET /v1/status` | none | Full status: `attached`, `busId`, `remoteHost`, `vidPid`, `attachedAt`, `lastSeen`, `lastError`, `scannerSeen`, `appRunning`, `sunshineRunning`. |
| `POST /v1/attach` | `{"busId": "1-2", "vidPid": "2bdf:0101"}` | Attaches USB/IP device `busId` from the machine that sent the request, then starts the scanner app (or the camera app in test mode). `vidPid` is optional and only used to check that the device showed up. Idempotent for the same device; a different device replaces the current one. |
| `POST /v1/detach` | none | Detaches the device. Fine to call when nothing is attached. |

There is no host field: the USB/IP server is always the source address of the request (the laptop's Tailscale
IP). That keeps the home PC from being told to connect to an arbitrary host.

Status codes: 200 done, 400 bad body, 401 token, 403 source address, 404 unknown route, 413 body too large,
500 detach failed, 502 attach failed (the body has `error` with the usbip output).

## Heartbeat and disconnect

Every authenticated request counts as a heartbeat. The laptop launcher sends `GET /v1/ping` every
`heartbeatSec` (10 s). When the home service hears nothing for `heartbeatTimeoutSec` (60 s) while a device is
attached, it detaches it on its own. So closing the laptop lid, losing the hotspot or killing the launcher all end
with a clean detach on the home side, at the latest a minute later.

## State files (for the tray)

Each side writes its state as JSON once a second (home) or once per heartbeat (laptop) to
`%ProgramData%\bambu-s1-link\home-state.json` or `laptop-state.json` (override with `stateFile`). The tray reads
it and treats a file older than 30 s as "not running".

- Home: `role`, `updated`, `listening`, `listenUrl`, `attached`, `busId`, `remoteHost`, `scannerSeen`,
  `appRunning`, `sunshineRunning`, `lastSeen`, `lastError`.
- Laptop: `role`, `updated`, `tailscaleUp`, `homeReachable`, `scannerBound`, `busId`, `vidPid`, `attached`,
  `scannerSeenRemote`, `latencyMs`, `moonlightRunning`, `lastError`.

The laptop launcher stops (detach, unbind, exit) when the file `laptop.stop` appears in the same folder; the tray's
"Disconnect" menu item creates it.
