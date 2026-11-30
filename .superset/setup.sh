#!/usr/bin/env bash
# Optional helper for the Superset editor: runs when it creates a workspace (a fresh git worktree), installs the
# dependencies and copies the local env files, which git does not carry, from the main checkout. Not needed to
# build or use this project.
set -euo pipefail

cd "${SUPERSET_WORKSPACE_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Workspaces named <name>-YYYY-MM-DD-HH-MM-SS (scheduled runs) skip the install; they install when they need it.
automation_run() { [[ "$(basename "$PWD")" =~ -20[0-9]{2}(-[0-9]{2}){5}$ ]]; }
if automation_run; then
  echo "Automation run: no install (run it yourself if you need dependencies)."
else
  if [ -f package.json ]; then npm ci; fi
fi

root="${SUPERSET_ROOT_PATH:-}"
copied=0
if [ -n "$root" ] && [ "$root" != "$PWD" ]; then
  while IFS= read -r -d '' src; do
    dest="$PWD/${src#"$root"/}"
    mkdir -p "$(dirname "$dest")"
    cp "$src" "$dest"
    copied=$((copied + 1))
  done < <(
    find "$root" \( -name node_modules -o -name .git \) -prune -o \
      -type f \( -name '.env' -o -name '.env.*' -o -name '.dev.vars' -o -name '.dev.vars.*' \) \
      ! -name '*.example' -print0
  )
fi
echo "Copied $copied local env file(s) from ${root:-<no main checkout>}"
