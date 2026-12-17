# Repository Guidelines

## Project Structure & Ownership

- `drydock` at the root is the whole tool: one bash script that launchd runs
  every hour through `brew services`. `tests/run.sh` tests it against stub
  `docker` and `df` commands in a throwaway home directory.
- The launchd job is defined by the formula's `service do` block, which
  `scripts/release/render-formula.sh` writes. The publish workflow pushes that
  rendered formula to `netspeedy/homebrew-tap`, and `make formula-check`
  installs the same output, so change the formula there and nowhere else. It
  refuses to run on a Mac that has drydock installed.
- Keep the schedule on `run_type :cron` (launchd's `StartCalendarInterval`).
  `StartInterval` misses any firing while the Mac sleeps; the calendar interval
  runs once on wake. The script, not launchd, decides whether a prune is due,
  from the stamps in `~/Library/Application Support/drydock/`.
- When behaviour, settings, defaults, what gets removed, log output or exit
  codes change, update the README's matching section and the formula's
  caveats in the same change.
- The mark, the README banner and the social card come from
  `scripts/readme/build_readme_hero.py` via `make readme-hero`. Change the
  generator, not the generated files. If the headline's words change, measure
  them again with `uv run scripts/readme/measure_headline.py`. GitHub has no API for
  the social preview, so the owner uploads `assets/drydock-social-card.png`
  under Settings, General, Social preview.

## Build, Lint, and Test Commands

- Lint the shell scripts and workflow YAML (needs shellcheck and yamllint):
  ```bash
  make lint
  ```
- Run the tests (macOS only; they rely on BSD `stat` and sparse files):
  ```bash
  make test
  ```
- Install the formula from a temporary local tap and check the launchd job it
  defines. It installs into this Mac's Homebrew and removes everything after:
  ```bash
  make formula-check
  ```
- Rebuild the banner and social card:
  ```bash
  make readme-hero
  ```

## Shell Style & Quality Rules

- `drydock` runs under `/bin/bash`, which is bash 3.2 on macOS. No associative
  arrays, `mapfile`, `${var,,}` or empty-array expansion under `set -u`.
- shellcheck clean. The script uses 4-space indents; the release scripts,
  copied from the other netspeedy repos, use 2.
- Every Docker call goes through `run_with_timeout`, and its output goes to
  `$RUN_OUT`, not a pipe. launchd never starts a second copy of a running job,
  so one hung call, or a plugin left holding a pipe, would stop every later run.
- Only prune an engine on this Mac (a `unix://` endpoint). The current context
  can point at another host, and a prune there takes its images and volumes.
- The scheduled path with nothing due must make no Docker call, so the hourly
  check doesn't wake Docker Desktop.
- Never prune a builder that isn't a running, local `docker-container` builder.
  Remote, Kubernetes and cloud builders can hold caches other people share.

## Workflow & Security Rules

- This repository is public, so every job runs on GitHub-hosted runners and
  never touches netspeedy infrastructure.
- Treat workflow changes as security-sensitive. Keep GitHub Actions permissions
  least-privilege and scoped to the jobs that need them. Pull requests validate
  code and packaging without access to release or publish credentials.
- Workflows commit and tag as `netspeedybot`
  (`45371234+netspeedybot@users.noreply.github.com`), and nobody commits or
  tags as `netspeedybot` by hand.
- `scripts/release/automated-only.sh` counts a commit as a bot's only when
  GitHub signed it as well as named it: the author email is one it lists,
  GitHub's commits API reports the commit verified, and GitHub's `web-flow`
  committed it, as on a squash merge. Anyone who can push can type a bot's
  email into a commit, so the email alone proves nothing. The script asks
  GitHub through `gh`, so its step needs `GH_TOKEN`, and a commit it gets no
  answer about counts as a person's. That script is byte-identical to the
  copies in the other netspeedy release repositories; change them together.
- Pull requests are squash-merged only. Merge commits and rebase merges are
  off in the repository settings, because both keep each commit's own author,
  which would let a commit naming Dependabot reach `main`.
- `feat:`, `fix:`, `perf:`, `revert:`, `deps:`, `build:`, `packaging:` and
  `release:` commits cut releases (`scripts/release/next-release.sh` decides);
  `docs:`, `ci:`, `chore:` and `test:` don't. Every release-bearing push to
  `main` tags a release candidate. Updates from Dependabot, Renovate and this
  repository's workflows are then promoted to stable on their own; a
  release-bearing change a person merged waits at the candidate until someone
  runs `Promote Release Candidate`. Only stable tags update the formula in `netspeedy/homebrew-tap`.

## Testing Expectations

- For changes to `drydock`: `make lint` and `make test`. Add a test when the
  change affects what gets pruned, when, or what's recorded afterwards.
- For changes to the formula, the tarball or the release scripts, also run
  `make formula-check`, and:
  ```bash
  bash scripts/release/next-release.sh
  bash scripts/release/generate-release-notes.sh "$(git describe --tags --abbrev=0 2>/dev/null || true)" HEAD /tmp/drydock-release-notes.md
  ```
- For banner changes, run `make readme-hero` twice and check the output is
  byte-identical.

## Commit & PR Rules

- Do not create commits unless the user explicitly asks for a commit in the
  current turn.
- Use conventional commit subjects such as `feat:`, `fix:`, `docs:`, `ci:`,
  `deps:`, `chore:` or `test:`, and pick the type for its release effect:
  workflow changes are `ci:` and banner changes are `docs:`.
- Keep changes focused by concern, and give a bug found along the way its own
  pull request.
