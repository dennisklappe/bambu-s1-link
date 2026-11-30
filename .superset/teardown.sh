#!/usr/bin/env bash
# Optional helper for the Superset editor, runs when it deletes a workspace: stop what was started in this
# worktree and still listens on a port (dev servers). setup.sh itself starts nothing.
set -uo pipefail

here="$(cd "${SUPERSET_WORKSPACE_PATH:-$(dirname "${BASH_SOURCE[0]}")/..}" && pwd -P)"
stopped=0
for pid in $(ss -ltnpH 2>/dev/null | grep -o 'pid=[0-9]*' | cut -d= -f2 | sort -u); do
  cwd="$(readlink "/proc/$pid/cwd" 2>/dev/null)" || continue
  case "$cwd/" in
    "$here"/*)
      echo "Stopping pid $pid ($(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-80))"
      kill "$pid" 2>/dev/null || true
      stopped=$((stopped + 1))
      ;;
  esac
done
echo "Stopped $stopped process(es) of $here"
