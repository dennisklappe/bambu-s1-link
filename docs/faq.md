# FAQ

**Can I use a Bambu Lab scanner without an Nvidia GPU on site?**
Yes. The laptop next to the scanner needs no GPU: it forwards USB and shows a video stream. The scanner software
runs on your PC at home, so that PC must meet the software's requirements.

**Which GPU do I need?**
bambu-s1-link itself needs none. The scanner software needs an Nvidia GPU: Bambu Scan for Windows currently supports
only Nvidia graphics cards, at least an RTX 2060 with 6 GB VRAM (RTX 3060 with more than 8 GB recommended), driver
572.16 or later.[^1] AMD and Intel GPUs are not supported by the scanner software. Sunshine, which streams the screen,
could encode on those too, but that does not help the scanner software.

**Can I scan without a gaming laptop?**
Yes. Any laptop that runs Tailscale and Moonlight smoothly will do, including a thin and light one.

**Does it work on a MacBook or a Linux laptop?**
Linux, yes: `src/linux/s1link-laptop.sh`, also from a live USB stick. macOS is planned: Moonlight and Tailscale run
on a Mac, but macOS has no built-in USB/IP server yet.

**Is this USB over the internet?**
Yes, USB over IP (USB/IP), but only inside your private Tailscale network. See [SECURITY.md](../SECURITY.md).

**Can I use it while travelling, in a hotel or at a workshop?**
Yes, wherever the laptop has internet. A direct Tailscale connection and a stable line work best. Measure yours with
the hotspot test in the [test plan](test-plan.md).

**Does it work with other 3D scanners or USB devices?**
In theory any USB device that works with usbipd-win and usbip-win2. Set its VID:PID in the config. Whether a
scanner's software accepts a forwarded device is something to try with a webcam test first.

**Why not plain remote desktop?**
Remote desktop moves the screen, not the USB device. This project moves the USB device home and the screen back to
you.

**Is this allowed by the scanner software's terms?**
Check yourself. This project does not modify or ship any vendor software, but terms may limit remote use. See
[the note on software terms](bambu-terms.md).

[^1]: Bambu Lab, [Computer Configuration Guide](https://wiki.bambulab.com/en/software/bambu-scan/troubleshooting/pc-configuration) (checked 2026-11-30). Requirements may change between releases.
