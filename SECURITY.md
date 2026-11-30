# Security

## The model in one paragraph

USB/IP has no authentication and no encryption of its own. Anyone who can reach tcp 3240 on the laptop while the
scanner is shared can attach it. This project is therefore built to be used **only over Tailscale**: Tailscale
(WireGuard) encrypts and authenticates the link between the two machines, and the firewall rules this project adds
block USB/IP and the signal port everywhere else. Never forward these ports to the internet and never use this on
a network you do not control without Tailscale.

## What the project does to protect you

- Laptop (Windows): the installer adds a firewall rule that allows tcp 3240 only from 100.64.0.0/10 (Tailscale) and
  disables the broader rules the usbipd-win installer creates.
- Laptop (Linux): while the device is shared, an nft table (or iptables chain) allows tcp 3240 only on loopback
  and `tailscale0`, and removes itself on exit (it stays while the device is still shared).
- Home PC: the service binds only to its Tailscale address, answers 403 to any source outside Tailscale, and needs
  a bearer token (compared in constant time). The firewall rule allows tcp 47321 from 100.64.0.0/10 only.
- The attach request has no host field: the home PC only ever connects back to the machine that sent the request.

## What you should do

- Use Tailscale ACLs so only your laptop can reach the home PC (tcp 47321) and only the home PC can reach the
  laptop (tcp 3240).
- Keep the token secret. Do not commit `*.local.json` or `*.local.conf`. Rotate it if it leaked
  ([docs/setup.md](docs/setup.md#6-the-token)).
- Run the laptop installer again after updating usbipd-win, which may add its own firewall rule back.
- Think about auto logon on the home PC: it gives anyone with physical access your session.

Details: [docs/architecture.md](docs/architecture.md#security-model).

## Reporting a vulnerability

Please do not open a public issue. Use GitHub's private reporting instead:
[Report a vulnerability](https://github.com/dennisklappe/bambu-s1-link/security/advisories/new). Include what you
found, how to reproduce it and what an attacker could do.

Only the latest version on `main` is supported.
