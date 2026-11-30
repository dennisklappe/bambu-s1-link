# Contributing

Thanks for helping. The most useful thing right now is testing on real hardware: nothing has run on Windows yet,
and no real scanner has been tried.

## Testing on your hardware

1. Follow [docs/setup.md](docs/setup.md).
2. Run the parts of [docs/test-plan.md](docs/test-plan.md) you can: the webcam test (part B) needs only two Windows
   PCs and any USB webcam, the hotspot test (part C) needs a phone hotspot, part D needs a scanner.
3. Open a [tested hardware report](https://github.com/dennisklappe/bambu-s1-link/issues/new?template=tested-hardware.yml),
   also when it failed. A failure with logs is worth more than "works for me".

## Reporting a bug

Open a [bug report](https://github.com/dennisklappe/bambu-s1-link/issues/new?template=bug-report.yml) with the log
lines around the error. Where the logs are: [docs/troubleshooting.md](docs/troubleshooting.md#reading-the-logs).
Remove your token, Tailscale names and IP addresses before you paste.

For a security problem, do not open an issue: see [SECURITY.md](SECURITY.md).

## Changing code

- Fork, make a branch, open a pull request against `main`. Keep a pull request to one change.
- Run the checks before you push (Linux x86_64, needs Node and curl; the tools are downloaded and checksummed):

  ```sh
  npm ci
  npm run typecheck
  npm test
  ```

- Add or update tests in `tests/` for what you change. CI runs the same commands.
- Update the docs in `docs/` when behaviour, config keys or ports change.

## Conventions

- PowerShell must run on Windows PowerShell 5.1 as well as PowerShell 7. The lint checks 5.1 syntax.
- Shell scripts are bash and must pass ShellCheck.
- No em dashes (the long dash) anywhere in the repo, the lint fails on them. Use a comma, colon, brackets or a
  full stop.
- Plain, short sentences in docs. Say what is tested and what is not.
- Never commit a real token, config file (`*.local.json`, `*.local.conf`) or log.

## Code of conduct

Be kind. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
