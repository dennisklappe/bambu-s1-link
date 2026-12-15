# bambu-s1-link

Unofficial open source relay: use a USB 3D scanner over the internet with the scanner software on a PC at home.

## Stack
- PowerShell (Windows PowerShell 5.1 compatible) for the Windows parts, bash for the Linux launcher, Node only as
  the entry point for the checks (`npm test` and `npm run typecheck` download pinned tools first).

## Commands
- Install: `npm ci`
- Checks: `npm run typecheck` (ShellCheck, PowerShell parser, PSScriptAnalyzer, no em dashes) and `npm test`
  (Pester plus the Linux launcher shell tests). `.ci-local` lists the same commands; CI runs them.

## Rules
- Branch and pull request to `main`, never commit to `main` directly. Run the checks before pushing.
- No em dashes anywhere (the lint fails on them).
- Never commit tokens, `*.local.json`, `*.local.conf` or logs.
- The repo is meant to be public: no internal hostnames, IPs, names or tooling in files, commits or PR text.
