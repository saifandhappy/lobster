# Security Policy

## Reporting a vulnerability

Do not open a public issue for security problems. Report vulnerabilities privately through GitHub's private vulnerability reporting:

1. Open the [Security tab](https://github.com/saifandhappy/lobster/security) of the `saifandhappy/lobster` repository.
2. Select **Report a vulnerability**.
3. Describe the issue, the affected files or commands, and steps to reproduce it.

Include the affected version (`lobster --version`), your operating system, and any proof-of-concept details. Please keep the report private until a fix is released.

## Scope

Security reports are especially relevant for:

- **Installer scripts** (`install.sh`, `install.ps1`, `update.sh`, `update.ps1`, `uninstall.sh`, `uninstall.ps1`, `scripts/lifecycle.py`): unsafe file handling, privilege or PATH issues, command injection, and download or extraction flaws.
- **Update and rollback integrity**: verification of downloaded releases against `release.sha256`, the optional `LOBSTER_MANIFEST_SHA256` pin, staged validation before activation, and rollback behavior. An unpinned manifest detects mismatched downloads but still trusts GitHub and the branch, and local checkout installations use the supplied files directly.
- **The CLI** (`lobster.sh`, `lobster_sources.py`, `lobster_runtime.py`): command injection, unsafe handling of provider metadata, subtitle or download paths, and local file or history handling.

Vulnerabilities in third-party tools (mpv, FFmpeg, fzf, Python) or in the external providers Lobster queries should be reported to those projects.

## Supported versions

Security fixes target the current `main` branch of this fork. Run `lobster --update` to get the latest release.
