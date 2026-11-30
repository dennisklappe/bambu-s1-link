#!/usr/bin/env bash
# Hotspot test (Linux): pings the home PC for a few minutes and says whether USB/IP will work.
# Usage: s1link-hotspot-test.sh [-c config.conf] [-m minutes] [-i interval_ms] [-o outdir]
# Test hooks (env): S1_TAILSCALE, S1_TS_PING_EVERY (seconds, default 30)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=src/linux/s1link-laptop.sh
. "$here/s1link-laptop.sh"

# Prints the verdict for the awk summary fields (same thresholds as Get-S1LatencyVerdict in the PowerShell module).
s1_verdict() {
  local answers="$1" drop_pct="$2" outage="$3" p95="$4"
  awk -v a="$answers" -v d="$drop_pct" -v o="$outage" -v p="$p95" 'BEGIN {
    if (a == 0) print "FAIL: no answers at all"
    else if (d > 2 || o >= 5) print "FAIL: too many drops for USB/IP"
    else if (p <= 40) print "GOOD"
    else if (p <= 80) print "OK: usable, expect slower scanning"
    else print "POOR: USB/IP will likely time out"
  }'
}

# stdin: CSV rows "timestamp,ms,ok" (no header). Prints: samples answers drops drop_pct longest min avg p50 p95 max
s1_stats() {
  awk -F, '
    { n++; if ($3 == 1) { ok++; v[ok] = $2 + 0; sum += $2; run = 0 } else { drops++; run++; if (run > longest) longest = run } }
    END {
      if (ok > 0) {
        for (i = 2; i <= ok; i++) { x = v[i]; j = i - 1; while (j >= 1 && v[j] > x) { v[j + 1] = v[j]; j-- } v[j + 1] = x }
        i50 = int((50 * ok + 99) / 100); if (i50 < 1) i50 = 1
        i95 = int((95 * ok + 99) / 100); if (i95 < 1) i95 = 1
        printf "%d %d %d %.2f %d %.1f %.1f %.1f %.1f %.1f\n", n, ok, drops, 100 * drops / n, longest, v[1], sum / ok, v[i50], v[i95], v[ok]
      } else {
        printf "%d 0 %d %.2f %d 0 0 0 0 0\n", n, n, (n > 0 ? 100 * drops / n : 0), longest
      }
    }'
}

hotspot_main() {
  local config="$here/../../config/laptop.local.conf" minutes=5 interval_ms=1000 outdir="$here/../../results"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -c | -m | -i | -o)
        [[ $# -ge 2 ]] || die "$1 needs a value"
        case "$1" in -c) config="$2" ;; -m) minutes="$2" ;; -i) interval_ms="$2" ;; -o) outdir="$2" ;; esac
        shift 2
        ;;
      *) echo "Usage: $0 [-c config.conf] [-m minutes] [-i interval_ms] [-o outdir]" >&2; return 2 ;;
    esac
  done
  [[ "$minutes" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "-m needs minutes as a number (for example 5 or 0.5), got '$minutes'"
  [[ "$interval_ms" =~ ^[0-9]{1,6}$ && "$interval_ms" -ge 10 ]] || die "-i needs milliseconds, 10 or more, got '$interval_ms'"
  [[ -e "$config" ]] || die "No config at $config. Copy config/laptop.example.conf to that name and fill it in (docs/setup.md)."
  command -v curl >/dev/null 2>&1 || die "curl is not installed"

  s1_set_defaults
  s1_parse_config "$config" || die "Fix the config ($config) and try again."
  s1_validate_config || die "Fix the config ($config) and try again."
  s1_set_host_url
  s1_tailscale_check || die "Tailscale is not ready."

  mkdir -p "$outdir"
  local csv total_ms ping_every="${S1_TS_PING_EVERY:-30}"
  csv="$outdir/hotspot-$(date +%Y%m%d-%H%M%S).csv"
  total_ms="$(awk -v m="$minutes" 'BEGIN { printf "%d", m * 60000 }')"
  echo "timestamp,ms,ok" >"$csv"
  echo "Measuring $HOME_HOST for $minutes minute(s), one ping every $interval_ms ms. Ctrl+C stops early." >&2

  local started=$SECONDS next_ts=0 derp=0 direct=0 elapsed_ms=0 ms ok line t0 t1 stats pause
  local start_ns
  start_ns="$(date +%s%N)"
  s1_stop=0
  # INT is Ctrl+C; TERM too (a background job started by a script has INT ignored and cannot trap it).
  trap 's1_stop=1' INT TERM
  while [[ "$elapsed_ms" -lt "$total_ms" && "$s1_stop" == 0 ]]; do
    t0="$(date +%s%N)"
    if s1_http GET /v1/ping '' 2; then ms="$S1_MS"; ok=1; else ms=''; ok=0; fi
    printf '%s,%s,%s\n' "$(date '+%Y-%m-%d %H:%M:%S.%3N')" "$ms" "$ok" >>"$csv"
    if [[ $((SECONDS - started)) -ge "$next_ts" ]]; then
      next_ts=$((SECONDS - started + ping_every))
      line="$("$S1_TAILSCALE" ping -c 1 --timeout 3s "$HOME_HOST" 2>&1 || true)"
      if [[ "$line" == *"via DERP"* ]]; then derp=$((derp + 1)); elif [[ "$line" == *"pong from"* ]]; then direct=$((direct + 1)); fi
    fi
    read -r -a stats <<<"$(tail -n +2 "$csv" | s1_stats)"
    printf '\r%4d samples  drops %s  p50 %s  p95 %s  max %s  direct %d  relayed %d   ' "${stats[0]}" "${stats[2]}" "${stats[7]}" "${stats[8]}" "${stats[9]}" "$direct" "$derp" >&2
    t1="$(date +%s%N)"
    # Sleep the rest of the interval.
    pause="$(awk -v used="$(((t1 - t0) / 1000000))" -v want="$interval_ms" 'BEGIN { r = (want - used) / 1000; if (r > 0) printf "%.3f", r; else printf "0" }')"
    sleep "$pause" || true
    elapsed_ms=$(((($(date +%s%N)) - start_ns) / 1000000))
  done
  trap - INT TERM
  echo >&2
  if [[ "$s1_stop" == 1 ]]; then echo "Stopped early with Ctrl+C." >&2; fi

  read -r -a stats <<<"$(tail -n +2 "$csv" | s1_stats)"
  local verdict
  verdict="$(s1_verdict "${stats[1]}" "${stats[3]}" "${stats[4]}" "${stats[8]}")"
  echo
  echo "Samples: ${stats[0]}   drops: ${stats[2]} (${stats[3]} %)   longest outage: ${stats[4]}"
  echo "Latency ms: min ${stats[5]}  avg ${stats[6]}  p50 ${stats[7]}  p95 ${stats[8]}  max ${stats[9]}"
  echo "Tailscale path: direct $direct, via DERP (relayed) $derp"
  if [[ "$derp" -gt 0 ]]; then echo "Relayed traffic adds delay: USB/IP works poorly through DERP. Try another network or wait for a direct path."; fi
  echo "Verdict: $verdict"
  echo "CSV: $csv"
  case "$verdict" in GOOD | OK*) return 0 ;; *) return 1 ;; esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then hotspot_main "$@"; fi
