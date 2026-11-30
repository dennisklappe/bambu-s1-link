#!/usr/bin/env bash
# Runs all tests: Pester for the PowerShell parts (unit plus a real HTTP round trip on loopback) and the shell
# tests for the Linux launcher (tests/linux/*.sh).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
bash scripts/ensure-tools.sh
# shellcheck source=/dev/null
. "${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}/env.sh"

# shellcheck disable=SC2016  # PowerShell code, expanded by pwsh, not bash
"$S1LINK_PWSH" -NoProfile -NonInteractive -Command '
  $ErrorActionPreference = "Stop"
  Import-Module Pester -RequiredVersion 5.6.1
  $c = New-PesterConfiguration
  $c.Run.Path = "tests"
  $c.Run.Exit = $true
  $c.Output.Verbosity = "Normal"
  Invoke-Pester -Configuration $c
'

shopt -s nullglob
for t in tests/linux/*.sh; do
  echo "== $t"
  bash "$t"
done
echo "test: OK"
