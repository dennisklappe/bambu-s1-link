#!/usr/bin/env bash
# Static checks: ShellCheck on every shell script, the PowerShell parser plus PSScriptAnalyzer on every PowerShell
# file (with Windows PowerShell 5.1 syntax compatibility), and a repo-wide check for characters we do not use.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
bash scripts/ensure-tools.sh
# shellcheck source=/dev/null
. "${S1LINK_TOOLS_DIR:-$HOME/.cache/bambu-s1-link/tools}/env.sh"

fail=0

mapfile -t sh_files < <(git ls-files --cached --others --exclude-standard '*.sh')
if [ "${#sh_files[@]}" -gt 0 ]; then
  "$S1LINK_SHELLCHECK" -x -S style "${sh_files[@]}" || fail=1
fi

"$S1LINK_PWSH" -NoProfile -NonInteractive -File scripts/lint.ps1 || fail=1

# No em dashes (U+2014) anywhere in the repo.
if git ls-files --cached --others --exclude-standard -z | xargs -0 grep -nI $'\xe2\x80\x94' -- 2>/dev/null; then
  echo "lint: em dash found (use a comma, colon, brackets or a full stop)" >&2
  fail=1
fi

if [ "$fail" -ne 0 ]; then
  echo "lint: FAIL" >&2
  exit 1
fi
echo "lint: OK"
