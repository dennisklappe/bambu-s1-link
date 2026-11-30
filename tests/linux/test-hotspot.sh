#!/usr/bin/env bash
# Tests for src/linux/s1link-hotspot-test.sh: stats and verdict, then a short run against the real home server.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [[ -z "${S1LINK_PWSH:-}" ]]; then
  # shellcheck source=/dev/null
  . "${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}/env.sh"
fi
# shellcheck source=src/linux/s1link-hotspot-test.sh
. "$root/src/linux/s1link-hotspot-test.sh"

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

# --- stats and verdict -----------------------------------------------------------------------------------------
rows=$'t,10.0,1\nt,20.0,1\nt,30.0,1\nt,,0\nt,,0\nt,40.0,1\nt,50.0,1\nt,60.0,1\nt,70.0,1\nt,80.0,1'
read -r -a s <<<"$(s1_stats <<<"$rows")"
assert_eq "${s[0]}" "10" "samples"
assert_eq "${s[1]}" "8" "answers"
assert_eq "${s[2]}" "2" "drops"
assert_eq "${s[3]}" "20.00" "drop percent"
assert_eq "${s[4]}" "2" "longest outage"
assert_eq "${s[5]}" "10.0" "min"
assert_eq "${s[7]}" "40.0" "p50 (nearest rank of 8 answers = 4th)"
assert_eq "${s[8]}" "80.0" "p95"
assert_eq "${s[9]}" "80.0" "max"
read -r -a s <<<"$(s1_stats <<<$'t,,0\nt,,0')"
assert_eq "${s[1]}" "0" "no answers"
assert_eq "$(s1_verdict 0 100 2 0)" "FAIL: no answers at all" "verdict no answers"
assert_eq "$(s1_verdict 100 2.5 1 10)" "FAIL: too many drops for USB/IP" "verdict drops"
assert_eq "$(s1_verdict 100 0 5 10)" "FAIL: too many drops for USB/IP" "verdict outage"
assert_eq "$(s1_verdict 100 2 4 40)" "GOOD" "verdict good at the edge"
assert_eq "$(s1_verdict 100 0 0 80)" "OK: usable, expect slower scanning" "verdict ok"
assert_eq "$(s1_verdict 100 0 0 81)" "POOR: USB/IP will likely time out" "verdict poor"

# --- options ---------------------------------------------------------------------------------------------------
rc=0
out="$(bash "$root/src/linux/s1link-hotspot-test.sh" -m 2>&1)" || rc=$?
tn "-m without a value should fail" test "$rc" -eq 0
assert_contains "$out" "-m needs a value" "missing option value explained"
rc=0
out="$(bash "$root/src/linux/s1link-hotspot-test.sh" -c "$work/nope.conf" -i 5 2>&1)" || rc=$?
tn "-i 5 should fail" test "$rc" -eq 0
assert_contains "$out" "-i needs milliseconds, 10 or more" "bad interval explained"
rc=0
out="$(bash "$root/src/linux/s1link-hotspot-test.sh" -c "$work/nope.conf" 2>&1)" || rc=$?
tn "missing config should fail" test "$rc" -eq 0
assert_contains "$out" "Copy config/laptop.example.conf" "missing config explained"

# --- integration -----------------------------------------------------------------------------------------------
port="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
token="hotspot-token-0123456789abcdefghi"
cat >"$work/server.ps1" <<'PS'
param($Module, $Port, $Token, $StopFile)
Import-Module $Module
$cfg = Get-S1DefaultConfig -Role Home
$cfg.token = $Token
$st = New-S1State
$act = @{
    Attach = { param($h, $b) @{ ok = $true } }
    Detach = { param($s) @{ ok = $true } }
}
Start-S1Server -Address '127.0.0.1' -Port ([int]$Port) -Config $cfg -State $st -Actions $act -StopFile $StopFile
PS
"$S1LINK_PWSH" -NoProfile -NonInteractive -File "$work/server.ps1" "$root/src/common/S1Link.psm1" "$port" "$token" "$work/stop" >"$work/server.out" 2>&1 &
server_pid=$!
up=0
for _ in $(seq 1 100); do
  if printf 'header = "Authorization: Bearer %s"\n' "$token" | curl -sf -m 2 -K - "http://127.0.0.1:$port/v1/ping" >/dev/null 2>&1; then up=1; break; fi
  sleep 0.3
done
[[ "$up" == 1 ]] || { bad "test server did not start: $(cat "$work/server.out")"; exit 1; }

stubs="$work/stubs"
mkdir -p "$stubs"
cat >"$stubs/tailscale" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  status) echo '{"BackendState": "Running"}' ;;
  ip) echo 100.64.0.9 ;;
  ping) echo 'pong from home-pc (100.64.0.1) via DERP(ams) in 40ms' ;;
esac
STUB
chmod +x "$stubs/tailscale"
export S1_TAILSCALE="$stubs/tailscale" S1_TS_PING_EVERY=1

cat >"$work/laptop.conf" <<CONF
TOKEN=$token
HOME_HOST=127.0.0.1
HOME_PORT=$port
CONF

rc=0
out="$(timeout 60 bash "$root/src/linux/s1link-hotspot-test.sh" -c "$work/laptop.conf" -m 0.05 -i 300 -o "$work/out" 2>/dev/null)" || rc=$?
assert_eq "$rc" "0" "hotspot exit code on loopback (output: $out)"
assert_contains "$out" "Verdict: GOOD" "verdict"
assert_contains "$out" "via DERP (relayed)" "derp line"
csv="$(ls "$work"/out/hotspot-*.csv)"
assert_eq "$(head -n 1 "$csv")" "timestamp,ms,ok" "csv header"
rows_n="$(($(wc -l <"$csv") - 1))"
t "expected at least 5 samples, got $rows_n" test "$rows_n" -ge 5
assert_contains "$out" "drops: 0" "no drops"
if ! grep -q 'via DERP (relayed) [1-9]' <<<"$out"; then bad "no DERP count: $out"; else ok; fi

# Nothing listening: FAIL and exit 1.
dead="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
sed "s/^HOME_PORT=.*/HOME_PORT=$dead/" "$work/laptop.conf" >"$work/dead.conf"
rc=0
out="$(timeout 60 bash "$root/src/linux/s1link-hotspot-test.sh" -c "$work/dead.conf" -m 0.03 -i 300 -o "$work/out2" 2>/dev/null)" || rc=$?
assert_eq "$rc" "1" "exit code with no server"
assert_contains "$out" "FAIL: no answers" "fail verdict"

# Stopped early: still prints the summary and the CSV path. The test sends TERM, which the script handles like
# Ctrl+C: a background job of a non-interactive shell starts with INT ignored, so INT cannot be tested this way.
setsid timeout 60 bash "$root/src/linux/s1link-hotspot-test.sh" -c "$work/laptop.conf" -m 5 -i 300 -o "$work/out3" >"$work/int.out" 2>/dev/null &
int_pid=$!
sleep 4
pkill -TERM -f "s1link-hotspot-test.sh -c $work/laptop.conf -m 5" || true
rc=0
timeout 20 bash -c "while kill -0 $int_pid 2>/dev/null; do sleep 0.2; done" || { kill -KILL "$int_pid" 2>/dev/null || true; rc=1; }
assert_eq "$rc" "0" "hotspot test did not end after TERM"
assert_contains "$(cat "$work/int.out")" "Verdict:" "summary after an early stop"
assert_contains "$(cat "$work/int.out")" "CSV:" "csv line after an early stop"

echo "hotspot tests: $pass passed, $fails failed"
[[ "$fails" -eq 0 ]]
