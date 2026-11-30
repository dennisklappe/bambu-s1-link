# Setup

Nothing here has been run with a real S1 scanner. Do the webcam test in [test-plan.md](test-plan.md) (part B)
before you trust the chain. Check [bambu-terms.md](bambu-terms.md) first.

Replace names like `home-pc` with your own Tailscale machine names.

## 1. Both machines: Tailscale

1. Install Tailscale on the home PC and the laptop and log in to the same tailnet.
2. Note the home PC's MagicDNS name (for example `home-pc`) or its 100.x.y.z address. This is `homeHost`.
3. Optional: set an ACL so only the laptop may reach the home PC on tcp 47321.
4. Check with `tailscale ping home-pc` from the laptop. It should say `direct`, not `relay`. See
   [troubleshooting.md](troubleshooting.md) if it is relayed.

## 2. Home PC (Windows)

### 2.1 usbip-win2 (the USB/IP client)

1. Install usbip-win2 from its GitHub releases (vadimgrn/usbip-win2), version 0.9.7 or later. The home service
   is written against the `usbip.exe` of 0.9.7 and 0.9.8 (read from its source, not run against it yet).
2. It installs a kernel driver. Its README says to create a restore point first, and that all USB 3.0 hubs
   restart during the install, so every USB device on the home PC drops out for a moment. Current releases
   have drivers signed through Microsoft; a release without that needs test signing mode. Read the usbip-win2
   README for the current instructions. This project does not change any of that.
3. Check that `C:\Program Files\USBip\usbip.exe` exists. If it is elsewhere, set `usbipPath` in the home config.

### 2.2 Sunshine

1. Install Sunshine, open its web UI (https://localhost:47990), create the admin user.
2. Leave it running as a service (`SunshineService`). The home service keeps it running (`keepSunshineRunning`).
3. Add or keep the `Desktop` application, which is what Moonlight starts by default (`moonlightApp`).

### 2.3 Scanner software

The home PC needs an Nvidia GPU: the scanner software supports only Nvidia graphics cards (see the [FAQ](faq.md)).
Install the Bambu Lab scanner software on the home PC, with its drivers, and sign in with your own account
(see [bambu-terms.md](bambu-terms.md)). The drivers must be installed before the device is attached, or Windows
will not know what the attached device is. Note the path of the program for `appPath`, and its process name for
`appProcessName`.

### 2.4 Install the home service

In an administrator PowerShell, in the checkout:

```
powershell -ExecutionPolicy Bypass -File src\home\Install-S1LinkHome.ps1
```

It creates `config\home.local.json` with a new random token, registers scheduled tasks for the service and the tray,
and adds a firewall rule for tcp 47321 from 100.64.0.0/10. Then edit the config:

- `appPath` (and `appArgs`, `appProcessName`): the scanner program.
- `scannerVidPid`: leave empty until you know it (step 3.5).
- `testMode`: `true` for the webcam test (opens the Windows Camera app instead of the scanner app).

Options:
- `-ApplyPowerSettings`: sets never-sleep on AC power, so the PC stays on Tailscale after a wake.
- `-Uninstall`: removes the tasks and the firewall rule.

See `config/home.example.json` for every key.

### 2.5 Power, wake and logon

- Wake-on-LAN: enable it in the BIOS/UEFI (names vary: "Wake on LAN", "Power on by PCI-E") and in the network
  adapter properties in Device Manager (Power Management: allow this device to wake the computer, and Advanced:
  Wake on Magic Packet). Use Ethernet. Wi-Fi wake is unreliable.
- Turn Fast Startup off (Control Panel, Power Options, "Choose what the power buttons do"). It breaks Wake-on-LAN
  from shutdown on many machines.
- Sleep (S3) is the easiest to wake. If the PC is on all the time, you do not need Wake-on-LAN, but it uses power.
- Auto logon: the service and Sunshine need a logged-in desktop to show the scanner app. After a wake from sleep
  you are still logged in. After a full reboot you are not, unless you set up auto logon (netplwiz or the Autologon
  tool from Sysinternals). The tradeoff: anyone with physical access to the PC gets your session. Weigh this for
  your house. Sleep instead of shutdown avoids the question.
- Note the MAC address of the Ethernet adapter (`getmac` or `ipconfig /all`). This is `wakeMac`.

## 3. Laptop (Windows)

1. Install Tailscale (see step 1).
2. Install usbipd-win (`winget install usbipd`). Its installer adds a firewall rule named `usbipd` that opens
   tcp 3240 to every local subnet; step 4 replaces that with a Tailscale-only rule.
3. Install Moonlight. Open it, add the home PC by its Tailscale name or IP, and pair: Moonlight shows a PIN, enter
   it in the Sunshine web UI (https://home-pc:47990, Pin tab).
4. Run the installer, in an administrator PowerShell:

   ```
   powershell -ExecutionPolicy Bypass -File src\laptop\Install-S1LinkLaptop.ps1
   ```

   It also locks down USB/IP, which has no login of its own: it adds the inbound rule "bambu-s1-link usbipd
   (Tailscale only)" (tcp 3240, only from 100.64.0.0/10, and only on the Tailscale adapter when one is found) and
   disables the broader usbipd rules the usbipd-win installer made. It prints what it disabled. Without administrator
   rights it warns and skips this. Undo with `-RestoreFirewall` (or `-Uninstall`, which also removes the shortcuts).
   Run it again after updating usbipd-win, which may add its rule back.

   It creates `config\laptop.local.json` and desktop shortcuts (`-NoShortcuts` skips them, `-ConfigPath` changes the config location). Put the token from the home PC into `token` (or
   a file named by `tokenFile`). Set `homeHost`, and the wake settings (step 5).
5. First run, to find the scanner's VID:PID:

   ```
   powershell -ExecutionPolicy Bypass -File src\laptop\S1Link-Laptop.ps1 -List
   ```

   It lists the USB devices usbipd can share, with bus id and VID:PID. Plug in the scanner, list again, and the new
   line is the scanner. Put its VID:PID (like `2bdf:0101`, the example value is a placeholder) in `scannerVidPid`
   on the laptop and on the home PC. With it empty, the launcher shows the list and asks.
6. Start the launcher from the desktop shortcut. Other parameters: `-VidPid`, `-BusId`, `-NoMoonlight`.

Sharing a device needs administrator rights (`usbipd bind`), so the launcher asks Windows for them at every
start. It stops sharing again on exit (`unbindOnExit`); a device that was already shared before the launcher
started is left shared.

## 4. Linux live USB (plan B)

Use this if the laptop cannot run Windows tools. Boot a live USB (Ubuntu or similar), get online, then:

1. Packages. Ubuntu names: `linux-tools-generic` (provides `usbip`) or `usbip`, `curl`, `python3`, plus Tailscale
   (https://tailscale.com/download) and Moonlight (Flatpak `com.moonlight_stream.Moonlight` or the distro package).
   The right `linux-tools` package depends on the running kernel.
2. `sudo tailscale up`, log in.
3. The launcher loads the `usbip-host` kernel module itself (`modprobe`) and needs root.
4. `cp config/laptop.example.conf config/laptop.local.conf` and fill in `TOKEN`, `HOME_HOST`, wake settings.
   For Flatpak Moonlight set `MOONLIGHT_CMD=flatpak run com.moonlight_stream.Moonlight`.
5. List devices: `sudo bash src/linux/s1link-laptop.sh -c config/laptop.local.conf --list`.
6. Run: `sudo bash src/linux/s1link-laptop.sh -c config/laptop.local.conf`. The launcher itself needs root for
   usbip, but Moonlight is started as your own user (`SUDO_USER`) with your `DISPLAY`, `WAYLAND_DISPLAY`,
   `XDG_RUNTIME_DIR` and `DBUS_SESSION_BUS_ADDRESS`, so it does not run as root.
7. Firewall: USB/IP has no login. While the device is shared, the launcher allows tcp 3240 only on loopback and
   `tailscale0` and drops it on other interfaces: an nft table `bambu_s1_link` (preferred), else an iptables chain
   `BAMBU_S1_LINK`. Both are removed when the launcher exits, unless the device is still shared then
   (`UNBIND_ON_EXIT=0`, or it was shared before the launcher started): `usbipd` keeps running, so the rules stay
   and the launcher says so. If neither nft nor iptables exists it warns loudly.

A live USB forgets everything on reboot. Keep the config and token on a second USB stick.
The Linux launcher is the most tested part of this project, but only against a mock home service.

## 5. Waking the home PC over the internet

A sleeping PC is not on Tailscale, so the signal cannot reach it. Magic packets are layer 2 and do not cross the
internet. Options (`wakeMethod`):

- `none`: the PC is always on. Nothing to wake.
- `broadcast`: the laptop sends the magic packet to `wakeBroadcast` on UDP `wakePort`. This works only when the
  laptop is on the same LAN as the home PC. Useful for the home webcam test, not for the real use.
- `ssh`: the laptop runs a command over ssh (`wakeSshHost`) on an always-on machine at home (a Raspberry Pi, a
  NAS, a router with Tailscale), which sends the packet on the home LAN. That machine must be on your tailnet
  and accept your ssh key. Default command is a small built-in one (the Linux launcher uses python3 on the ssh
  host); override with `wakeSshCommand` (`{mac}` is replaced by `wakeMac`, for example `wakeonlan {mac}`).
- Router feature: some routers can wake a device from their web page or API, or forward a UDP port to the broadcast
  address. This is router specific and usually weaker security. Not built in, but you can call it from
  `wakeSshCommand` on a machine that can reach it.

After sending the packet the launcher waits up to `wakeTimeoutSec` for the home PC to answer on the signal port.

## 6. The token

- The installer on the home PC creates it (32 random bytes, base64url, 43 characters). In PowerShell you can make
  one yourself: `Import-Module .\src\common\S1Link.psm1; New-S1Token`.
- Copy it to the laptop over a channel you trust (a password manager, not chat). It goes into `token` in the
  laptop config, or into a file next to the config named by `tokenFile` (the file holds only the token).
- Do not commit `*.local.json` or `*.local.conf`. To rotate: make a new token on the home PC, update the home
  config, restart the home task, update the laptop.
- Minimum length is 24 characters.

## 7. Where things live

- Config: `config\home.local.json`, `config\laptop.local.json` (Windows), `config/laptop.local.conf` (Linux).
- State, written for the tray: `%ProgramData%\bambu-s1-link\home-state.json` and `laptop-state.json` (override with
  `stateFile`). Falls back to `%LOCALAPPDATA%` if ProgramData is not set.
- Stop file: `%ProgramData%\bambu-s1-link\laptop.stop` (the tray's Disconnect creates it).
- Logs: `%ProgramData%\bambu-s1-link\home.log` and `laptop.log` by default, or the file named by `logFile` in the config.
- Linux launcher: state and stop file in a private directory (mode 700, owned by you, never a symlink):
  `/run/bambu-s1-link/` when run as root (the normal `sudo` run), else `${XDG_RUNTIME_DIR:-/tmp}/bambu-s1-link-<uid>/`.
  `S1_STATE_DIR` overrides it. The old `/tmp/bambu-s1-link/` is no longer used. A stop file there needs root, so
  stop the sudo run with Ctrl+C.

## 8. What it looks like

The Linux launcher during a session, and the tray icons (rendered from the program's own output with sample data,
see [images/README.md](images/README.md)):

![Launcher output: Tailscale check, scanner shared, home PC answers, scanner attached, live latency line](images/terminal.png)

![Tray icons: hover text per state, the laptop menu and the home PC status window](images/tray.png)
