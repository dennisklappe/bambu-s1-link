#!/usr/bin/env python3
"""Writes the README images as SVG into docs/images/. Render them to PNG with docs/images/src/render.sh.

The terminal and tray images use real output: docs/images/src/data/*.txt and *.json were captured from a run of
the Linux launcher against the real home signal server with stub usbip and tailscale tools (see
docs/images/README.md). Everything else is drawn here. Usage: python3 docs/images/src/make_images.py
"""
import json
import math
import os
from xml.sax.saxutils import escape

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.dirname(HERE)
DATA = os.path.join(HERE, "data")

# Palette: ink background, two signal colours (scan light and data), quiet text.
INK = "#16232B"
PANEL = "#1F313B"
LINE = "#35515F"
TEXT = "#ECF2F4"
MUTED = "#93A9B4"
CYAN = "#5CC8E0"
AMBER = "#F4B740"
SANS = "Archivo, 'Segoe UI', Helvetica, Arial, sans-serif"
MONO = "'JetBrains Mono', 'Cascadia Mono', Consolas, monospace"


def svg(w, h, body, title):
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="0 0 {w} {h}" role="img" '
        f'aria-label="{escape(title)}"><title>{escape(title)}</title>{body}</svg>\n'
    )


def text(x, y, s, size=14, fill=TEXT, weight=500, anchor="start", family=SANS, extra=""):
    return (
        f'<text x="{x:.1f}" y="{y:.1f}" font-family="{family}" font-size="{size}" font-weight="{weight}" '
        f'fill="{fill}" text-anchor="{anchor}" {extra}>{escape(s)}</text>'
    )


# ---------------------------------------------------------------------------------------------------------------
# A vase as a surface of revolution: point cloud on the scanner side, wireframe mesh on the screen.

PROFILE = [(0.0, 0.50), (0.12, 0.70), (0.32, 0.92), (0.52, 0.84), (0.70, 0.52), (0.84, 0.36), (0.94, 0.40), (1.0, 0.48)]


def radius(t):
    for (t0, r0), (t1, r1) in zip(PROFILE, PROFILE[1:]):
        if t0 <= t <= t1:
            u = (t - t0) / (t1 - t0)
            u = u * u * (3 - 2 * u)
            return r0 + (r1 - r0) * u
    return PROFILE[-1][1]


def project(t, a, cx, cy, h, w, tilt):
    r = radius(t) * w
    x, z = r * math.cos(a), r * math.sin(a)
    y = (0.5 - t) * h
    return cx + x, cy + y + z * math.sin(tilt), z


def point_cloud(cx, cy, h, w, rows=30, per_row=44, tilt=0.30):
    out = []
    for i in range(rows + 1):
        t = i / rows
        n = max(12, int(per_row * radius(t)))
        for j in range(n):
            a = 2 * math.pi * (j + (i % 2) * 0.5) / n
            x, y, z = project(t, a, cx, cy, h, w, tilt)
            front = z > 0
            op = 0.35 + 0.6 * (z / (radius(t) * w)) if front else 0.16
            r = 2.1 if front else 1.4
            out.append((z, f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r}" fill="{CYAN}" opacity="{op:.2f}"/>'))
    out.sort(key=lambda p: p[0])
    return "".join(s for _, s in out)


def scan_lines(cx, cy, h, w, ts, tilt=0.30):
    """Structured light: bright lines that follow the front of the surface."""
    out = []
    for t in ts:
        pts = [project(t, a, cx, cy, h, w, tilt) for a in [math.pi * k / 40 for k in range(41)]]
        d = " ".join(f"{x:.1f},{y:.1f}" for x, y, _ in pts)
        out.append(f'<polyline points="{d}" fill="none" stroke="#DDF6FC" stroke-width="2.2" stroke-linecap="round" opacity="0.9"/>')
    return "".join(out)


def mesh(cx, cy, h, w, tilt=0.30, stroke=TEXT):
    out = []
    for i in range(0, 13):
        t = i / 12
        front = [project(t, math.pi * k / 30, cx, cy, h, w, tilt) for k in range(31)]
        back = [project(t, math.pi + math.pi * k / 30, cx, cy, h, w, tilt) for k in range(31)]
        out.append(f'<polyline points="{" ".join(f"{x:.1f},{y:.1f}" for x, y, _ in back)}" fill="none" stroke="{stroke}" stroke-width="1" opacity="0.18"/>')
        out.append(f'<polyline points="{" ".join(f"{x:.1f},{y:.1f}" for x, y, _ in front)}" fill="none" stroke="{stroke}" stroke-width="1.2" opacity="0.75"/>')
    for k in range(14):
        a = math.pi * (k + 0.5) / 14
        pts = [project(i / 40, a, cx, cy, h, w, tilt) for i in range(41)]
        out.append(f'<polyline points="{" ".join(f"{x:.1f},{y:.1f}" for x, y, _ in pts)}" fill="none" stroke="{stroke}" stroke-width="1.1" opacity="0.6"/>')
    return "".join(out)


def handheld_scanner(x, y, angle, scale=1.0):
    """A generic handheld scanner: a slab with a light window and two cameras, and a grip. Not any real product."""
    return (
        f'<g transform="translate({x} {y}) rotate({angle}) scale({scale})">'
        f'<rect x="-14" y="38" width="28" height="78" rx="12" fill="{PANEL}" stroke="{LINE}" stroke-width="2"/>'
        f'<rect x="-62" y="-26" width="124" height="66" rx="16" fill="{PANEL}" stroke="{MUTED}" stroke-width="2"/>'
        f'<circle cx="-36" cy="7" r="11" fill="{INK}" stroke="{MUTED}" stroke-width="2"/>'
        f'<circle cx="36" cy="7" r="11" fill="{INK}" stroke="{MUTED}" stroke-width="2"/>'
        f'<rect x="-14" y="-4" width="28" height="22" rx="4" fill="{CYAN}" opacity="0.9"/>'
        f'</g>'
    )


def monitor(x, y, w, h, inner):
    return (
        f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="14" fill="{PANEL}" stroke="{MUTED}" stroke-width="2"/>'
        f'<rect x="{x + 12}" y="{y + 12}" width="{w - 24}" height="{h - 24}" rx="6" fill="{INK}"/>'
        f'{inner}'
        f'<path d="M{x + w / 2 - 16} {y + h} L{x + w / 2 - 24} {y + h + 34} L{x + w / 2 + 24} {y + h + 34} L{x + w / 2 + 16} {y + h} Z" fill="{PANEL}" stroke="{MUTED}" stroke-width="2"/>'
        f'<rect x="{x + w / 2 - 70}" y="{y + h + 32}" width="140" height="10" rx="5" fill="{PANEL}" stroke="{MUTED}" stroke-width="2"/>'
    )


def packets_along(p0, c1, c2, p3, n, size=10):
    out = []
    for i in range(n):
        t = (i + 0.5) / n
        mt = 1 - t
        x = mt ** 3 * p0[0] + 3 * mt * mt * t * c1[0] + 3 * mt * t * t * c2[0] + t ** 3 * p3[0]
        y = mt ** 3 * p0[1] + 3 * mt * mt * t * c1[1] + 3 * mt * t * t * c2[1] + t ** 3 * p3[1]
        op = 0.45 + 0.55 * math.sin(math.pi * t)
        out.append(f'<rect x="{x - size / 2:.1f}" y="{y - size / 2:.1f}" width="{size}" height="{size}" rx="2.5" fill="{AMBER}" opacity="{op:.2f}"/>')
    return "".join(out)


# ---------------------------------------------------------------------------------------------------------------

def banner():
    W, H = 1280, 640
    b = [f'<rect width="{W}" height="{H}" rx="28" fill="{INK}"/>']
    # faint dot grid, like a sparse scan of the background
    grid = "".join(
        f'<circle cx="{x}" cy="{y}" r="1.2" fill="{LINE}" opacity="0.55"/>'
        for x in range(40, W, 40) for y in range(40, 400, 40)
    )
    b.append(grid)
    # scanner side
    vx, vy, vh, vw = 330, 236, 230, 92
    b.append(f'<path d="M206 112 L{vx + 8} {vy - 118} L{vx - 24} {vy + 122} Z" fill="{CYAN}" opacity="0.10"/>')
    b.append(f'<ellipse cx="{vx}" cy="{vy + vh / 2 + 10}" rx="140" ry="22" fill="{PANEL}"/>')
    b.append(point_cloud(vx, vy, vh, vw))
    b.append(scan_lines(vx, vy, vh, vw, [0.30, 0.42, 0.54, 0.66]))
    b.append(handheld_scanner(196, 104, -32, 0.95))
    # the path through the internet
    p0, c1, c2, p3 = (446, 214), (580, 64), (770, 64), (878, 196)
    b.append(f'<path d="M{p0[0]} {p0[1]} C{c1[0]} {c1[1]} {c2[0]} {c2[1]} {p3[0]} {p3[1]}" fill="none" stroke="{LINE}" stroke-width="2.5" stroke-dasharray="2 9" stroke-linecap="round"/>')
    b.append(packets_along(p0, c1, c2, p3, 9))
    b.append(f'<circle cx="667" cy="110" r="25" fill="{INK}" stroke="{AMBER}" stroke-width="2.5"/>')
    b.append(f'<rect x="657" y="108" width="20" height="15" rx="3" fill="{AMBER}"/>'
             f'<path d="M661 108 v-5 a6 6 0 0 1 12 0 v5" fill="none" stroke="{AMBER}" stroke-width="2.5"/>')
    b.append(text(667, 160, "Tailscale", 15, MUTED, 600, "middle"))
    # the home PC screen
    mx, my, mw, mh = 884, 96, 300, 214
    inner = mesh(mx + mw / 2, my + mh / 2 + 2, 150, 58)
    b.append(monitor(mx, my, mw, mh, inner))
    # words
    b.append(text(88, 488, "bambu-s1-link", 92, TEXT, 800, extra='style="font-stretch:125%;letter-spacing:-1px"'))
    b.append(text(92, 544, "Scan anywhere. The scanning runs on your PC at home.", 29, MUTED, 500))
    b.append(text(92, 598, "USB/IP over Tailscale, screen by Sunshine and Moonlight", 17, MUTED, 500, extra='opacity="0.8"'))
    b.append(text(W - 88, 598, "Unofficial, not affiliated with Bambu Lab", 17, MUTED, 500, "end", extra='opacity="0.8"'))
    return svg(W, H, "".join(b), "bambu-s1-link: scan anywhere, process on your PC at home")


# ---------------------------------------------------------------------------------------------------------------

def box(x, y, w, h, fill=PANEL, stroke=LINE, rx=10, sw=1.5):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" stroke="{stroke}" stroke-width="{sw}"/>'


def chip(x, y, w, title, sub):
    return box(x, y, w, 46, INK, LINE, 8) + text(x + 14, y + 20, title, 14, TEXT, 650) + text(x + 14, y + 37, sub, 12, MUTED, 500)


def arrow(x1, y, x2, color, label, sub, width=2.5):
    d = 1 if x2 > x1 else -1
    head = f'<path d="M{x2} {y} l{-10 * d} -6 v12 Z" fill="{color}"/>'
    mid = (x1 + x2) / 2
    return (
        f'<line x1="{x1}" y1="{y}" x2="{x2 - 8 * d}" y2="{y}" stroke="{color}" stroke-width="{width}"/>' + head
        + text(mid, y - 9, label, 13, TEXT, 600, "middle") + text(mid, y + 19, sub, 11.5, MUTED, 500, "middle")
    )


def architecture():
    W, H = 880, 470
    b = [f'<rect width="{W}" height="{H}" rx="18" fill="{INK}"/>']
    # zones
    b.append(box(24, 24, 270, 422, PANEL, LINE, 14))
    b.append(box(586, 24, 270, 422, PANEL, LINE, 14))
    b.append(text(44, 56, "On site", 18, TEXT, 750, extra='style="font-stretch:112%"'))
    b.append(text(44, 76, "laptop next to the object", 12.5, MUTED))
    b.append(text(606, 56, "At home", 18, TEXT, 750, extra='style="font-stretch:112%"'))
    b.append(text(606, 76, "Windows PC with the scanner software", 12.5, MUTED))
    # tunnel
    b.append(f'<rect x="294" y="128" width="292" height="290" fill="{AMBER}" opacity="0.06"/>')
    b.append(f'<line x1="294" y1="128" x2="586" y2="128" stroke="{AMBER}" stroke-width="1.2" stroke-dasharray="4 5" opacity="0.6"/>')
    b.append(f'<line x1="294" y1="418" x2="586" y2="418" stroke="{AMBER}" stroke-width="1.2" stroke-dasharray="4 5" opacity="0.6"/>')
    b.append(text(440, 112, "Tailscale (WireGuard), encrypted", 13, AMBER, 650, "middle"))
    b.append(text(440, 438, "nothing is opened to the internet", 12, MUTED, 500, "middle"))
    # left column
    b.append(chip(44, 96, 230, "USB scanner", "or any USB webcam to test"))
    b.append(f'<line x1="159" y1="142" x2="159" y2="160" stroke="{CYAN}" stroke-width="3"/>')
    b.append(text(170, 155, "USB", 11.5, CYAN, 650))
    b.append(chip(44, 160, 230, "usbipd", "shares the scanner"))
    b.append(chip(44, 246, 230, "Launcher and tray", "wake, attach, heartbeat"))
    b.append(chip(44, 332, 230, "Moonlight", "shows the home screen"))
    # right column
    b.append(chip(606, 160, 230, "usbip-win2", "attaches it as a local device"))
    b.append(chip(606, 246, 230, "Home service and tray", "attach, detach, start the app"))
    b.append(chip(606, 332, 230, "Sunshine", "streams the screen"))
    b.append(chip(606, 96, 230, "Scanner software", "sees a normal USB scanner"))
    b.append(f'<line x1="721" y1="142" x2="721" y2="160" stroke="{CYAN}" stroke-width="3"/>')
    # links
    b.append(arrow(274, 183, 606, AMBER, "USB over IP", "USB/IP, tcp 3240"))
    b.append(arrow(274, 269, 606, MUTED, "attach, heartbeat, detach", "signal, tcp 47321, token"))
    b.append(arrow(606, 355, 274, CYAN, "screen and input", "Sunshine to Moonlight"))
    return svg(W, H, "".join(b), "Architecture: the scanner on a laptop, shared over USB/IP through Tailscale to the home PC, screen streamed back")


# ---------------------------------------------------------------------------------------------------------------

def icon(kind, cx, cy):
    s = f'stroke="{TEXT}" stroke-width="2" fill="none" stroke-linecap="round" stroke-linejoin="round"'
    if kind == "plug":
        return (f'<path d="M{cx - 34} {cy + 22} C{cx - 20} {cy + 22} {cx - 22} {cy} {cx - 8} {cy}" {s}/>'
                f'<rect x="{cx - 8}" y="{cy - 11}" width="22" height="22" rx="4" {s}/>'
                f'<rect x="{cx + 14}" y="{cy - 8}" width="20" height="16" rx="1.5" fill="none" stroke="{CYAN}" stroke-width="2"/>'
                f'<rect x="{cx + 20}" y="{cy - 4}" width="4" height="3" fill="{CYAN}"/><rect x="{cx + 27}" y="{cy - 4}" width="4" height="3" fill="{CYAN}"/>')
    if kind == "laptop":
        return (f'<rect x="{cx - 26}" y="{cy - 18}" width="52" height="32" rx="4" {s}/>'
                f'<path d="M{cx - 34} {cy + 20} h68" {s}/>'
                f'<path d="M{cx - 6} {cy - 9} l14 7 l-14 7 Z" fill="{CYAN}"/>')
    if kind == "wake":
        return (f'<rect x="{cx - 20}" y="{cy - 22}" width="40" height="44" rx="5" {s}/>'
                f'<circle cx="{cx}" cy="{cy + 10}" r="4" fill="{AMBER}"/>'
                f'<path d="M{cx - 10} {cy - 10} h20 M{cx - 10} {cy - 2} h20" {s} opacity="0.6"/>'
                f'<path d="M{cx + 26} {cy - 18} a14 14 0 0 1 0 22" stroke="{AMBER}" stroke-width="2" fill="none"/>'
                f'<path d="M{cx + 32} {cy - 24} a22 22 0 0 1 0 34" stroke="{AMBER}" stroke-width="2" fill="none" opacity="0.6"/>')
    if kind == "screen":
        return (f'<rect x="{cx - 30}" y="{cy - 20}" width="60" height="38" rx="4" {s}/>'
                f'<path d="M{cx - 10} {cy + 24} h20" {s}/>'
                + mesh(cx, cy - 1, 28, 11, stroke=CYAN))
    if kind == "files":
        return (f'<path d="M{cx - 22} {cy - 16} h14 l5 6 h25 v30 h-44 Z" {s}/>'
                f'<path d="M{cx - 8} {cy + 4} l6 6 l12 -12" stroke="{CYAN}" stroke-width="2.5" fill="none" stroke-linecap="round"/>')
    return ""


def flow():
    W, H = 880, 250
    steps = [
        ("plug", "Plug in", ["Connect the scanner", "to the laptop"]),
        ("laptop", "Start", ["Open S1 Link from", "the desktop shortcut"]),
        ("wake", "Home PC attaches", ["It wakes up and the", "scanner appears there"]),
        ("screen", "Scan", ["Work in the scanner", "app on the streamed", "home screen"]),
        ("files", "Done", ["Scans are saved on", "the home PC"]),
    ]
    b = [f'<rect width="{W}" height="{H}" rx="18" fill="{INK}"/>']
    col = (W - 40) / len(steps)
    b.append(f'<line x1="{20 + col / 2}" y1="92" x2="{20 + col * 4.5}" y2="92" stroke="{LINE}" stroke-width="2" stroke-dasharray="2 7" stroke-linecap="round"/>')
    for i, (kind, title, lines) in enumerate(steps):
        cx = 20 + col * (i + 0.5)
        b.append(f'<circle cx="{cx}" cy="92" r="46" fill="{PANEL}" stroke="{LINE}" stroke-width="1.5"/>')
        b.append(icon(kind, cx, 92))
        b.append(f'<circle cx="{cx - 34}" cy="58" r="13" fill="{AMBER}"/>')
        b.append(text(cx - 34, 63, str(i + 1), 14, INK, 800, "middle"))
        b.append(text(cx, 168, title, 16, TEXT, 700, "middle"))
        for k, line in enumerate(lines):
            b.append(text(cx, 190 + 17 * k, line, 12.5, MUTED, 500, "middle"))
    return svg(W, H, "".join(b), "Five steps: plug in, start, the home PC attaches, scan on the streamed screen, scans saved at home")


# ---------------------------------------------------------------------------------------------------------------

def window(x, y, w, h, title, body, bg="#1C1C1C", bar="#2B2B2B"):
    return (
        f'<g><rect x="{x}" y="{y}" width="{w}" height="{h}" rx="10" fill="{bg}" stroke="#3A3A3A"/>'
        f'<path d="M{x} {y + 10} a10 10 0 0 1 10 -10 h{w - 20} a10 10 0 0 1 10 10 v24 h-{w} Z" fill="{bar}"/>'
        + text(x + 14, y + 22, title, 12.5, "#D6D6D6", 500)
        + f'<path d="M{x + w - 22} {y + 13} l9 9 m0 -9 l-9 9" stroke="#BDBDBD" stroke-width="1.4"/>'
        + body + '</g>'
    )


def terminal():
    with open(os.path.join(DATA, "launcher-run.txt"), encoding="utf-8", newline="") as f:
        raw = f.read()
    lines = []
    for line in raw.rstrip("\n").split("\n"):
        lines.append(line.split("\r")[-1].rstrip())
    W = 880
    lh = 21
    H = 74 + lh * (len(lines) + 1) + 22
    body = [text(40, 86, "$ sudo bash src/linux/s1link-laptop.sh -c config/laptop.local.conf", 13, CYAN, 500, family=MONO)]
    for i, line in enumerate(lines):
        color = "#D8DEE1"
        if "latency" in line and "attached" in line:
            color = AMBER
        body.append(text(40, 86 + lh * (i + 1), line, 13, color, 400, family=MONO, extra='xml:space="preserve"'))
    b = [f'<rect width="{W}" height="{H}" rx="18" fill="{INK}"/>', window(20, 20, W - 40, H - 40, "Terminal: Linux launcher", "".join(body), "#101A20", "#22323B")]
    return svg(W, H, "".join(b), "Output of the Linux launcher during a session")


def tray():
    with open(os.path.join(DATA, "tray.json"), encoding="utf-8") as f:
        t = json.load(f)
    W, H = 880, 430
    dots = {"green": "#28B446", "yellow": "#F0BE14", "red": "#D22D2D", "grey": "#808080"}
    b = [f'<rect width="{W}" height="{H}" rx="18" fill="{INK}"/>']
    # Left: the laptop tray icon on a taskbar, its hover tooltip and its right-click menu.
    tb_y = H - 62
    ix = 330
    b.append(text(20, 40, "Laptop tray icon, hover text per state", 13, MUTED, 600))
    for i, st in enumerate(t["states"]):
        yy = 54 + 34 * i
        b.append(f'<circle cx="34" cy="{yy + 15}" r="7" fill="{dots[st["color"]]}"/>')
        tw = 22 + len(st["tooltip"]) * 6.6
        b.append(f'<rect x="52" y="{yy}" width="{tw}" height="30" rx="6" fill="#2B2B2B" stroke="#454545"/>')
        b.append(text(63, yy + 20, st["tooltip"], 12.5, "#F0F0F0", 500))
    items = ["Status...", "Open log", "Disconnect", "Exit"]
    mw = 170
    mh = 16 + 28 * len(items)
    mx, my = ix - mw + 20, tb_y - 8 - mh
    b.append(text(20, my + 20, "Laptop, right-click", 13, MUTED, 600))
    b.append(f'<rect x="{mx}" y="{my}" width="{mw}" height="{mh}" rx="8" fill="#2C2C2C" stroke="#454545"/>')
    for i, it in enumerate(items):
        if i == 2:
            b.append(f'<rect x="{mx + 5}" y="{my + 8 + 28 * i}" width="{mw - 10}" height="26" rx="4" fill="#FFFFFF" opacity="0.08"/>')
        b.append(text(mx + 18, my + 26 + 28 * i, it, 13, "#F0F0F0", 450))
    b.append(f'<rect x="20" y="{tb_y}" width="400" height="42" rx="8" fill="#202020" stroke="#333"/>')
    b.append(f'<rect x="{ix - 13}" y="{tb_y + 6}" width="26" height="30" rx="5" fill="#FFFFFF" opacity="0.08"/>')
    b.append(f'<circle cx="{ix}" cy="{tb_y + 21}" r="7" fill="{dots[t["laptop"]["color"]]}"/>')
    b.append(text(ix + 26, tb_y + 18, "18:33", 11.5, "#E6E6E6", 500))
    b.append(text(ix + 26, tb_y + 33, "30-11-2026", 11, "#BDBDBD", 400))
    # Right: the Status... box of the home tray.
    lines = t["homeText"].split("\n")
    bx, by, bw = 446, 20, 414
    bh = 52 + 19 * len(lines) + 56
    body = [text(bx + 20, by + 58 + 19 * i, line, 12.5, "#E8E8E8", 400, family=MONO) for i, line in enumerate(lines)]
    body.append(f'<rect x="{bx + bw - 96}" y="{by + bh - 44}" width="78" height="30" rx="5" fill="#4CC2FF"/>')
    body.append(text(bx + bw - 57, by + bh - 24, "OK", 13, "#0B1A22", 600, "middle"))
    b.append(text(bx, 40, "Home PC, Status...", 13, MUTED, 600))
    by = 54
    body = [text(bx + 20, by + 58 + 19 * i, line, 12.5, "#E8E8E8", 400, family=MONO) for i, line in enumerate(lines)]
    body.append(f'<rect x="{bx + bw - 96}" y="{by + bh - 44}" width="78" height="30" rx="5" fill="#4CC2FF"/>')
    body.append(text(bx + bw - 57, by + bh - 24, "OK", 13, "#0B1A22", 600, "middle"))
    b.append(window(bx, by, bw, bh, "S1 link (Home)", "".join(body), "#202020", "#2B2B2B"))
    return svg(W, H, "".join(b), "Tray icons: laptop status tooltip and menu, home status box")


def main():
    for name, fn in [("banner", banner), ("architecture", architecture), ("flow", flow), ("terminal", terminal), ("tray", tray)]:
        with open(os.path.join(OUT, name + ".svg"), "w", encoding="utf-8") as f:
            f.write(fn())
        print(name + ".svg")


if __name__ == "__main__":
    main()
