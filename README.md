<p align="center">
  <img src="docs/images/banner.png" alt="bambu-s1-link: scan anywhere, the scanning runs on your PC at home" width="100%">
</p>

<h1 align="center">bambu-s1-link</h1>

<p align="center">
  Use a USB 3D scanner on any laptop, anywhere, while the scanner software runs on your PC at home.
</p>

<p align="center">
  <em>Unofficial, not affiliated with Bambu Lab.</em>
</p>

<p align="center">
  <a href="https://github.com/dennisklappe/bambu-s1-link/actions/workflows/ci.yml"><img alt="CI" src="https://img.shields.io/github/actions/workflow/status/dennisklappe/bambu-s1-link/ci.yml?branch=main&label=CI&style=flat-square"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-2f81f7?style=flat-square"></a>
  <img alt="Laptop: Windows or Linux" src="https://img.shields.io/badge/laptop-Windows%20%7C%20Linux-5cc8e0?style=flat-square">
  <img alt="Home PC: Windows" src="https://img.shields.io/badge/home%20PC-Windows-5cc8e0?style=flat-square">
  <img alt="USB/IP over Tailscale" src="https://img.shields.io/badge/USB%2FIP-over%20Tailscale-f4b740?style=flat-square">
</p>

- **No powerful GPU on site.** The laptop only forwards the scanner; the scanning runs at home.
- **Scan where the object is.** Workshop, client, hotel room: any thin laptop with internet.
- **Private.** Everything stays inside your own Tailscale network.

<p align="center">
  <img src="docs/images/flow.png" alt="Five steps: plug in, start, the home PC attaches the scanner, scan on the streamed screen, scans are saved on the home PC" width="100%">
</p>

## Quick start

```powershell
# Home PC, administrator PowerShell: prints a token
powershell -ExecutionPolicy Bypass -File src\home\Install-S1LinkHome.ps1
# Laptop: asks for the home PC name and the token, adds the "S1 Link" shortcut
powershell -ExecutionPolicy Bypass -File src\laptop\Install-S1LinkLaptop.ps1
```

Needs Tailscale, Sunshine and usbip-win2 at home, and Tailscale, usbipd-win and Moonlight on the laptop. Every
step: [setup guide](docs/setup.md).

## Platforms

| Machine | Support |
|---|---|
| Laptop, Windows 10 or 11 | Supported |
| Laptop, Linux | Supported, also from a live USB |
| Laptop, macOS | Planned |
| Home PC | A Windows PC with an Nvidia GPU that runs the scanner software |

## FAQ

**Can I use a Bambu Lab scanner without an Nvidia GPU on site?**
Yes, that is the point: the laptop needs no GPU. The scanner software runs on your PC at home.

**Which GPU do I need at home?**
An Nvidia GPU. Bambu Scan for Windows currently supports only Nvidia graphics cards: at least an RTX 2060 with 6 GB VRAM (RTX 3060 with more than 8 GB recommended), driver 572.16 or later.[^1] AMD and Intel GPUs are not supported by the scanner software, even though Sunshine itself can stream with them.

**Does it work with other USB scanners?**
In theory any device that works over USB/IP. Try it with a webcam first.

**Is USB over the internet safe?**
It only runs inside Tailscale, never openly on the internet. See [SECURITY.md](SECURITY.md).

More questions: [docs/faq.md](docs/faq.md).

## Docs

- [Setup guide](docs/setup.md) and [troubleshooting](docs/troubleshooting.md)
- [How it works](docs/architecture.md) and [signal protocol](docs/protocol.md)
- [Test plan and known limits](docs/test-plan.md)
- [Software terms](docs/bambu-terms.md), [security](SECURITY.md), [contributing](CONTRIBUTING.md)

## License

[MIT](LICENSE). Bambu Lab is a trademark of its owner, used only to name the device. Not affiliated with,
endorsed by or supported by Bambu Lab.

[^1]: Bambu Lab, [Computer Configuration Guide](https://wiki.bambulab.com/en/software/bambu-scan/troubleshooting/pc-configuration) (checked 2026-11-30). Requirements may change between releases.
