#!/usr/bin/env bash
# Tests for src/linux/s1link-laptop.sh: parser, validation, device selection, then an integration run against the
# shellcheck disable=SC2016  # bash -c snippets are single quoted on purpose
# real home server (PowerShell module) on loopback with stubbed usbip tools.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ -z "${S1LINK_PWSH:-}" ]]; then
  # shellcheck source=/dev/null
  . "${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}/env.sh"
fi
# shellcheck source=src/linux/s1link-laptop.sh
. "$root/src/linux/s1link-laptop.sh"

work="$(mktemp -d)"
server_pid=''
cleanup() {
  if [[ -n "$server_pid" ]]; then
    : >"$work/stop"
    timeout 10 bash -c "while kill -0 $server_pid 2>/dev/null; do sleep 0.2; done" || kill "$server_pid" 2>/dev/null || true
  fi
  rm -rf "$work"
}
trap cleanup EXIT

fails=0
pass=0
ok() { pass=$((pass + 1)); }
# t MSG CMD...: passes when CMD succeeds. tn MSG CMD...: passes when CMD fails.
t() { local m="$1"; shift; if "$@"; then ok; else bad "$m"; fi; }
tn() { local m="$1"; shift; if "$@"; then bad "$m"; else ok; fi; }
bad() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }
assert_eq() { if [[ "$1" == "$2" ]]; then ok; else bad "$3: expected '$2', got '$1'"; fi; }
assert_contains() { if grep -qF -- "$2" <<<"$1"; then ok; else bad "$3: '$2' not found in: $1"; fi; }

# --- config parser ---------------------------------------------------------------------------------------------
cat >"$work/a.conf" <<'CONF'
# comment
TOKEN="abcdefghijklmnopqrstuvwxyz012345"
HOME_HOST = 'home-pc'
  HOME_PORT=4000   
MOONLIGHT_CMD=flatpak run com.moonlight_stream.Moonlight
MOONLIGHT_APP=$(touch MARKER)

CONF
s1_set_defaults
s1_set_defaults
cd "$work"
t "parser rejected a good file" s1_parse_config "$work/a.conf"
assert_eq "$TOKEN" "abcdefghijklmnopqrstuvwxyz012345" "double quotes stripped"
assert_eq "$HOME_HOST" "home-pc" "single quotes stripped, spaces around ="
assert_eq "$HOME_PORT" "4000" "trailing spaces trimmed"
assert_eq "$MOONLIGHT_CMD" "flatpak run com.moonlight_stream.Moonlight" "multi word value"
assert_eq "$MOONLIGHT_APP" "\$(touch MARKER)" "command substitution kept literal"
tn "config executed a command" test -e "$work/MARKER"
printf 'EVIL=1\n' >"$work/b.conf"
if s1_parse_config "$work/b.conf" 2>/dev/null; then bad "unknown key accepted"; else ok; fi
printf 'TOKEN=abc\nthis is not a line\n' >"$work/c.conf"
if s1_parse_config "$work/c.conf" 2>/dev/null; then bad "garbage line accepted"; else ok; fi
printf 'PATH=/evil\n' >"$work/d.conf"
if s1_parse_config "$work/d.conf" 2>/dev/null; then bad "PATH accepted"; else ok; fi

# --- validation ------------------------------------------------------------------------------------------------
for b in 1-2 3-1.4.2 10-11 001-002.3; do t "busid $b should pass" s1_valid_busid "$b"; done
for b in '' 1 '1-2;ls' '1-2 -x' '../1-2' '1-2.' '1-2.1.1.1.1.1.1.1' \$\(id\)-1; do
  if s1_valid_busid "$b"; then bad "busid '$b' should fail"; else ok; fi
done
t "vidpid" s1_valid_vidpid 2bdf:0101
if s1_valid_vidpid 2bdf0101; then bad "vidpid without colon"; else ok; fi

# --- usbip list parsing and selection --------------------------------------------------------------------------
sample=$'busid=1-1#usbid=1d6b:0002#\nbusid=1-4#usbid=04F2:B6D0#\nbusid=2-1.3#usbid=2bdf:0101#\nbusid=bad;rm#usbid=1111:2222#\njunk\n'
parsed="$(s1_parse_usbip_list <<<"$sample")"
assert_eq "$(wc -l <<<"$parsed" | tr -d ' ')" "3" "three valid devices"
assert_contains "$parsed" "1-4 04f2:b6d0" "vidpid lowercased"
assert_eq "$(s1_select_by_vidpid 2BDF:0101 <<<"$parsed")" "2-1.3" "select by vid:pid"
if s1_select_by_vidpid ffff:ffff <<<"$parsed" >/dev/null; then bad "selected a missing device"; else ok; fi

# --- wake command ----------------------------------------------------------------------------------------------
assert_eq "$(s1_mac_to_int 01:02:03:04:05:06)" "1108152157446" "mac to int"
py="$(s1_wake_python 1108152157446 9)"
assert_contains "$py" "SO_BROADCAST" "wake python"
tn "wake python has double quotes" grep -q '"' <<<"$py"
if command -v python3 >/dev/null; then
  # Run the one-liner with the send replaced, only to check that it parses.
t "wake python does not parse" python3 -c "import ast,sys; ast.parse(sys.argv[1])" "$py"
fi

# --- re-attach decision ------------------------------------------------------------------------------------------
assert_eq "$(s1_reattach_gap 0)" "5" "gap after success"
assert_eq "$(s1_reattach_gap 1)" "5" "gap after 1 failure"
assert_eq "$(s1_reattach_gap 2)" "10" "gap after 2 failures"
assert_eq "$(s1_reattach_gap 3)" "20" "gap after 3 failures"
assert_eq "$(s1_reattach_gap 5)" "60" "gap capped at 60"
assert_eq "$(s1_reattach_gap 99)" "60" "gap capped for huge counts"
t "no attempt yet: attach now" s1_reattach_due 1-2 1 0 0 "" 100
tn "still attached: nothing to do" s1_reattach_due 1-2 1 1 0 "" 100
tn "status unknown: nothing to do" s1_reattach_due 1-2 0 0 0 "" 100
tn "no bus id: nothing to do" s1_reattach_due "" 1 0 0 "" 100
tn "too soon after the last attempt" s1_reattach_due 1-2 1 0 0 98 100
t "5 s after a success" s1_reattach_due 1-2 1 0 0 95 100
tn "10 s needed after 2 failures" s1_reattach_due 1-2 1 0 2 95 100
t "10 s passed after 2 failures" s1_reattach_due 1-2 1 0 2 90 100

# --- state dir -------------------------------------------------------------------------------------------------
mkdir -p "$work/xdg"
dirs="$(S1_STATE_DIR='' XDG_RUNTIME_DIR="$work/xdg" bash -c '. "$1"; s1_prepare_state_dir && s1_prepare_state_dir && printf "%s" "$S1_STATE_DIR"' _ "$root/src/linux/s1link-laptop.sh")"
assert_eq "$dirs" "$work/xdg/bambu-s1-link-$(id -u)" "per-user state dir"
assert_eq "$(stat -c %a "$dirs")" "700" "state dir mode"
mkdir -p "$work/real"
ln -s "$work/real" "$work/link"
tn "symlinked state dir accepted" env S1_STATE_DIR="$work/link" bash -c '. "$1"; s1_prepare_state_dir 2>/dev/null' _ "$root/src/linux/s1link-laptop.sh"
if [[ "$(id -u)" != 0 ]]; then
  tn "foreign-owned state dir accepted" env S1_STATE_DIR=/proc bash -c '. "$1"; s1_prepare_state_dir 2>/dev/null' _ "$root/src/linux/s1link-laptop.sh"
fi

# --- firewall (stub nft and iptables) --------------------------------------------------------------------------
fwstubs="$work/fwstubs"
mkdir -p "$fwstubs"
cat >"$fwstubs/nft" <<STUB
#!/usr/bin/env bash
echo "nft \$*" >>"$work/fw.log"
if [[ "\${1:-}" == -f ]]; then cat >>"$work/fw.log"; fi
STUB
cat >"$fwstubs/iptables" <<STUB
#!/usr/bin/env bash
echo "iptables \$*" >>"$work/fw.log"
STUB
chmod +x "$fwstubs"/*
: >"$work/fw.log"
kind="$(S1_NFT="$fwstubs/nft" S1_IPTABLES="$fwstubs/iptables" S1_NO_FIREWALL=0 bash -c '. "$1"; s1_fw_apply 2>/dev/null; printf "%s" "$S1_FW_KIND"; s1_fw_remove 2>/dev/null' _ "$root/src/linux/s1link-laptop.sh")"
assert_eq "$kind" "nft" "nft preferred"
assert_contains "$(cat "$work/fw.log")" 'iifname "lo" accept' "loopback allowed"
assert_contains "$(cat "$work/fw.log")" 'iifname "tailscale0" accept' "tailscale allowed"
assert_contains "$(cat "$work/fw.log")" 'tcp dport 3240 drop' "others dropped"
assert_contains "$(cat "$work/fw.log")" 'nft delete table inet bambu_s1_link' "table deleted on cleanup"
: >"$work/fw.log"
kind="$(S1_NFT="$work/no-such-nft" S1_IPTABLES="$fwstubs/iptables" S1_IP6TABLES="$work/no-such-ip6tables" S1_NO_FIREWALL=0 bash -c '. "$1"; s1_fw_apply 2>/dev/null; printf "%s" "$S1_FW_KIND"; s1_fw_remove 2>/dev/null' _ "$root/src/linux/s1link-laptop.sh")"
assert_eq "$kind" "iptables" "iptables fallback"
assert_contains "$(cat "$work/fw.log")" "-A BAMBU_S1_LINK -i lo -j ACCEPT" "iptables loopback"
assert_contains "$(cat "$work/fw.log")" "-X BAMBU_S1_LINK" "iptables chain removed"
: >"$work/fw.log"
warn="$(S1_NFT="$work/no-such-nft" S1_IPTABLES="$work/no-such-ipt" S1_NO_FIREWALL=0 bash -c '. "$1"; s1_fw_apply 2>&1' _ "$root/src/linux/s1link-laptop.sh")"
assert_contains "$warn" "NO FIREWALL RULES INSTALLED" "loud warning without nft and iptables"
: >"$work/fw.log"
S1_NFT="$fwstubs/nft" S1_NO_FIREWALL=1 s1_fw_apply
assert_eq "$(wc -c <"$work/fw.log" | tr -d ' ')" "0" "S1_NO_FIREWALL=1 is a no-op"

# --- integration: real server, stub tools ----------------------------------------------------------------------
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
token="integration-token-0123456789abcdef"
calls="$work/calls.log"
: >"$calls"
cat >"$work/server.ps1" <<'PS'
param($Module, $Port, $Token, $StopFile, $Calls)
Import-Module $Module
$cfg = Get-S1DefaultConfig -Role Home
$cfg.token = $Token
$cfg.heartbeatTimeoutSec = 60
$st = New-S1State
$act = @{
    Attach = { param($h, $b) Add-Content $Calls "attach $h $b"; @{ ok = $true; port = '1' } }.GetNewClosure()
    Detach = { param($s) Add-Content $Calls "detach $($s.busId)"; @{ ok = $true } }.GetNewClosure()
}
Start-S1Server -Address '127.0.0.1' -Port ([int]$Port) -Config $cfg -State $st -Actions $act -StopFile $StopFile
PS
"$S1LINK_PWSH" -NoProfile -NonInteractive -File "$work/server.ps1" "$root/src/common/S1Link.psm1" "$port" "$token" "$work/stop" "$calls" >"$work/server.out" 2>&1 &
server_pid=$!
up=0
for _ in $(seq 1 100); do
  if printf 'header = "Authorization: Bearer %s"\n' "$token" | curl -sf -m 2 -K - "http://127.0.0.1:$port/v1/ping" >/dev/null 2>&1; then up=1; break; fi
  sleep 0.3
done
if [[ "$up" != 1 ]]; then bad "test server did not start: $(cat "$work/server.out")"; echo "laptop tests: $pass passed, $fails failed" >&2; exit 1; fi

stubs="$work/stubs"
mkdir -p "$stubs"
cat >"$stubs/usbip" <<STUB
#!/usr/bin/env bash
echo "usbip \$*" >>"$work/stub.log"
case "\$1" in
  list) printf 'busid=1-1#usbid=1d6b:0002#\nbusid=2-1#usbid=2bdf:0101#\n' ;;
esac
STUB
cat >"$stubs/usbipd" <<STUB
#!/usr/bin/env bash
echo "usbipd \$*" >>"$work/stub.log"
STUB
cat >"$stubs/modprobe" <<STUB
#!/usr/bin/env bash
echo "modprobe \$*" >>"$work/stub.log"
STUB
cat >"$stubs/tailscale" <<STUB
#!/usr/bin/env bash
case "\$1" in
  status) echo '{"BackendState": "Running"}' ;;
  ip) echo 100.64.0.9 ;;
  ping) echo 'pong from home-pc (100.64.0.1) via 1.2.3.4:41641 in 12ms' ;;
esac
STUB
chmod +x "$stubs"/*

cat >"$work/laptop.conf" <<CONF
TOKEN=$token
HOME_HOST=127.0.0.1
HOME_PORT=$port
SCANNER_VIDPID=2bdf:0101
START_MOONLIGHT=0
HEARTBEAT_SEC=1
CONF

export XDG_RUNTIME_DIR="$work/run"
mkdir -p "$XDG_RUNTIME_DIR"
export S1_STATE_DIR="$work/state"
export S1_NFT="$fwstubs/nft" S1_IPTABLES="$fwstubs/iptables" S1_NO_FIREWALL=0
: >"$work/fw.log"
export S1_USBIP="$stubs/usbip" S1_USBIPD="$stubs/usbipd" S1_MODPROBE="$stubs/modprobe" S1_TAILSCALE="$stubs/tailscale"
export S1_NO_ROOT=1 S1_MAX_LOOPS=2

rc=0
timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/laptop.conf" >"$work/run.out" 2>&1 || rc=$?
assert_eq "$rc" "0" "launcher exit code (output: $(tail -n 5 "$work/run.out"))"
assert_contains "$(cat "$calls")" "attach 127.0.0.1 2-1" "server got attach"
assert_contains "$(cat "$calls")" "detach 2-1" "server got detach"
assert_contains "$(cat "$work/stub.log")" "usbip bind -b 2-1" "bind"
assert_contains "$(cat "$work/stub.log")" "usbip unbind -b 2-1" "unbind"
assert_contains "$(cat "$work/stub.log")" "modprobe usbip-host" "modprobe"
state="$S1_STATE_DIR/laptop-state.json"
if [[ -f "$state" ]]; then
  assert_contains "$(cat "$state")" '"role":"laptop"' "state role"
  assert_contains "$(cat "$state")" '"attached":false' "final state detached"
  t "state file is not valid JSON" python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$state"
else
  bad "no state file at $state"
fi

assert_contains "$(cat "$work/fw.log")" 'tcp dport 3240 drop' "launcher installed the firewall"
assert_contains "$(cat "$work/fw.log")" 'nft delete table inet bambu_s1_link' "launcher removed the firewall"
assert_eq "$(stat -c %a "$S1_STATE_DIR")" "700" "launcher state dir mode"

# A proxy from the environment must not get the request (and the token): port 1 has no proxy, so it would fail.
rc=0
http_proxy=http://127.0.0.1:1 HTTP_PROXY=http://127.0.0.1:1 no_proxy='' NO_PROXY='' S1_MAX_LOOPS=1 \
  timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/laptop.conf" >"$work/run-proxy.out" 2>&1 || rc=$?
assert_eq "$rc" "0" "launcher ignores http_proxy (output: $(tail -n 5 "$work/run-proxy.out"))"

# A device that stays shared (UNBIND_ON_EXIT=0) keeps the firewall: usbipd is still listening and has no login.
{ cat "$work/laptop.conf"; printf 'UNBIND_ON_EXIT=0\n'; } >"$work/keep.conf"
: >"$work/fw.log"
: >"$work/stub.log"
rc=0
S1_MAX_LOOPS=1 timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/keep.conf" >"$work/run-keep.out" 2>&1 || rc=$?
assert_eq "$rc" "0" "launcher with UNBIND_ON_EXIT=0 exit code (output: $(tail -n 5 "$work/run-keep.out"))"
tn "unbound although UNBIND_ON_EXIT=0" grep -q 'usbip unbind' "$work/stub.log"
assert_contains "$(cat "$work/fw.log")" 'tcp dport 3240 drop' "firewall installed (still shared case)"
# The only delete is the one before the rules are (re)installed: nothing removes them afterwards.
assert_eq "$(grep -c 'nft delete table' "$work/fw.log")" "1" "firewall left in place while the device stays shared"
assert_contains "$(cat "$work/run-keep.out")" "is still shared" "launcher says why the firewall stays"

# Moonlight starts as SUDO_USER with the captured session variables.
cat >"$stubs/sudo" <<STUB
#!/usr/bin/env bash
echo "sudo \$*" >>"$work/sudo.log"
STUB
cat >"$stubs/moonlight" <<STUB
#!/usr/bin/env bash
echo "moonlight \$*" >>"$work/sudo.log"
STUB
chmod +x "$stubs/sudo" "$stubs/moonlight"
: >"$work/sudo.log"
{ grep -v '^START_MOONLIGHT' "$work/laptop.conf"; printf 'START_MOONLIGHT=1\nMOONLIGHT_CMD=%s/moonlight\nMOONLIGHT_APP=My Desktop\n' "$stubs"; } >"$work/moon.conf"
rc=0
SUDO_USER=alice S1_SUDO="$stubs/sudo" S1_USER_DISPLAY=:7 S1_USER_WAYLAND_DISPLAY=wayland-9 S1_USER_XDG_RUNTIME_DIR=/run/user/1234 \
  S1_USER_DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1234/bus S1_MAX_LOOPS=1 \
  timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/moon.conf" >"$work/run3.out" 2>&1 || rc=$?
assert_eq "$rc" "0" "launcher with moonlight exit code (output: $(tail -n 5 "$work/run3.out"))"
sudo_line="$(grep '^sudo' "$work/sudo.log" || true)"
assert_contains "$sudo_line" "sudo -u alice env" "moonlight started with sudo -u"
assert_contains "$sudo_line" "DISPLAY=:7" "DISPLAY passed"
assert_contains "$sudo_line" "WAYLAND_DISPLAY=wayland-9" "WAYLAND_DISPLAY passed"
assert_contains "$sudo_line" "XDG_RUNTIME_DIR=/run/user/1234" "XDG_RUNTIME_DIR passed"
assert_contains "$sudo_line" "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1234/bus" "DBUS passed"
assert_contains "$sudo_line" "moonlight stream 127.0.0.1 My Desktop" "stream arguments"
: >"$calls"

# A wrong token must not attach anything and must exit non-zero.
: >"$calls"
sed "s/^TOKEN=.*/TOKEN=wrong-token-wrong-token-wrong1/" "$work/laptop.conf" >"$work/wrong.conf"
printf 'WAKE_TIMEOUT_SEC=3\n' >>"$work/wrong.conf"
rc=0
timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/wrong.conf" >"$work/run2.out" 2>&1 || rc=$?
tn "wrong token should fail" test "$rc" -eq 0
if grep -q '^attach' "$calls"; then bad "attached with a wrong token"; else ok; fi

# Missing tools are named, all of them, before anything is bound.
: >"$work/stub.log"
rc=0
S1_USBIPD="$work/no-such-usbipd" S1_MODPROBE="$work/no-such-modprobe" \
  timeout 60 bash "$root/src/linux/s1link-laptop.sh" -c "$work/laptop.conf" >"$work/run-tools.out" 2>&1 || rc=$?
tn "missing tools should fail" test "$rc" -eq 0
assert_contains "$(cat "$work/run-tools.out")" "Not found: $work/no-such-usbipd $work/no-such-modprobe" "missing tools named"
tn "bound a device although tools are missing" grep -q 'usbip bind' "$work/stub.log"

# A config that does not exist gets a message that says what to do.
rc=0
out="$(bash "$root/src/linux/s1link-laptop.sh" -c "$work/nope.conf" 2>&1)" || rc=$?
tn "missing config should fail" test "$rc" -eq 0
assert_contains "$out" "Copy config/laptop.example.conf" "missing config explained"

# --list prints the devices.
out="$(bash "$root/src/linux/s1link-laptop.sh" --list)"
assert_contains "$out" "2bdf:0101" "--list shows the scanner"

echo "laptop tests: $pass passed, $fails failed"
[[ "$fails" -eq 0 ]]
