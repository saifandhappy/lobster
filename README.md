# mmm lobster

Search for a movie, TV show, or anime from your terminal, choose a result, and play it with mpv. Series open a season and episode picker, and anime supports switching between Sub and Dub audio. Lobster also supports downloads, subtitles, and optional watch history.

## Install

### Windows

Open PowerShell and run the following commands. The installer uses WinGet for missing copies of Git for Windows, Python, fzf, mpv, and FFmpeg. If WinGet is unavailable, it can use an existing Scoop installation with the required packages available. If WinGet cannot install FFmpeg, the installer downloads the official essentials build.

```powershell
$folder = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString('N')))
$installer = Join-Path $folder.FullName 'install-lobster.ps1'
Invoke-WebRequest 'https://raw.githubusercontent.com/saifandhappy/lobster/main/install.ps1' -OutFile $installer -UseBasicParsing -ErrorAction Stop
powershell -NoProfile -ExecutionPolicy Bypass -File $installer
Remove-Item -LiteralPath $installer
Remove-Item -LiteralPath $folder.FullName
```

Open a new terminal and run `lobster`. For a local checkout, run `powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1` from its root. Use `-InstallDir` for a custom install location, `-NoPath` to manage PATH yourself, or `-SkipDependencies` if you manage playback tools yourself.

### macOS and Linux

```sh
(
  set -e
  work=$(mktemp -d)
  trap 'rm -f "$work/install.sh"; rmdir "$work"' EXIT
  url=https://raw.githubusercontent.com/saifandhappy/lobster/main/install.sh
  if command -v curl >/dev/null; then
    curl -qfsSL "$url" -o "$work/install.sh"
  else
    wget -O "$work/install.sh" "$url"
  fi
  sh "$work/install.sh" --add-path
)
```

Open a new terminal after setup. The `--add-path` option appends one labeled PATH line to a regular Bash, Zsh or sh startup file when needed. Omit it to manage PATH yourself. Uninstall leaves this shared PATH entry in place.

From a local checkout, run `sh install.sh --add-path`. The installer uses an existing Homebrew installation on macOS and apt, dnf, pacman, zypper, or apk on Linux to install missing tools. With another package manager, install Python 3.8+, curl, fzf, mpv, and FFmpeg yourself, and run `sh install.sh --skip-deps`.

Only legacy providers require GNU sed on macOS. The standalone download needs curl or wget for its first step. The default command is `~/.local/bin/lobster`. If your shell cannot find it, add `export PATH="$HOME/.local/bin:$PATH"` to your shell profile. Set `LOBSTER_PREFIX` to an absolute path before installation to choose another prefix.

## Update and uninstall

Run `lobster-update` or `lobster --update` to update. Run `lobster-uninstall` to uninstall. These commands work on Windows, macOS, and Linux.

Windows also installs `update.ps1` next to `uninstall.ps1`. If you chose a custom directory, run the scripts from that location. The repository includes standalone `update.ps1`, `uninstall.ps1`, `update.sh`, and `uninstall.sh` entry points. Updates fetch this fork's `main` branch. Uninstall preserves settings, history, downloads, and shared dependencies. If you previously installed an upstream Lobster package, use your original package manager to remove it if it still takes precedence on PATH.

### Upgrades and recovery

If an old installer points at the former GitHub account or reports a 404, run the current installer once using the same prefix or Windows install directory. It recognizes the old 5.0 ownership marker and preserves settings and history. Use the same dependency option as before.

Updates validate the staged scripts and run a version check before activation. To restore the previous application payload, run `lobster-update --rollback` on Unix or `lobster-update -Rollback` on Windows. Both keep the current installer and launcher so future updates continue to work. You can also use `lobster --update --rollback`.

Downloaded updates check each runtime file against `release.sha256`. To pin an update, set `LOBSTER_MANIFEST_SHA256` to a trusted, independently obtained lowercase SHA-256 digest of that manifest. An unpinned manifest detects mismatched downloads but still trusts GitHub and the branch. The initial installer itself must come from a trusted source. Local checkout installations use the supplied files directly.

## Watch or download

```sh
lobster "The General"
lobster --anime "Cowboy Bebop"
lobster --anime --dub "Cowboy Bebop"
lobster --recent tv
lobster --recent anime
lobster --trending
lobster --provider archive --json "Night of the Living Dead"
lobster --download "./My Movies" --no-subs "The General"
```

Use the arrow keys and Enter to choose a title. Shift+Left goes back in the catalog, season/audio, and episode menus. After an episode, choose **Next episode**, **Replay episode**, **Switch to Dub** / **Switch to Sub** (for anime), **Search**, or **Exit**. For an interactive category and search prompt, run `lobster` with no arguments.

| Option | Effect |
| --- | --- |
| `-a, --anime` | Search and watch anime with switchable Sub and Dub audio. |
| `--sub` / `--dub` | Choose Japanese audio with subtitles (`--sub`, default) or English dubbed audio (`--dub`) for anime. |
| `-p, --provider NAME` | Select a provider (`auto`, `cineruv`, `archive`, `vidsrc`, `anime`, or `miruro`). The default is `auto`. |
| `-r, --recent [movies\|tv\|anime]` | Browse recent movies, TV shows, or anime. |
| `-t, --trending` | Browse popular movies and shows, or trending anime with `--anime`. |
| `-q, --quality HEIGHT` | Prefer a video height, such as `720`, when the provider offers variants. |
| `-l, --language NAME` / `-n, --no-subs` | Choose a subtitle language, or turn off external subtitles. |
| `-j, --json` | Print the selected provider's source and subtitle metadata to standard output. |
| `-d, --download [DIRECTORY]` | Save the selection as an MKV using FFmpeg. Omit the directory at the end of the command to use the current directory. |
| `-c, --continue` / `--clear-history` | Resume a saved title, or delete the saved watch history. |
| `-i, --image-preview` | Show posters in fzf with chafa or ueberzugpp. |
| `--rofi` | Use a graphical selection menu with rofi. |
| `-s, --syncplay` / `--discord` | Use Syncplay, or publish the current title to a running Discord client. |
| `-e, --edit` | Open the configuration file in your editor. |
| `-x, --debug` | Write a debug trace and print its temporary file path. |
| `-h, --help` / `-v, --version` | Show command help or the installed version. |

### Sources

The default `auto` search combines Internet Archive films and classic TV with the Cinemeta movie and series catalog. For a Cinemeta title, Lobster checks Cineruv for a stream matching the film or episode and tests a media segment before passing it to your player. If native streaming is unavailable, Lobster can offer to open VidSrc in your browser.

For anime, use `--anime` (or `--provider anime` / `--provider miruro`, or pick **Anime** from the interactive menu). Anime uses Miruro and lists available Sub and Dub episode counts per title. When both tracks are available, you can choose **Sub** or **Dub** before playback, pass `--sub` or `--dub` on the command line, or switch mid-episode from the post-playback menu while keeping your timestamp.

Choose `--provider archive` for direct media files, `--provider cineruv` for native HLS, `--provider anime` for Miruro anime, or `--provider vidsrc` for the browser player. Direct sources support local players, FFmpeg downloads, quality selection, and subtitles when supplied by the provider. When Cineruv supplies no captions, Lobster can look them up through the OpenSubtitles add-on. Browser entries expose a standalone `browser_url` and an iframe `embed_url` in JSON. The legacy `Vidcloud` and `UpCloud` options support compatible FlixHQ hosts configured with `base`.

### Configuration and history

Run `lobster --edit` to edit `~/.config/lobster/lobster_config.sh` (or `$XDG_CONFIG_HOME/lobster/lobster_config.sh`). On Windows this is the Git Bash home directory. These settings enable watch history, select English subtitles, and set the default anime audio preference.

```sh
history=true
player=mpv
subs_language=english
anime_mode=sub
```

With history enabled, quitting mpv partway through a video saves your place. Reaching the end or passing 90% completes a film or advances a series. Lobster reads existing tab-separated history under `~/.local/share/lobster/lobster_history.txt`, or the corresponding `XDG_DATA_HOME`. Use `lobster --continue` to pick up where you left off.

For entries saved by older versions, the default catalog asks you to choose the matching title and episode on the new source. Playback starts at the saved time, and the next history update records the new source.

## Development

After editing runtime files, regenerate checksums with `python3 scripts/manifest.py`. Run `python3 -m unittest discover -s tests` and `sh tests/unix-lifecycle.sh`. With mpv and FFmpeg on PATH, `python3 tests/cli-playback.py` uses a generated clip and a local HTTP server. On Windows, run `.\tests\windows-lifecycle.ps1`. Use `-CheckDefaultInstall` only on a disposable Windows machine, since it exercises dependency installation and user PATH changes.

## Project

Lobster is a fork of [justchokingaround/lobster](https://github.com/justchokingaround/lobster). The original [terminal showcase](https://github.com/justchokingaround/lobster/assets/44473782/d597335c-42a9-4e45-8948-122744aa5ca9) demonstrates the title picker. See [LICENSE](LICENSE) for license terms.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for local setup, tests, CI checks, and pull request conventions. Report security issues privately as described in [SECURITY.md](SECURITY.md).
