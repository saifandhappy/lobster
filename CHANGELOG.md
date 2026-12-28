# Changelog

All notable changes to this fork are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

This repository is a fork of [justchokingaround/lobster](https://github.com/justchokingaround/lobster).
History before December 2026 belongs to the upstream project. The fork's changes since diverging
(versions 5.0.0 through 5.1.1, December 2026) are summarized under the current release below.

## [5.1.2] - 2026-12-27

### Fixed

- Playback no longer freezes when a host stops responding. mpv 0.42 reads streams through a new libcurl backend that ignores `--network-timeout`, so Lobster turns that backend off where it exists and reconnects after 10 seconds of silence.
- mpv buffers 4 seconds before starting and after running dry, which replaces frequent short stalls on slow hosts with fewer interruptions.
- `lobster` starts about 3 seconds faster on Windows. The launcher runs Git Bash directly instead of starting Windows PowerShell first.

## [5.1.1] - 2026-12-24

### Added

- Anime support through Miruro: `--anime` / `-a`, `--provider anime` or `miruro`, an **Anime** category in the interactive menu, `--recent anime`, and `--trending` with anime. Titles list available Sub and Dub episode counts, `--sub` / `--dub` (or `anime_mode` in the config) choose the default audio, and the post-playback menu can switch between Sub and Dub while keeping the timestamp. Anime HLS streams handle separate audio renditions, and dub downloads skip external subtitles unless a subtitle language is explicitly set.
- Cross-platform installers: `install.sh` for macOS and Linux and `install.ps1` for Windows.
  - `install.sh` installs missing `curl`, `fzf`, `mpv`, `ffmpeg`, and Python 3.8+ with Homebrew on macOS or apt-get, dnf, pacman, zypper, or apk on Linux; accepts `--skip-deps`, `--add-path`, and `--update`; and installs to `LOBSTER_PREFIX` (default `~/.local`).
  - `install.ps1` installs missing Git for Windows, Python, fzf, mpv, and FFmpeg with WinGet, falls back to an existing Scoop installation, and supports `-InstallDir`, `-NoPath`, and `-SkipDependencies`.
- Windows FFmpeg fallback: when WinGet and Scoop cannot install FFmpeg, `install.ps1` downloads the official Gyan.dev essentials build, verifies its published SHA-256 checksum, resolves the latest GyanD/codexffmpeg release asset through the GitHub API with a gyan.dev fallback, copies the binaries into `%LOCALAPPDATA%\Programs\ffmpeg\bin`, and adds that directory to the user PATH.
- Update and uninstall commands: `lobster-update`, `lobster-uninstall`, and `lobster --update` on Unix and Windows (`lobster-update.cmd`, `lobster-uninstall.cmd`), plus standalone `update.sh`, `uninstall.sh`, `update.ps1`, `uninstall.ps1`, and `windows-run.ps1`. Releases are installed into versioned directories with atomic activation, locking, and cleanup of unused releases; uninstall preserves settings, history, downloads, and shared dependencies.
- Rollback support: `lobster-update --rollback` on Unix, `lobster-update -Rollback` on Windows, and `lobster --update --rollback` restore the previous application payload while keeping the current installer and launcher.
- `release.sha256` integrity manifest and `scripts/manifest.py` generator. Downloaded installs and updates verify each runtime file against the manifest, and `LOBSTER_MANIFEST_SHA256` can pin a trusted manifest digest.
- `--clear-history` / `--delete-history` to clear saved viewing history.
- `lobster-progress.lua`, an mpv script that records playback position for history.
- Lifecycle, CLI, and provider test suites: `tests/unix-lifecycle.sh`, `tests/windows-lifecycle.ps1`, `tests/cli-playback.py`, `tests/test_cli.py`, and `tests/test_sources.py`, plus a Platform tests GitHub Actions workflow for Ubuntu, macOS, and Windows.

### Changed

- `lobster.sh` was rewritten around `lobster_sources.py` (catalog, source resolution, subtitles) and `lobster_runtime.py` (history, Discord presence, download filenames). Movie and TV playback was restored through Internet Archive, Cinemeta/Cineruv, and VidSrc browser fallback, while legacy Vidcloud/UpCloud (FlixHQ) support remains available.
- `--provider` now selects catalog and stream providers (`auto`, `cineruv`, `archive`, `vidsrc`, `anime`, `miruro`) in addition to legacy Vidcloud/UpCloud; `--quality` prefers a video height when the source offers quality choices; `--debug` writes a trace to a temporary file printed on stderr; `--version` and `--help` exit without loading configuration.
- Browser entries in JSON expose a standalone `browser_url` alongside the iframe `embed_url`.
- History entries saved by older versions prompt to match the title and episode in the new catalog, resume at the saved time, and replace the old entry with the new source ID.
- Command-line category flags (`--anime`, `--dub`, `--recent anime`) override a configured default provider, an explicit `--provider` always wins, `--sub`/`--dub` on resume only changes audio, and `--recent anime` with a non-auto provider reports an error.
- `--no-subs` now disables subtitles in mpv (`sid=no`) and VLC (`--no-spu`).
- Download filenames are sanitized for portable media names: invalid characters are replaced, Windows reserved names are prefixed, trailing dots and spaces are removed, and names are limited to 248 UTF-8 bytes.
- The rofi picker supports Shift+Left/Shift+Right navigation and back navigation.
- FFmpeg downloads apply `-extension_picky 0` only to HLS (`.m3u8`) inputs, not direct or local files.
- Windows installer improvements: Python detection through `py.exe`, WinGet-to-Scoop fallback, PATH management only when it was previously added, staged script validation (PowerShell parser, Python compile, `sh -n`, version smoke test) before activation, restoration of launchers and PATH on failure, and an uninstall wrapper that leaves the batch context before deleting itself.
- Unix installer improvements: `--add-path` appends one labeled PATH line to a Bash, Zsh, or sh startup file when needed, Homebrew is detected in `/opt/homebrew/bin` or `/usr/local/bin`, `gnu-tar` is installed for standalone downloads, and `--skip-deps` propagates to updates.
- Upgrade and rollback behavior: legacy 5.0 installations (`misterrre/lobster` owner marker) migrate in place; failed updates leave the previous release active; rollback restores the previous payload while keeping the current installer and launcher; `--add-path` is idempotent.
- Removed the Nix flake (`flake.nix`, `flake.lock`, `default.nix`) and Homebrew formula (`homebrew/lobster.rb`); the README was rewritten for the fork.
- CI: the Platform tests workflow exercises lifecycle scripts, the default `install.sh` dependency installation, installed CLI playback, and provider regressions; GitHub Actions versions were refreshed; the stale `lobster-platform-tests` branch trigger was removed; Platform tests run on the install/playback fix branch and were retriggered after a macOS runner cancellation.

### Fixed

- Subtitles: when Cineruv supplies no captions, Lobster looks them up through the OpenSubtitles add-on; ISO-639 language code mapping was expanded; subtitle outages and malformed OpenSubtitles payloads no longer interrupt resolution; archive subtitle matching respects episode boundaries (`S01E1` does not match `S01E10`).
- Playback state: resume history matches both season and episode (and anime `mr-` IDs); provider compatibility is checked before network requests; saved titles unavailable with the selected provider report a clear error; Miruro episode counts fall back to the media's episode count; malformed URLs are handled safely; syncplay invocation was fixed; the season/episode picker shows the previous episode during history migration; `lobster-progress.lua` writes progress in binary mode.
- Archive and Cinemeta: archive resolution probes the first four ranked files and reports unavailable video files instead of returning a dead link; Cinemeta hides unreleased titles and future episodes and sorts movies and series by release date; video probing recognizes additional container signatures (mdat/moov, RIFF, OggS, MPEG-PS, M2TS); missing poster URLs fall back to `-`.
- Legacy FlixHQ requests fall back to the new `base_fallback` mirror and stick to the working host for the rest of the session (#317).
- The poster/thumbnail cache persists across runs in `${XDG_CACHE_HOME:-$HOME/.cache}/lobster-images`, and starting a new search no longer clears cached posters.
- `hxunent` falls back to `cat` instead of `tee /dev/null`, and legacy search results are HTML-decoded.
