#!/usr/bin/env bash
# Downloads the pinned test tools (PowerShell 7, ShellCheck, Pester, PSScriptAnalyzer) into a cache folder and
# checks their SHA-256. Idempotent: a second run with everything in place does nothing.
# Cache folder: $S1LINK_TOOLS_DIR, default ~/.cache/bambu-s1-link/tools. Linux x86_64 only (CI and dev hosts).
set -euo pipefail

TOOLS="${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}"

PWSH_VERSION=7.4.6
PWSH_SHA256=6f6015203c47806c5cc444c19d8ed019695e610fbd948154264bf9ca8e157561
SHELLCHECK_VERSION=0.10.0
SHELLCHECK_SHA256=6c881ab0698e4e6ea235245f22832860544f17ba386442fe7e9d629f8cbedf87
PESTER_VERSION=5.6.1
PESTER_SHA256=37b3749f69accead67c366d81508977f62afc7cbb9c4db88c3a255a1f0b20da5
PSSA_VERSION=1.23.0
PSSA_SHA256=b9969345f78251112fb75bdddc789be8689a343472a2e09762303aa03287afab

mkdir -p "$TOOLS"

fetch() { # $1 url, $2 destination, $3 sha256
  local tmp
  tmp="$(mktemp "$TOOLS/.dl.XXXXXX")"
  curl -fsSL --retry 3 -o "$tmp" "$1"
  if ! echo "$3  $tmp" | sha256sum -c --status; then
    rm -f "$tmp"
    echo "ensure-tools: checksum mismatch for $1" >&2
    exit 1
  fi
  mv "$tmp" "$2"
}

if [ ! -x "$TOOLS/pwsh-$PWSH_VERSION/pwsh" ]; then
  fetch "https://github.com/PowerShell/PowerShell/releases/download/v$PWSH_VERSION/powershell-$PWSH_VERSION-linux-x64.tar.gz" \
    "$TOOLS/pwsh.tgz" "$PWSH_SHA256"
  rm -rf "$TOOLS/pwsh-$PWSH_VERSION.tmp"
  mkdir -p "$TOOLS/pwsh-$PWSH_VERSION.tmp"
  tar -xzf "$TOOLS/pwsh.tgz" -C "$TOOLS/pwsh-$PWSH_VERSION.tmp"
  chmod +x "$TOOLS/pwsh-$PWSH_VERSION.tmp/pwsh"
  mv "$TOOLS/pwsh-$PWSH_VERSION.tmp" "$TOOLS/pwsh-$PWSH_VERSION"
  rm -f "$TOOLS/pwsh.tgz"
fi

if [ ! -x "$TOOLS/shellcheck-v$SHELLCHECK_VERSION/shellcheck" ]; then
  fetch "https://github.com/koalaman/shellcheck/releases/download/v$SHELLCHECK_VERSION/shellcheck-v$SHELLCHECK_VERSION.linux.x86_64.tar.xz" \
    "$TOOLS/shellcheck.txz" "$SHELLCHECK_SHA256"
  tar -xJf "$TOOLS/shellcheck.txz" -C "$TOOLS"
  rm -f "$TOOLS/shellcheck.txz"
fi

module() { # $1 name, $2 version, $3 sha256
  local dir="$TOOLS/modules/$1/$2"
  [ -f "$dir/$1.psd1" ] && return 0
  mkdir -p "$TOOLS/modules/$1"
  fetch "https://www.powershellgallery.com/api/v2/package/$1/$2" "$TOOLS/$1.nupkg" "$3"
  rm -rf "$dir.tmp"
  mkdir -p "$dir.tmp"
  (cd "$dir.tmp" && unzip -q "$TOOLS/$1.nupkg" && rm -rf _rels package '[Content_Types].xml' ./*.nuspec)
  mv "$dir.tmp" "$dir"
  rm -f "$TOOLS/$1.nupkg"
}
module Pester "$PESTER_VERSION" "$PESTER_SHA256"
module PSScriptAnalyzer "$PSSA_VERSION" "$PSSA_SHA256"

# One file the other scripts source to find the tools.
cat > "$TOOLS/env.sh" <<EOF
export S1LINK_PWSH="$TOOLS/pwsh-$PWSH_VERSION/pwsh"
export S1LINK_SHELLCHECK="$TOOLS/shellcheck-v$SHELLCHECK_VERSION/shellcheck"
export PSModulePath="$TOOLS/modules"
export POWERSHELL_TELEMETRY_OPTOUT=1
export POWERSHELL_UPDATECHECK=Off
EOF
# pwsh aborts at start without libicu; the code and tests use the invariant culture anyway.
if ! ldconfig -p 2>/dev/null | grep -q libicuuc; then
  echo 'export DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1' >> "$TOOLS/env.sh"
fi
