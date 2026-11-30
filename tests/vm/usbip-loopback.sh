#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # check() evals its second argument later, on purpose
# Real USB/IP loopback test, run by hand as root in a throwaway Linux VM with an emulated USB tablet (QEMU
# usb-tablet, 0627:0001 on bus 1-1) and the usbip tools, pwsh and curl installed. Not run by CI (needs root and
# the usbip kernel modules). The launcher's firewall (nft or iptables, loopback allowed) stays on; without
# either tool it only warns. Run it in a fresh VM with one command: bash tests/vm/run-in-qemu.sh
# Last run: 2026-11-30 with run-in-qemu.sh (Debian 13 generic cloud image, kernel 6.12, pwsh 7.4.6, nftables),
# 11 of 11 passed, including the detach changes of 2026-11-30; the watchdog detached after 12 s.
# What it does: the Linux launcher shares the emulated QEMU tablet (0627:0001),
# the real home service (S1Link-Home.ps1 under pwsh, with Linux usbip as "usbip.exe") attaches it over 127.0.0.1.
set -uo pipefail
R="${S1_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
W=/tmp/s1test
rm -rf "$W"; mkdir -p "$W"
export S1_STATE_DIR="$W/state"
TOKEN=$(head -c 32 /dev/urandom | base64 | tr -d '=+/' | head -c 40)
export PATH=/usr/sbin:/sbin:$PATH

cat > "$W/home.json" <<EOF
{ "token": "$TOKEN", "listenAddress": "127.0.0.1", "listenPort": 47321, "usbipPath": "/usr/sbin/usbip",
  "launchApp": false, "keepSunshineRunning": false, "heartbeatTimeoutSec": 12, "scannerVidPid": "0627:0001",
  "stateFile": "$W/home-state.json", "logFile": "$W/home.log" }
EOF
cat > "$W/laptop.conf" <<EOF
TOKEN=$TOKEN
HOME_HOST=127.0.0.1
HOME_PORT=47321
SCANNER_VIDPID=0627:0001
START_MOONLIGHT=0
WAKE_METHOD=none
HEARTBEAT_SEC=2
UNBIND_ON_EXIT=1
EOF
cat > "$W/tailscale" <<'EOF'
#!/bin/sh
case "$1" in
  status) echo '{"BackendState":"Running"}' ;;
  ip) echo 127.0.0.1 ;;
  ping) echo 'pong from self (127.0.0.1) via 127.0.0.1:41641 in 1ms' ;;
esac
EOF
chmod +x "$W/tailscale"

pass=0; fail=0
check() { if eval "$2"; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1"; fail=$((fail+1)); fi; }
driver() { basename "$(readlink -f /sys/bus/usb/devices/1-1/driver 2>/dev/null)" 2>/dev/null; }
imported() { usbip port 2>/dev/null | grep -c '0627:0001' || true; }

D0=$(driver); echo "== before: driver of 1-1 = $D0"
pwsh -NoProfile -File "$R/src/home/S1Link-Home.ps1" -ConfigPath "$W/home.json" > "$W/home.out" 2>&1 &
HOME_PID=$!
trap 'kill $HOME_PID 2>/dev/null; usbip detach -p 0 >/dev/null 2>&1; usbip unbind -b 1-1 >/dev/null 2>&1; nft delete table inet bambu_s1_link >/dev/null 2>&1' EXIT
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:47321/v1/ping" && break; sleep 1; done

echo "== scenario 1: normal session (5 heartbeats), then clean exit"
S1_TAILSCALE="$W/tailscale" S1_NO_ROOT=1 S1_MAX_LOOPS=5 \
  timeout 120 bash "$R/src/linux/s1link-laptop.sh" -c "$W/laptop.conf" > "$W/laptop1.out" 2>&1 &
L=$!
seen=0
for _ in $(seq 1 30); do [ "$(imported)" -ge 1 ] && { seen=1; break; }; sleep 1; done
check "home attached the device over USB/IP (usbip port shows 0627:0001)" '[ $seen = 1 ]'
check "laptop bound 1-1 to usbip-host" '[ "$(driver)" = usbip-host ]'
sleep 3
check "imported device enumerated as a second QEMU tablet in lsusb" '[ "$(lsusb | grep -c 0627:0001)" -ge 2 ]'
check "home state file says attached" 'grep -q "\"attached\": *true" "$W/home-state.json"'
check "laptop state file says attached" 'grep -q "\"attached\": *true" "$W/state/laptop-state.json"'
wait $L; rc=$?
check "launcher exited 0 after its loops" '[ $rc = 0 ]'
sleep 2
check "device detached on the home side after exit" '[ "$(imported)" = 0 ]'
check "device unbound on the laptop side (driver back to $D0)" "[ \"\$(driver)\" = $D0 ]"
if command -v nft >/dev/null; then
  check "firewall table removed after a clean exit" '! nft list table inet bambu_s1_link >/dev/null 2>&1'
fi

echo "== scenario 2: laptop killed hard, home watchdog must detach after heartbeatTimeoutSec (12 s)"
S1_TAILSCALE="$W/tailscale" S1_NO_ROOT=1 S1_MAX_LOOPS=1000 \
  timeout 120 bash "$R/src/linux/s1link-laptop.sh" -c "$W/laptop.conf" > "$W/laptop2.out" 2>&1 &
L=$!
seen=0
for _ in $(seq 1 30); do [ "$(imported)" -ge 1 ] && { seen=1; break; }; sleep 1; done
check "attached again" '[ $seen = 1 ]'
pkill -KILL -P $L 2>/dev/null; kill -KILL $L 2>/dev/null
t0=$(date +%s); gone=0
for _ in $(seq 1 40); do [ "$(imported)" = 0 ] && { gone=1; break; }; sleep 1; done
t=$(( $(date +%s) - t0 ))
check "watchdog detached within 30 s (took ${t}s)" '[ $gone = 1 ]'
grep -q 'silent' "$W/home-state.json" && echo "     home lastError: $(grep -o '"lastError": *"[^"]*"' "$W/home-state.json")"
usbip unbind -b 1-1 >/dev/null 2>&1

echo "== logs"
tail -n 12 "$W/home.log"; echo "--"; tail -n 20 "$W/laptop1.out"
echo "RESULT: $pass passed, $fail failed"
[ $fail = 0 ]
