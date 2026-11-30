#!/usr/bin/env bash
# Linux launcher (live USB, plan B) for bambu-s1-link: shares a USB device over USB/IP (built-in usbip), tells the
# home PC to attach it, starts Moonlight and sends a heartbeat until you stop it.
#
# Usage: s1link-laptop.sh [-c config.conf] [--list]
# Config: KEY=value lines (see config/laptop.example.conf). It is parsed, never executed.
# Test hooks (env): S1_USBIP S1_USBIPD S1_TAILSCALE S1_MODPROBE S1_SUDO S1_NFT S1_IPTABLES S1_IP6TABLES
#   S1_NO_FIREWALL=1 S1_NO_ROOT=1 S1_MAX_LOOPS=N S1_STATE_DIR=path
set -euo pipefail

S1_USBIP="${S1_USBIP:-usbip}"
S1_USBIPD="${S1_USBIPD:-usbipd}"
S1_TAILSCALE="${S1_TAILSCALE:-tailscale}"
S1_MODPROBE="${S1_MODPROBE:-modprobe}"
S1_SUDO="${S1_SUDO:-sudo}"
S1_NFT="${S1_NFT:-nft}"
S1_IPTABLES="${S1_IPTABLES:-iptables}"
S1_IP6TABLES="${S1_IP6TABLES:-ip6tables}"
S1_USBIP_PORT=3240

S1_KNOWN_KEYS=(TOKEN TOKEN_FILE HOME_HOST HOME_PORT SCANNER_VIDPID START_MOONLIGHT MOONLIGHT_CMD MOONLIGHT_HOST
  MOONLIGHT_APP WAKE_METHOD WAKE_MAC WAKE_BROADCAST WAKE_PORT WAKE_SSH_HOST WAKE_SSH_COMMAND WAKE_TIMEOUT_SEC
  HEARTBEAT_SEC UNBIND_ON_EXIT TEST_MODE)

s1_set_defaults() {
  TOKEN=''
  TOKEN_FILE=''
  HOME_HOST=''
  HOME_PORT=47321
  SCANNER_VIDPID=''
  START_MOONLIGHT=1
  MOONLIGHT_CMD=moonlight
  MOONLIGHT_HOST=''
  MOONLIGHT_APP=Desktop
  WAKE_METHOD=none
  WAKE_MAC=''
  WAKE_BROADCAST=255.255.255.255
  WAKE_PORT=9
  WAKE_SSH_HOST=''
  WAKE_SSH_COMMAND=''
  WAKE_TIMEOUT_SEC=180
  HEARTBEAT_SEC=10
  UNBIND_ON_EXIT=1
  TEST_MODE=0
}

log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

# ---------------------------------------------------------------------------------------------------------------
# Config and validation

s1_is_known_key() {
  local k
  for k in "${S1_KNOWN_KEYS[@]}"; do [[ "$k" == "$1" ]] && return 0; done
  return 1
}

# Reads KEY=value lines from $1 into the global variables. Accepts only known keys; strips one pair of
# surrounding quotes; never evaluates anything. Returns 1 (with a message) on an unknown key or a bad line.
s1_parse_config() {
  local file="$1" line key val n=0
  [[ -r "$file" ]] || { log "Config file not readable: $file"; return 1; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == '#'* ]] && continue
    if [[ ! "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]]; then
      log "Config $file line $n: expected KEY=value"
      return 1
    fi
    key="${BASH_REMATCH[1]}"
    val="${BASH_REMATCH[2]}"
    if ! s1_is_known_key "$key"; then
      log "Config $file line $n: unknown key '$key'"
      return 1
    fi
    val="${val#"${val%%[![:space:]]*}"}"
    val="${val%"${val##*[![:space:]]}"}"
    if [[ ${#val} -ge 2 && ( "${val:0:1}" == '"' && "${val: -1}" == '"' || "${val:0:1}" == "'" && "${val: -1}" == "'" ) ]]; then
      val="${val:1:${#val}-2}"
    fi
    printf -v "$key" '%s' "$val"
  done <"$file"
  return 0
}

s1_valid_busid() { [[ "${1:-}" =~ ^[0-9]{1,3}-[0-9]{1,3}(\.[0-9]{1,3}){0,6}$ ]]; }
s1_valid_vidpid() { [[ "${1:-}" =~ ^[0-9a-fA-F]{4}:[0-9a-fA-F]{4}$ ]]; }
s1_valid_mac() { [[ "${1:-}" =~ ^([0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}$ ]]; }
s1_valid_int() { [[ "${1:-}" =~ ^[0-9]{1,6}$ ]]; }

s1_validate_config() {
  if [[ -z "$TOKEN" && -n "$TOKEN_FILE" ]]; then
    [[ -r "$TOKEN_FILE" ]] || { log "TOKEN_FILE not readable: $TOKEN_FILE"; return 1; }
    TOKEN="$(tr -d '[:space:]' <"$TOKEN_FILE")"
  fi
  [[ ${#TOKEN} -ge 24 ]] || { log "Config needs a TOKEN of at least 24 characters"; return 1; }
  [[ "$TOKEN" =~ ^[A-Za-z0-9._~+/=-]+$ ]] || { log "TOKEN has characters that are not allowed"; return 1; }
  [[ -n "$HOME_HOST" ]] || { log "Config needs HOME_HOST"; return 1; }
  [[ "$HOME_HOST" =~ ^[A-Za-z0-9._:-]+$ && "$HOME_HOST" != -* ]] || { log "HOME_HOST has characters that are not allowed"; return 1; }
  local k
  for k in HOME_PORT WAKE_PORT WAKE_TIMEOUT_SEC HEARTBEAT_SEC; do
    s1_valid_int "${!k}" || { log "$k must be a number"; return 1; }
  done
  [[ "$HEARTBEAT_SEC" -ge 1 ]] || { log "HEARTBEAT_SEC must be at least 1"; return 1; }
  if [[ -n "$SCANNER_VIDPID" ]] && ! s1_valid_vidpid "$SCANNER_VIDPID"; then
    log "SCANNER_VIDPID must look like 2bdf:0101"
    return 1
  fi
  case "$WAKE_METHOD" in
    none) ;;
    broadcast) s1_valid_mac "$WAKE_MAC" || { log "WAKE_METHOD broadcast needs WAKE_MAC"; return 1; } ;;
    ssh)
      [[ -n "$WAKE_SSH_HOST" && "$WAKE_SSH_HOST" != -* ]] || { log "WAKE_METHOD ssh needs WAKE_SSH_HOST"; return 1; }
      if [[ -z "$WAKE_SSH_COMMAND" ]]; then s1_valid_mac "$WAKE_MAC" || { log "WAKE_METHOD ssh needs WAKE_MAC (or WAKE_SSH_COMMAND)"; return 1; }; fi
      ;;
    *) log "WAKE_METHOD must be none, broadcast or ssh"; return 1 ;;
  esac
  [[ -n "$MOONLIGHT_HOST" ]] || MOONLIGHT_HOST="$HOME_HOST"
  return 0
}

# ---------------------------------------------------------------------------------------------------------------
# Devices

# stdin: output of `usbip list -p -l` ("busid=1-2#usbid=046d:0825#"). stdout: "busid vidpid" per line.
s1_parse_usbip_list() {
  local line busid vp
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ busid=([^#]*)#usbid=([^#]*)# ]]; then
      busid="${BASH_REMATCH[1]}"
      vp="${BASH_REMATCH[2]}"
      s1_valid_busid "$busid" || continue
      s1_valid_vidpid "$vp" || continue
      printf '%s %s\n' "$busid" "${vp,,}"
    fi
  done
}

# Prints the bus id for the first device with the given VID:PID, from "busid vidpid" lines on stdin.
s1_select_by_vidpid() {
  local want="${1,,}" busid vp
  while read -r busid vp; do
    if [[ "$vp" == "$want" ]]; then printf '%s\n' "$busid"; return 0; fi
  done
  return 1
}

s1_device_name() {
  local f="/sys/bus/usb/devices/$1/product"
  if [[ -r "$f" ]]; then tr -d '\n' <"$f"; fi
}

s1_list_devices() {
  "$S1_USBIP" list -p -l 2>/dev/null | s1_parse_usbip_list
}

# ---------------------------------------------------------------------------------------------------------------
# HTTP (curl). The token goes in through a curl config on stdin, never on the command line. No proxy, ever: the
# home PC is only reachable inside the tailnet, and a proxy from the environment would be handed the token.

S1_HTTP_CODE=0
S1_BODY=''
S1_MS=''

# s1_http METHOD PATH [JSON] [TIMEOUT]; sets S1_HTTP_CODE (0 when unreachable), S1_BODY, S1_MS.
s1_http() {
  local method="$1" path="$2" body="${3:-}" timeout="${4:-10}" out tail
  local args=(-sS -m "$timeout" -K - -X "$method" -w $'\n%{http_code} %{time_total}')
  if [[ -n "$body" ]]; then args+=(-H 'Content-Type: application/json' --data-binary "$body"); fi
  S1_HTTP_CODE=0
  S1_BODY=''
  S1_MS=''
  if out="$(printf 'header = "Authorization: Bearer %s"\nnoproxy = "*"\nurl = "http://%s:%s%s"\n' "$TOKEN" "$HOME_HOST_URL" "$HOME_PORT" "$path" | curl "${args[@]}" 2>&1)"; then
    tail="${out##*$'\n'}"
    S1_BODY="${out%$'\n'*}"
    S1_HTTP_CODE="${tail%% *}"
    S1_MS="$(awk -v t="${tail##* }" 'BEGIN { printf "%.1f", t * 1000 }')"
  else
    S1_BODY="$out"
  fi
  [[ "$S1_HTTP_CODE" =~ ^[0-9]+$ ]] || S1_HTTP_CODE=0
  [[ "$S1_HTTP_CODE" -ge 200 && "$S1_HTTP_CODE" -lt 300 ]]
}

s1_set_host_url() {
  HOME_HOST_URL="$HOME_HOST"
  if [[ "$HOME_HOST" == *:* ]]; then HOME_HOST_URL="[$HOME_HOST]"; fi
}

# Extracts a simple JSON value ("key": true / "string" / number) without jq. Prints nothing if absent.
s1_json_get() {
  local key="$1" text="$2"
  if [[ "$text" =~ \"$key\"[[:space:]]*:[[:space:]]*(\"([^\"]*)\"|[^,}[:space:]]+) ]]; then
    if [[ -n "${BASH_REMATCH[2]:-}" ]]; then printf '%s' "${BASH_REMATCH[2]}"; else printf '%s' "${BASH_REMATCH[1]}"; fi
  fi
}

s1_json_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/ }"
  s="${s//$'\r'/ }"
  s="${s//$'\t'/ }"
  printf '%s' "$s"
}

# ---------------------------------------------------------------------------------------------------------------
# Tailscale, wake

s1_tailscale_check() {
  local json state
  if ! json="$("$S1_TAILSCALE" status --json 2>&1)"; then
    if [[ "$json" != *BackendState* ]]; then
      log "Could not run '$S1_TAILSCALE status': $json. Install Tailscale and run: sudo tailscale up"
      return 1
    fi
  fi
  state="$(s1_json_get BackendState "$json")"
  if [[ "$state" != Running ]]; then
    log "Tailscale is not connected (state: ${state:-unknown}). Run: sudo tailscale up"
    return 1
  fi
  S1_TS_IP="$("$S1_TAILSCALE" ip -4 2>/dev/null | head -n 1 || true)"
  return 0
}

s1_mac_to_int() {
  local hex="${1//[:-]/}"
  printf '%d' "$((16#$hex))"
}

# The python3 program that sends a magic packet; also used remotely over ssh (no double quotes inside).
s1_wake_python() {
  local mac_int="$1" port="$2"
  printf '%s' "import socket;m=bytes.fromhex(hex($mac_int)[2:].zfill(12));s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM);s.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1);s.sendto(bytes([255])*6+m*16,(socket.inet_ntoa(bytes([255])*4),$port))"
}

s1_wake() {
  case "$WAKE_METHOD" in
    broadcast)
      python3 - "$WAKE_MAC" "$WAKE_BROADCAST" "$WAKE_PORT" <<'PY'
import socket, sys
mac = bytes.fromhex(sys.argv[1].replace(":", "").replace("-", ""))
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
s.sendto(b"\xff" * 6 + mac * 16, (sys.argv[2], int(sys.argv[3])))
PY
      log "Sent a Wake-on-LAN packet to $WAKE_BROADCAST:$WAKE_PORT"
      ;;
    ssh)
      local cmd mac
      if [[ -n "$WAKE_SSH_COMMAND" ]]; then
        mac="${WAKE_MAC//-/:}"
        cmd="${WAKE_SSH_COMMAND//\{mac\}/${mac,,}}"
      else
        cmd="python3 -c '$(s1_wake_python "$(s1_mac_to_int "$WAKE_MAC")" "$WAKE_PORT")'"
      fi
      if ssh -o BatchMode=yes -o ConnectTimeout=10 -- "$WAKE_SSH_HOST" "$cmd"; then
        log "Sent the wake command over ssh to $WAKE_SSH_HOST"
      else
        log "Wake over ssh to $WAKE_SSH_HOST failed"
      fi
      ;;
    *) log "No wake method configured (WAKE_METHOD=none)" ;;
  esac
}

# ---------------------------------------------------------------------------------------------------------------
# State file

S1_STATE_DIR="${S1_STATE_DIR:-}"
S1_FW_KIND=none
S1_REATTACH_FAILS=0
S1_REATTACH_LAST=
S1_BUS=''
S1_VIDPID=''
S1_BOUND=0
S1_SHARED=0
S1_ATTACHED=0
S1_TS_UP=0
S1_HOME_OK=0
S1_SCANNER_SEEN=0
S1_LATENCY=''
S1_LAST_ERROR=''
S1_MOON_PID=''
S1_TS_IP=''

s1_bool() { if [[ "${1:-0}" == 1 ]]; then printf true; else printf false; fi; }

s1_write_state() {
  local moon=0 lat=null bus=null vp=null err=null tmp
  if [[ -n "$S1_MOON_PID" ]] && kill -0 "$S1_MOON_PID" 2>/dev/null; then moon=1; fi
  [[ -n "$S1_LATENCY" ]] && lat="$S1_LATENCY"
  [[ -n "$S1_BUS" ]] && bus="\"$S1_BUS\""
  [[ -n "$S1_VIDPID" ]] && vp="\"$S1_VIDPID\""
  [[ -n "$S1_LAST_ERROR" ]] && err="\"$(s1_json_escape "$S1_LAST_ERROR")\""
  [[ -n "$S1_STATE_DIR" && -d "$S1_STATE_DIR" ]] || return 0
  tmp="$(mktemp "$S1_STATE_DIR/laptop-state.XXXXXX" 2>/dev/null)" || return 0
  printf '{"role":"laptop","updated":"%s","tailscaleUp":%s,"homeReachable":%s,"scannerBound":%s,"busId":%s,"vidPid":%s,"attached":%s,"scannerSeenRemote":%s,"latencyMs":%s,"moonlightRunning":%s,"lastError":%s}\n' \
    "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$(s1_bool "$S1_TS_UP")" "$(s1_bool "$S1_HOME_OK")" "$(s1_bool "$S1_BOUND")" \
    "$bus" "$vp" "$(s1_bool "$S1_ATTACHED")" "$(s1_bool "$S1_SCANNER_SEEN")" "$lat" "$(s1_bool "$moon")" "$err" >"$tmp" 2>/dev/null || { rm -f "$tmp"; return 0; }
  chmod 600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$S1_STATE_DIR/laptop-state.json" 2>/dev/null || rm -f "$tmp"
}

# Where the state dir lives: S1_STATE_DIR if set, /run/bambu-s1-link for root, else
# ${XDG_RUNTIME_DIR:-/tmp}/bambu-s1-link-$UID.
s1_state_dir_path() {
  if [[ -n "${S1_STATE_DIR:-}" ]]; then printf '%s' "$S1_STATE_DIR"
  elif [[ "$(id -u)" == 0 ]]; then printf '%s' /run/bambu-s1-link
  else printf '%s' "${XDG_RUNTIME_DIR:-/tmp}/bambu-s1-link-$(id -u)"
  fi
}

# Creates the state dir (mode 700) and sets S1_STATE_DIR. Refuses a symlink or a dir owned by someone else.
s1_prepare_state_dir() {
  local dir owner
  dir="$(s1_state_dir_path)"
  mkdir -p "$(dirname "$dir")" 2>/dev/null || true
  mkdir -m 700 "$dir" 2>/dev/null || true
  if [[ -L "$dir" || ! -d "$dir" ]]; then log "State dir $dir is a symlink or cannot be created. Refusing to continue."; return 1; fi
  owner="$(stat -c %u "$dir" 2>/dev/null || echo -1)"
  if [[ "$owner" != "$(id -u)" ]]; then log "State dir $dir is not owned by this user (owner uid $owner). Refusing to continue."; return 1; fi
  chmod 700 "$dir" 2>/dev/null || true
  S1_STATE_DIR="$dir"
}

# ---------------------------------------------------------------------------------------------------------------
# Re-attach decision (pure; same rules as Get-S1ReattachDecision in the PowerShell module)

# s1_reattach_gap FAILS: seconds to wait after the last attempt: 5, 5, 10, 20, 40, 60 max.
s1_reattach_gap() {
  local fails="${1:-0}" exp gap
  [[ "$fails" =~ ^[0-9]+$ ]] || fails=0
  [[ "$fails" -gt 8 ]] && fails=8
  exp=$((fails > 0 ? fails - 1 : 0))
  gap=$((5 * (1 << exp)))
  [[ "$gap" -gt 60 ]] && gap=60
  printf '%s' "$gap"
}

# s1_reattach_due BUSID STATUS_KNOWN(0|1) ATTACHED(0|1) FAILS LAST_AT NOW: succeeds when we must POST /v1/attach now.
# LAST_AT and NOW are seconds on the same clock; LAST_AT empty means no attempt yet.
s1_reattach_due() {
  local bus="$1" known="$2" attached="$3" fails="$4" last="$5" now="$6" gap
  [[ -n "$bus" && "$known" == 1 && "$attached" != 1 ]] || return 1
  [[ -z "$last" ]] && return 0
  gap="$(s1_reattach_gap "$fails")"
  [[ $((now - last)) -ge "$gap" ]]
}

# ---------------------------------------------------------------------------------------------------------------
# Firewall: USB/IP has no login, so while a device is bound tcp 3240 is open on loopback and tailscale0 only.

s1_fw_nft_rules() {
  cat <<NFT
table inet bambu_s1_link {
  chain input {
    type filter hook input priority -10; policy accept;
    tcp dport $S1_USBIP_PORT iifname "lo" accept
    tcp dport $S1_USBIP_PORT iifname "tailscale0" accept
    tcp dport $S1_USBIP_PORT drop
  }
}
NFT
}

# One iptables-style tool: dedicated chain BAMBU_S1_LINK, jumped to from INPUT.
s1_fw_ipt_apply() {
  local t="$1"
  "$t" -w -N BAMBU_S1_LINK 2>/dev/null || "$t" -w -F BAMBU_S1_LINK || return 1
  "$t" -w -A BAMBU_S1_LINK -i lo -j ACCEPT || return 1
  "$t" -w -A BAMBU_S1_LINK -i tailscale0 -j ACCEPT || return 1
  "$t" -w -A BAMBU_S1_LINK -j DROP || return 1
  "$t" -w -D INPUT -p tcp --dport "$S1_USBIP_PORT" -j BAMBU_S1_LINK 2>/dev/null || true
  "$t" -w -I INPUT 1 -p tcp --dport "$S1_USBIP_PORT" -j BAMBU_S1_LINK
}

s1_fw_ipt_remove() {
  local t="$1"
  "$t" -w -D INPUT -p tcp --dport "$S1_USBIP_PORT" -j BAMBU_S1_LINK 2>/dev/null || true
  "$t" -w -F BAMBU_S1_LINK 2>/dev/null || true
  "$t" -w -X BAMBU_S1_LINK 2>/dev/null || true
}

s1_fw_apply() {
  S1_FW_KIND=none
  if [[ "${S1_NO_FIREWALL:-0}" == 1 ]]; then return 0; fi
  if command -v "$S1_NFT" >/dev/null 2>&1; then
    "$S1_NFT" delete table inet bambu_s1_link >/dev/null 2>&1 || true
    if s1_fw_nft_rules | "$S1_NFT" -f - ; then
      S1_FW_KIND=nft
      log "Firewall: tcp $S1_USBIP_PORT is open on loopback and tailscale0 only (nft table bambu_s1_link)."
      return 0
    fi
    log "WARNING: nft could not install the USB/IP firewall rules."
  fi
  if command -v "$S1_IPTABLES" >/dev/null 2>&1; then
    if s1_fw_ipt_apply "$S1_IPTABLES"; then
      S1_FW_KIND=iptables
      if command -v "$S1_IP6TABLES" >/dev/null 2>&1; then s1_fw_ipt_apply "$S1_IP6TABLES" || log "WARNING: ip6tables rules failed, tcp $S1_USBIP_PORT may be open over IPv6."; fi
      log "Firewall: tcp $S1_USBIP_PORT is open on loopback and tailscale0 only (iptables chain BAMBU_S1_LINK)."
      return 0
    fi
    s1_fw_ipt_remove "$S1_IPTABLES"
    log "WARNING: iptables could not install the USB/IP firewall rules."
  fi
  log "WARNING: NO FIREWALL RULES INSTALLED. USB/IP (tcp $S1_USBIP_PORT) has no login and may be reachable from this network (hotspot, LAN, hotel). Install nftables or iptables, or only use a network you trust."
  return 0
}

s1_fw_remove() {
  case "$S1_FW_KIND" in
    nft) "$S1_NFT" delete table inet bambu_s1_link >/dev/null 2>&1 || log "WARNING: could not delete the nft table bambu_s1_link" ;;
    iptables)
      s1_fw_ipt_remove "$S1_IPTABLES"
      if command -v "$S1_IP6TABLES" >/dev/null 2>&1; then s1_fw_ipt_remove "$S1_IP6TABLES"; fi
      ;;
    *) ;;
  esac
  S1_FW_KIND=none
}

# ---------------------------------------------------------------------------------------------------------------
# Moonlight as the desktop user (the launcher itself runs as root)

# Starts Moonlight in the background and sets S1_MOON_PID. Under sudo it runs as SUDO_USER with that user's
# display and session variables (captured before the re-exec as S1_USER_*).
s1_start_moonlight() {
  local -a moon envs=()
  local val
  read -r -a moon <<<"$MOONLIGHT_CMD"
  if [[ ${#moon[@]} -eq 0 ]] || ! command -v "${moon[0]}" >/dev/null 2>&1; then
    log "Moonlight command not found: ${MOONLIGHT_CMD}"
    return 0
  fi
  if [[ -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]]; then
    val="${S1_USER_DISPLAY-${DISPLAY:-}}"; [[ -n "$val" ]] && envs+=("DISPLAY=$val")
    val="${S1_USER_WAYLAND_DISPLAY-${WAYLAND_DISPLAY:-}}"; [[ -n "$val" ]] && envs+=("WAYLAND_DISPLAY=$val")
    val="${S1_USER_XDG_RUNTIME_DIR-${XDG_RUNTIME_DIR:-}}"; [[ -n "$val" ]] && envs+=("XDG_RUNTIME_DIR=$val")
    val="${S1_USER_DBUS_SESSION_BUS_ADDRESS-${DBUS_SESSION_BUS_ADDRESS:-}}"; [[ -n "$val" ]] && envs+=("DBUS_SESSION_BUS_ADDRESS=$val")
    "$S1_SUDO" -u "$SUDO_USER" env ${envs[@]+"${envs[@]}"} "${moon[@]}" stream "$MOONLIGHT_HOST" "$MOONLIGHT_APP" >/dev/null 2>&1 &
  else
    "${moon[@]}" stream "$MOONLIGHT_HOST" "$MOONLIGHT_APP" >/dev/null 2>&1 &
  fi
  S1_MOON_PID=$!
  log "Started Moonlight ($MOONLIGHT_HOST, $MOONLIGHT_APP${SUDO_USER:+, as $SUDO_USER})."
}

# ---------------------------------------------------------------------------------------------------------------
# Main

S1_CLEANED=0
s1_cleanup() {
  [[ "$S1_CLEANED" == 1 ]] && return 0
  S1_CLEANED=1
  trap - EXIT INT TERM
  set +e
  if [[ -n "$S1_BUS" ]]; then
    if s1_http POST /v1/detach '{}' 10; then log "Detached on the home PC."; else log "Detach request failed (HTTP $S1_HTTP_CODE)"; fi
    S1_ATTACHED=0
  fi
  if [[ "$S1_BOUND" == 1 && "$UNBIND_ON_EXIT" == 1 ]]; then
    if "$S1_USBIP" unbind -b "$S1_BUS" >/dev/null 2>&1; then log "Stopped sharing $S1_BUS."; S1_BOUND=0; S1_SHARED=0; else log "usbip unbind failed for $S1_BUS"; fi
  fi
  # usbipd keeps running and USB/IP has no login: while the device is still shared the rules must stay.
  if [[ "$S1_SHARED" == 1 && "$S1_FW_KIND" != none ]]; then
    log "WARNING: $S1_BUS is still shared (usbip unbind -b $S1_BUS stops that), so the firewall rules for tcp $S1_USBIP_PORT stay in place. See docs/troubleshooting.md to remove them."
  else
    s1_fw_remove
  fi
  s1_write_state
  [[ -n "$S1_STATE_DIR" ]] && rm -f "$S1_STATE_DIR/laptop.stop"
  return 0
}

# Says which commands are missing, all at once, before anything is changed. python3 only for a broadcast wake.
s1_need_tools() {
  local missing=() c
  for c in curl awk "$S1_USBIP" "$S1_USBIPD" "$S1_TAILSCALE" "$S1_MODPROBE"; do
    command -v "$c" >/dev/null 2>&1 || missing+=("$c")
  done
  if [[ "$WAKE_METHOD" == broadcast ]] && ! command -v python3 >/dev/null 2>&1; then missing+=(python3); fi
  if [[ "$WAKE_METHOD" == ssh ]] && ! command -v ssh >/dev/null 2>&1; then missing+=(ssh); fi
  [[ ${#missing[@]} -eq 0 ]] && return 0
  log "Not found: ${missing[*]}"
  return 1
}

s1_usbipd_running() { pgrep -x "$(basename "$S1_USBIPD")" >/dev/null 2>&1; }

s1_usage() {
  printf 'Usage: %s [-c config.conf] [--list]\n' "$(basename "$0")"
}

main() {
  local config='' list=0 here root
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  root="$(dirname "$(dirname "$here")")"
  config="$root/config/laptop.local.conf"
  local orig_args=("$@")
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -c) [[ $# -ge 2 ]] || die "-c needs a path"; config="$2"; shift 2 ;;
      --list) list=1; shift ;;
      -h | --help) s1_usage; return 0 ;;
      *) s1_usage >&2; return 2 ;;
    esac
  done

  if [[ "$list" == 1 ]]; then
    local busid vp i=0
    while read -r busid vp; do
      i=$((i + 1))
      printf '%2d) %-8s %s  %s\n' "$i" "$busid" "$vp" "$(s1_device_name "$busid")"
    done < <(s1_list_devices)
    [[ "$i" -gt 0 ]] || echo "No USB devices found."
    return 0
  fi

  s1_set_defaults
  [[ -e "$config" ]] || die "No config at $config. Copy config/laptop.example.conf to that name and fill it in (docs/setup.md)."
  s1_parse_config "$config" || die "Fix the config ($config) and try again."
  s1_validate_config || die "Fix the config ($config) and try again."
  s1_set_host_url

  if [[ "$(id -u)" != 0 && "${S1_NO_ROOT:-0}" != 1 ]]; then
    log "Root is needed for usbip. Running again with $S1_SUDO..."
    # Moonlight must run as you, not root: hand the session variables through.
    exec "$S1_SUDO" -E env "S1_USER_DISPLAY=${DISPLAY:-}" "S1_USER_WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-}" \
      "S1_USER_XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-}" "S1_USER_DBUS_SESSION_BUS_ADDRESS=${DBUS_SESSION_BUS_ADDRESS:-}" \
      bash "${BASH_SOURCE[0]}" -c "$config" "${orig_args[@]}"
  fi

  # After the sudo re-exec: usbip and modprobe live in sbin, which a normal user's PATH may not have.
  s1_need_tools || die "Install what is missing and try again (docs/setup.md, Linux live USB)."
  s1_prepare_state_dir || die "Cannot use the state directory."
  rm -f "$S1_STATE_DIR/laptop.stop"
  trap s1_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  # (a) Tailscale
  s1_tailscale_check || die "Tailscale is not ready."
  S1_TS_UP=1
  log "Tailscale is running (this laptop: ${S1_TS_IP:-unknown})"

  # Kernel module and daemon
  "$S1_MODPROBE" usbip-host || die "Could not load usbip-host. Install the usbip tools (Debian/Ubuntu: apt install linux-tools-generic usbip)."
  if ! s1_usbipd_running; then
    "$S1_USBIPD" -D || die "Could not start usbipd."
  fi

  # (b) Device
  local devices busid vp choice="" n i
  devices="$(s1_list_devices)"
  [[ -n "$devices" ]] || die "No USB devices found. Plug the scanner in and try again."
  if [[ -n "$SCANNER_VIDPID" ]]; then
    choice="$(printf '%s\n' "$devices" | s1_select_by_vidpid "$SCANNER_VIDPID" || true)"
    [[ -n "$choice" ]] || log "Device $SCANNER_VIDPID not found. Is the scanner plugged in?"
  fi
  if [[ -z "$choice" ]]; then
    if [[ "$TEST_MODE" == 1 ]]; then echo "Test mode: pick a webcam (or another simple USB device)." >&2; else echo "Pick the scanner from the list." >&2; fi
    i=0
    while read -r busid vp; do
      i=$((i + 1))
      printf '%2d) %-8s %s  %s\n' "$i" "$busid" "$vp" "$(s1_device_name "$busid")" >&2
    done <<<"$devices"
    read -r -p "Number (empty to cancel): " n || n=""
    [[ "$n" =~ ^[0-9]+$ && "$n" -ge 1 && "$n" -le "$i" ]] || { log "Cancelled."; return 0; }
    choice="$(printf '%s\n' "$devices" | sed -n "${n}p" | cut -d' ' -f1)"
  fi
  s1_valid_busid "$choice" || die "Invalid bus id '$choice'"
  S1_BUS="$choice"
  S1_VIDPID="$(printf '%s\n' "$devices" | awk -v b="$S1_BUS" '$1 == b { print $2 }')"
  log "Using $S1_BUS ($S1_VIDPID) $(s1_device_name "$S1_BUS")"

  # (c) Share
  local out
  s1_fw_apply
  if out="$("$S1_USBIP" bind -b "$S1_BUS" 2>&1)"; then
    S1_BOUND=1
    S1_SHARED=1
    log "Shared $S1_BUS over USB/IP."
  elif [[ "$out" == *"already bound"* ]]; then
    S1_SHARED=1
    log "Device is already shared."
  else
    die "usbip bind failed: $out"
  fi
  s1_write_state

  # (d) Wake and wait
  s1_http GET /v1/ping '' 3 || true
  if [[ "$S1_HTTP_CODE" == 401 ]]; then die "The home PC refused the token."; fi
  if ! [[ "$S1_HTTP_CODE" -ge 200 && "$S1_HTTP_CODE" -lt 300 ]]; then
    log "Home PC does not answer yet (HTTP $S1_HTTP_CODE). Waking it ($WAKE_METHOD)."
    s1_wake
    local start=$SECONDS
    while [[ $((SECONDS - start)) -lt "$WAKE_TIMEOUT_SEC" ]]; do
      [[ -e "$S1_STATE_DIR/laptop.stop" ]] && { log "Stopped."; return 0; }
      sleep 3
      if s1_http GET /v1/ping '' 3; then break; fi
      [[ "$S1_HTTP_CODE" == 401 ]] && break
      printf '.' >&2
    done
    echo >&2
    if [[ "$S1_HTTP_CODE" == 401 ]]; then die "The home PC refused the token."; fi
    [[ "$S1_HTTP_CODE" -ge 200 && "$S1_HTTP_CODE" -lt 300 ]] || die "The home PC did not answer within ${WAKE_TIMEOUT_SEC}s."
  fi
  S1_HOME_OK=1
  S1_LATENCY="$S1_MS"
  log "Home PC answers ($S1_MS ms)."

  # (e) Attach
  local body="{\"busId\":\"$S1_BUS\""
  if s1_valid_vidpid "$S1_VIDPID"; then body+=",\"vidPid\":\"$S1_VIDPID\""; fi
  body+="}"
  if ! s1_http POST /v1/attach "$body" 60; then
    local detail
    detail="$(s1_json_get error "$S1_BODY")"
    die "Attach failed: ${detail:-HTTP $S1_HTTP_CODE ${S1_BODY:0:200}}"
  fi
  S1_ATTACHED=1
  S1_REATTACH_LAST=$SECONDS
  log "Scanner attached on the home PC."
  s1_write_state

  # (f) Moonlight
  if [[ "$START_MOONLIGHT" == 1 ]]; then s1_start_moonlight; fi

  # (g) Heartbeat loop
  local loop=0 slept moon_gone_at=-1
  while true; do
    loop=$((loop + 1))
    if s1_http GET /v1/ping '' 5; then
      S1_HOME_OK=1; S1_LATENCY="$S1_MS"; S1_LAST_ERROR=''
    else
      S1_HOME_OK=0; S1_LATENCY=''; S1_LAST_ERROR="Home PC not answering (HTTP $S1_HTTP_CODE)"
    fi
    local status_known=0
    if [[ "$loop" -eq 1 || $((loop % 3)) -eq 0 || "$S1_ATTACHED" != 1 ]] && s1_http GET /v1/status '' 5; then
      status_known=1
      [[ "$(s1_json_get attached "$S1_BODY")" == true ]] && S1_ATTACHED=1 || S1_ATTACHED=0
      [[ "$(s1_json_get scannerSeen "$S1_BODY")" == true ]] && S1_SCANNER_SEEN=1 || S1_SCANNER_SEEN=0
    fi
    # The home PC dropped the device (watchdog after a hotspot loss, reboot): attach again with a backoff.
    if s1_reattach_due "$S1_BUS" "$status_known" "$S1_ATTACHED" "$S1_REATTACH_FAILS" "$S1_REATTACH_LAST" "$SECONDS"; then
      log "The home PC no longer has the scanner attached. Attaching again (earlier failures: $S1_REATTACH_FAILS)."
      S1_REATTACH_LAST=$SECONDS
      if s1_http POST /v1/attach "$body" 60; then
        S1_ATTACHED=1; S1_REATTACH_FAILS=0; S1_LAST_ERROR=''
        log "Scanner attached again on the home PC."
      else
        S1_REATTACH_FAILS=$((S1_REATTACH_FAILS + 1))
        S1_LAST_ERROR="Attach again failed (HTTP $S1_HTTP_CODE)"
        log "$S1_LAST_ERROR, next try in at least $(s1_reattach_gap "$S1_REATTACH_FAILS") s"
      fi
    fi
    s1_write_state
    printf '\r%s  latency %s ms  attached %s  scanner seen %s    ' "$(date +%H:%M:%S)" "${S1_LATENCY:--}" "$(s1_bool "$S1_ATTACHED")" "$(s1_bool "$S1_SCANNER_SEEN")" >&2
    if [[ -n "${S1_MAX_LOOPS:-}" && "$loop" -ge "$S1_MAX_LOOPS" ]]; then break; fi
    slept=0
    while [[ "$slept" -lt "$HEARTBEAT_SEC" ]]; do
      sleep 1
      slept=$((slept + 1))
      if [[ -e "$S1_STATE_DIR/laptop.stop" ]]; then echo >&2; log "Stopping: stop file"; break 2; fi
      if [[ -n "$S1_MOON_PID" ]] && ! kill -0 "$S1_MOON_PID" 2>/dev/null; then
        [[ "$moon_gone_at" -lt 0 ]] && moon_gone_at=$SECONDS
        if [[ $((SECONDS - moon_gone_at)) -gt 10 ]]; then echo >&2; log "Stopping: Moonlight was closed"; break 2; fi
      fi
    done
  done
  echo >&2
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
