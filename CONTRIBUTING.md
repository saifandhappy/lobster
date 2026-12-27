# Contributing

Lobster is a fork of [justchokingaround/lobster](https://github.com/justchokingaround/lobster), maintained at [saifandhappy/lobster](https://github.com/saifandhappy/lobster) and licensed under the GNU General Public License v2.0 (see [LICENSE](LICENSE)). Contributions are welcome through issues and pull requests against this fork's `main` branch.

## Run from a checkout

Install directly from your working tree instead of downloading a release:

- macOS and Linux: `sh install.sh --skip-deps` (add `--add-path` to append the install's `bin` directory to your shell profile).
- Windows PowerShell: `powershell -File .\install.ps1 -SkipDependencies` (add `-NoProfile -ExecutionPolicy Bypass` if your execution policy blocks local scripts, and `-InstallDir` or `-NoPath` as needed).

`--skip-deps` and `-SkipDependencies` install the files from the checkout and expect Python 3.8+, curl, fzf, mpv, and FFmpeg to already be available. On Unix, `LOBSTER_PREFIX` selects the install prefix (default `~/.local`). The installer copies the runtime files into a release directory, so re-run it after editing files in the checkout.

After changing any runtime file listed in `scripts/manifest.py`, regenerate `release.sha256` with `python3 scripts/manifest.py` and include the updated manifest in the same pull request.

## Tests

Run the tests from the repository root:

```sh
python -m unittest discover -s tests -p 'test*.py'
sh tests/unix-lifecycle.sh
python3 tests/cli-playback.py
```

- `python -m unittest discover -s tests -p 'test*.py'` runs the provider and CLI regression tests. Use `python3` instead of `python` on Unix. The CLI tests install into a temporary prefix, so they work on Windows and Unix.
- `sh tests/unix-lifecycle.sh` exercises the Unix install, update, rollback, and uninstall entry points in a temporary prefix with a fixture release.
- `python3 tests/cli-playback.py` exercises the installed CLI with real mpv and FFmpeg against a local HTTP fixture, covering playback, downloads, subtitles, history, and resume. mpv and FFmpeg must be on `PATH`.
- On Windows, run `.\tests\windows-lifecycle.ps1` to exercise the PowerShell install, update, rollback, and uninstall flow. Use `-CheckDefaultInstall` only on a disposable machine, since it installs dependencies and changes user PATH.

## CI checks

Pull requests run these GitHub Actions workflows:

- **lobster checks** (`.github/workflows/lobster.yml`): Shellcheck and Shfmt on `lobster.sh` (`SHELLCHECK_OPTS=-s sh -o all -e 2250`, `SHFMT_OPTS=-i 4 -ci -d`) and an executable-bit check on `lobster.sh`.
- **Version Bump** (`.github/workflows/version.yml`): when `lobster.sh` changes, the diff against `origin/main` must update `LOBSTER_VERSION`.
- **markdown checks** (`.github/workflows/markdown.yml`): dead-link checking and trailing-whitespace detection for Markdown files.
- **Platform tests** (`.github/workflows/platforms.yml`): lifecycle, install, playback, and provider tests on Ubuntu, macOS, and Windows.
- **semantic pr title** (`.github/workflows/title.yml`): validates the pull request title.

The `inverse-lobster.yml` and `inverse-md.yml` workflows report the conditional checks as not required when their paths are untouched.

## Pull requests

- Use a conventional pull request title, such as `fix: ...`, `feat: ...`, `ci: ...`, or `docs: ...`. The semantic PR title check requires a type prefix.
- Keep each pull request focused, and describe what changed and how you tested it.
- When you modify `lobster.sh`, bump `LOBSTER_VERSION` in the same pull request.
- When you modify any file listed in `scripts/manifest.py`, run `python3 scripts/manifest.py` and commit the regenerated `release.sha256`.
- Keep shell code compatible with POSIX `sh`, use the existing 4-space indentation, and keep `lobster.sh` executable.
- Avoid trailing whitespace in Markdown files, and make sure links resolve.

## License and contribution terms

Lobster is distributed under the GNU General Public License, version 2.0; see [LICENSE](LICENSE) for the full terms. By submitting a contribution, you agree to license it under GPL-2.0. Preserve the existing copyright and license notices, and keep derivative works under the same license. There is no separate contributor license agreement.
