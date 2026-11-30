#!/usr/bin/env bash
# Renders docs/images/*.svg to PNG (2x) with a headless Chromium and the Archivo and JetBrains Mono fonts.
# Usage: render.sh [file.svg ...]   Env: CHROME (a chrome or chrome-headless-shell binary), FONT_DIR (the .ttf files).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHROME="${CHROME:-$(command -v chromium || command -v google-chrome || true)}"
FONT_DIR="${FONT_DIR:-$HOME/.local/share/fonts}"
[[ -x "$CHROME" ]] || { echo "render.sh: set CHROME to a Chromium binary" >&2; exit 1; }
archivo="$(find "$FONT_DIR" -iname 'Archivo*wdth*wght*.ttf' | head -n 1)"
mono="$(find "$FONT_DIR" -iname 'JetBrainsMono*wght*.ttf' | head -n 1)"
[[ $# -gt 0 ]] || set -- "$here"/../*.svg
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cp "$archivo" "$tmp/archivo.ttf"; cp "$mono" "$tmp/mono.ttf"
for f in "$@"; do
  f="$(readlink -f "$f")"
  read -r w h < <(sed -n 's/^<svg[^>]* width="\([0-9]*\)" height="\([0-9]*\)".*/\1 \2/p' "$f" | head -n 1)
  { printf '<!doctype html><html><head><style>'
    printf "@font-face{font-family:'Archivo';src:url('archivo.ttf');font-weight:100 900;font-stretch:62%% 125%%}"
    printf "@font-face{font-family:'JetBrains Mono';src:url('mono.ttf');font-weight:100 800}"
    printf 'html,body{margin:0;background:transparent}svg{display:block}</style></head><body>'
    cat "$f"; printf '</body></html>'; } >"$tmp/page.html"
  out="${f%.svg}.png"
  "$CHROME" --headless --no-sandbox --hide-scrollbars --default-background-color=00000000 --force-device-scale-factor=2 \
    --window-size="$w,$h" --virtual-time-budget=3000 --screenshot="$out" "file://$tmp/page.html" >/dev/null 2>&1
  echo "$out"
done
