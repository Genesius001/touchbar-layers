# Contributing

Thanks for helping! Issues and pull requests are welcome, especially new tile types, other AI providers and testing on other Touch Bar Macs.

## Before you open a pull request

- Keep one change per pull request. Small, focused PRs get reviewed and merged much faster.
- Run the tests and the build locally:
  ```bash
  node --test test/*.test.mjs
  for f in scripts/*.sh; do bash -n "$f"; done
  ./scripts/build-app.sh
  ```
- New logic goes in `lib/` as pure functions with tests in `test/`.
- New features that change what users see by default should be opt-in.
- Do not read the Keychain or touch tokens: the project only reads local usage data.

CI runs on every pull request. For first-time contributors a maintainer has to approve the run, so it can take a little while.

## Reporting bugs

Use the bug report form and include your Mac model, Intel or Apple Silicon, and macOS version. Questions and ideas go to Discussions. Security problems: see [SECURITY.md](SECURITY.md).
