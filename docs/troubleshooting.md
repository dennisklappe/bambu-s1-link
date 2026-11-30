# Troubleshooting

Symptom, then fix. Most of these are guesses from how the tools behave, not from real runs: the project has not
been run on Windows hardware yet.

## Reading the logs

- Home service and laptop launcher print to their console and write to `%ProgramData%\bambu-s1-link\home.log` and `laptop.log` (or `logFile` from the config). Lines look like
  `2026-11-27 10:00:00 WARN message`.
- State: `%ProgramData%\bambu-s1-link\home-state.json` and `laptop-state.json`. Look at `lastError`.
- Run the service or launcher in a visible PowerShell window to see output live.
- The home log has a line for every attach, detach and new error, and `cannot start: ...` or `the service
  stopped: ...` when the scheduled task dies (a typo in the config is the usual reason; the message names the
  setting).
- Home status from the laptop (replace host and token):
  `curl.exe -H "Authorization: Bearer TOKEN" http://home-pc:47321/v1/status`
- Scheduled task result: Task Scheduler, the task's History, or `Get-ScheduledTaskInfo`.

## High latency, jerky screen, USB timeouts: Tailscale is relayed (DERP)

Check: `tailscale ping home-pc` on the laptop. `via DERP(...)` means relayed. `via 1.2.3.4:41641` means direct.
`tailscale status` also shows `direct` or `relay`.

- Wait 10 to 30 seconds and ping again: Tailscale often starts relayed and then finds a direct path.
- Direct paths need UDP. Some hotspots and hotel or office networks block UDP or use strict NAT. Try another
  network, or another phone or carrier.
- On the home router, enable UPnP or NAT-PMP, or forward UDP 41641 to the home PC.
- Run `tailscale netcheck` to see UDP support and NAT type.
- A relayed path usually adds tens of milliseconds. The hotspot test shows the effect (see test-plan.md).

## `usbipd bind` fails

- Run PowerShell as administrator. Binding needs it.
- Another program may hold the device (the scanner software on the laptop). Close it.
- `usbipd list` should show the device. If not, replug it, try another port, and use a data cable.
- Some devices cannot be shared (hubs, some composite devices). Try binding the specific bus id with `-BusId`.
- Check the usbipd-win documentation for its force option if the device is held by another driver.

## Attach fails with 502

The body has `error` with the usbip output.
- `Connection refused` or timeout: the laptop firewall blocks tcp 3240, or usbipd is not running (`Get-Service
  usbipd`). See the firewall section.
- `device not found` or `not bound`: the device was unplugged or unbound. Run the launcher again.
- A driver error: usbip-win2 is not installed properly (test-signing, Secure Boot). Read its README. Try
  `usbip.exe list -r <laptop tailscale ip>` by hand on the home PC. If that fails, the problem is not this project.
- Busy: the device is already attached elsewhere. Detach it first, or restart the home service.

## Device attached but the scanner app does not see it

- Device Manager on the home PC: is there an unknown device or one with a yellow mark? The scanner software must be
  installed with its drivers on the home PC, before attaching.
- Check the VID:PID in the status (`scannerSeen`). If it is false, Windows does not see the device yet. Wait a few
  seconds, or unplug and attach again.
- Start the scanner app after the device is attached. With `launchApp: true` the service does this. Check
  `appPath`, `appArgs` and `appProcessName`.
- Test with a webcam (`testMode`) to separate this from scanner specific problems.
- Some apps check for the device at start only. Restart the app.
- It may also be a latency problem in the app itself. This is the open question of the project.

## Moonlight cannot find the host

- Add the host manually by its Tailscale name or IP. Moonlight cannot auto discover over Tailscale.
- Check that Sunshine runs on the home PC (`SunshineService`) and that the Windows firewall allows it (Sunshine
  normally adds its own rules; ports 47984 to 48010).
- Pair again if Sunshine was reinstalled (PIN in the Sunshine web UI).
- Set `moonlightHost` if it differs from `homeHost`.
- Nobody is logged in on the home PC after a reboot: the desktop stream fails. See auto logon in setup.md.

## The home PC does not wake

- `wakeMethod: broadcast` only works on the home LAN. From elsewhere use `ssh`.
- Check the MAC address (`wakeMac`) and that Ethernet is used.
- BIOS Wake-on-LAN on, adapter wake on Magic Packet on, Fast Startup off (see setup.md 2.5).
- Test from a machine on the home LAN first, with a phone app or `wakeonlan`.
- For `ssh`: test the ssh command alone, and check the always-on machine is on the tailnet and has python3 or
  `wakeonlan`.
- Shutdown (S5) wake is flakier than sleep (S3). Use sleep.
- After the wake the PC needs time to start Tailscale: raise `wakeTimeoutSec`. Tailscale must run before logon
  (Tailscale "Run unattended" setting) or the PC only appears after someone logs in.

## 401 token

The token differs between laptop and home PC, has stray whitespace or a newline, or the home service was not
restarted after a change. Compare the first and last characters. Keep `tokenFile` free of extra text. The service
answers 401 after a short delay on purpose.

## 403 source not Tailscale

The request did not arrive from a Tailscale address (100.64.0.0/10). Use the Tailscale name or IP as `homeHost`,
not the LAN address. For a test on a trusted LAN only, `allowNonTailscale: true` in the home config turns the
check off. Turn it back off after.

## Firewall

- Laptop (Windows), tcp 3240: `Install-S1LinkLaptop.ps1` adds the rule "bambu-s1-link usbipd (Tailscale only)"
  (only 100.64.0.0/10) and disables usbipd-win's own broader rules, so USB/IP is not reachable from the LAN or
  hotspot. If the home PC cannot connect, check that this rule exists and is enabled, and that the Tailscale adapter
  is the one it is bound to. Test from the home PC: `Test-NetConnection <laptop tailscale ip> -Port 3240`.
  `Install-S1LinkLaptop.ps1 -RestoreFirewall` removes our rule and re-enables the disabled ones.
- Laptop (Linux), tcp 3240: while bound, the launcher allows it only on loopback and `tailscale0`. Look at
  `sudo nft list table inet bambu_s1_link` (or `sudo iptables -S BAMBU_S1_LINK`). A crashed launcher can leave the
  table behind, and a device that stays shared keeps it on purpose: `sudo nft delete table inet bambu_s1_link`
  (iptables: `sudo iptables -D INPUT -p tcp --dport 3240 -j BAMBU_S1_LINK`, then `-F` and `-X BAMBU_S1_LINK`,
  the same with `ip6tables`). Stop sharing first (`sudo usbip unbind -b <busid>`). If the log says NO FIREWALL
  RULES INSTALLED, install nftables or iptables.
- Home PC, tcp 47321: the installer adds a rule for 100.64.0.0/10. Test from the laptop:
  `Test-NetConnection home-pc -Port 47321`. If it fails, check the rule exists and that the service is running.
- Tailscale network profile: Windows may treat the Tailscale adapter as public. Rules limited to the private profile
  then do not apply.

## The usbipd-win firewall rule

The usbipd-win installer adds its own inbound rule named `usbipd`: tcp 3240 from every local subnet, on all
network profiles. On a hotspot or hotel network that is everyone on that network, and USB/IP has no login. The
laptop installer disables that rule and allows tcp 3240 from Tailscale only. An update or repair of usbipd-win
can bring the rule back: run the laptop installer again as administrator.

## Linux: Moonlight does not open, or runs as root

Run the launcher with `sudo bash src/linux/s1link-laptop.sh ...` from your normal desktop session (not from
`sudo -i` or ssh). It passes `DISPLAY`, `WAYLAND_DISPLAY`, `XDG_RUNTIME_DIR` and `DBUS_SESSION_BUS_ADDRESS` to
Moonlight, which then starts as `SUDO_USER`. Without a desktop session those are empty and Moonlight cannot show a
window. Where are the state files? `/run/bambu-s1-link/` for the sudo run (it used to be `/tmp/bambu-s1-link/`). The
launcher refuses to start if that directory is a symlink or belongs to another user: remove it and try again.

## The scanner detached and came back (or did not)

When the home PC drops the device (heartbeat watchdog after a long hotspot loss, home PC reboot), the launcher
sees `attached: false` in `/v1/status` and posts `/v1/attach` again, waiting 5, 10, 20, 40 and at most 60 seconds
between failed tries. The log says `Attaching again`. If it keeps failing the reason is in the log and `lastError`
(the same causes as "Attach fails with 502").

## The scanner comes back on the home PC by itself

usbip-win2 reconnects on its own. When the connection to the laptop drops, its driver unplugs the device and
tries to attach it again (first after 30 seconds, then with growing pauses, for about two hours). The same
happens after an attach that could not connect. A short hotspot dip therefore heals without the launcher doing
anything. When the home service detaches (on request or through the heartbeat timeout) it also cancels those
attempts, and keeps checking for 90 seconds that the device stays away (the log then says `attached ... again by
itself: detaching it`). To cancel them by hand on the home PC: `usbip.exe attach --stop-all`, and `usbip.exe port`
shows what is attached now.

## Heartbeat timeout: the scanner detaches after about a minute

The home service detaches when it hears nothing for `heartbeatTimeoutSec` (60 s). Causes: laptop asleep, hotspot
dropped, launcher closed, or a network path that loses many packets. Check the home log for the timeout line and
the laptop log for failed pings. If the network is the cause, run the hotspot test. Raising
`heartbeatTimeoutSec` hides short outages but also delays cleanup.
