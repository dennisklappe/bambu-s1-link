#!/usr/bin/env bash
# Real run of the Linux launcher against the real home signal server (PowerShell module) on loopback, with stub
# usbip/tailscale tools (same setup as tests/linux/test-laptop.sh). Writes data/launcher-run.txt (the launcher
# output), data/laptop-state.json and data/home-status.json (both taken mid-session). Needs `npm test` to have
# downloaded the tools once. Usage: bash docs/images/src/capture-launcher.sh
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../../.." && pwd)"; work="$(mktemp -d)"
OUTSTATUS="${OUTSTATUS:-$here/data/home-status.json}"; OUTSTATE="${OUTSTATE:-$here/data/laptop-state.json}"
LOOPS="${LOOPS:-5}"
# shellcheck source=/dev/null
. "${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}/env.sh"
port=47399; token="example-token-0123456789abcdefghij"
cat >"$work/server.ps1" <<'PS'
param($Module, $Port, $Token, $StopFile)
Import-Module $Module
$cfg = Get-S1DefaultConfig -Role Home
$cfg.token = $Token
$st = New-S1State
$act = @{
    Attach = { param($h, $b) @{ ok = $true; port = '1' } }
    Detach = { param($s) @{ ok = $true } }
    Probe = { param($s) @{ scannerSeen = [bool]$s.attached; appRunning = [bool]$s.attached; sunshineRunning = $true } }
}
Start-S1Server -Address '127.0.0.1' -Port ([int]$Port) -Config $cfg -State $st -Actions $act -StopFile $StopFile
PS
"$S1LINK_PWSH" -NoProfile -NonInteractive -File "$work/server.ps1" "$root/src/common/S1Link.psm1" "$port" "$token" "$work/stop" >"$work/server.out" 2>&1 &
sp=$!
for _ in $(seq 1 100); do curl -sf -m 2 -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/ping" >/dev/null 2>&1 && break; sleep 0.3; done
mkdir -p "$work/stubs"
cat >"$work/stubs/usbip" <<'STUB'
#!/usr/bin/env bash
case "$1" in list) printf 'busid=1-1#usbid=1d6b:0002#\nbusid=2-1#usbid=2bdf:0101#\n' ;; esac
STUB
printf '#!/usr/bin/env bash\n' >"$work/stubs/modprobe"
cat >"$work/stubs/tailscale" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  status) echo '{"BackendState": "Running"}' ;;
  ip) echo 100.64.0.9 ;;
  ping) echo 'pong from home-pc (100.64.0.1) via 1.2.3.4:41641 in 12ms' ;;
esac
STUB
chmod +x "$work/stubs"/*
cat >"$work/laptop.conf" <<CONF
TOKEN=$token
HOME_HOST=127.0.0.1
HOME_PORT=$port
SCANNER_VIDPID=2bdf:0101
START_MOONLIGHT=0
HEARTBEAT_SEC=1
CONF
export S1_STATE_DIR="$work/state" S1_NO_FIREWALL=1 S1_USBIP="$work/stubs/usbip" S1_USBIPD="$work/stubs/usbip" \
  S1_MODPROBE="$work/stubs/modprobe" S1_TAILSCALE="$work/stubs/tailscale" S1_NO_ROOT=1 S1_MAX_LOOPS="$LOOPS"
( sleep 3.5
  curl -s -H "Authorization: Bearer $token" "http://127.0.0.1:$port/v1/status" > "${OUTSTATUS:-/dev/null}" || true
  cp "$work/state/laptop-state.json" "${OUTSTATE:-/dev/null}" 2>/dev/null || true ) &
timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/laptop.conf" >"$here/data/launcher-run.txt" 2>&1 || true
wait
: >"$work/stop"; sleep 1; kill "$sp" 2>/dev/null || true; rm -rf "$work"
