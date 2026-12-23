#!/usr/bin/env python3
"""Install a coherent Lobster release and dispatch its Unix launchers."""

import contextlib
import errno
import fcntl
import os
import shlex
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


COMMANDS = ("lobster", "lobster-update", "lobster-uninstall")
LAUNCHER = "../lib/lobster/current/lifecycle.py"
OWNER = "saifandhappy/lobster installer v1\n"
LEGACY_OWNER = "misterrre/lobster installer v1\n"
FILES = (
    "lobster.sh", "lobster_sources.py", "lobster_runtime.py", "lobster-progress.lua",
    "install.sh", "update.sh", "uninstall.sh",
)


def owned(directory):
    marker = directory / ".owner"
    return (directory.is_dir() and not directory.is_symlink()
            and marker.is_file() and not marker.is_symlink() and marker.read_text() in (OWNER, LEGACY_OWNER))


@contextlib.contextmanager
def installation_lock(app, exclusive, create=False):
    if create and not os.path.lexists(app):
        # Publish the directory with its lock file already present.
        with tempfile.TemporaryDirectory(prefix=".lobster-", dir=str(app.parent)) as temp:
            new_app = Path(temp) / "lobster"
            new_app.mkdir()
            (new_app / ".owner").write_text(OWNER)
            try:
                new_app.rename(app)
            except OSError as exc:
                if exc.errno not in (errno.EEXIST, errno.ENOTEMPTY):
                    raise
    if not owned(app):
        raise ValueError(f"No managed Lobster installation at {app}. Check LOBSTER_PREFIX.")
    # Darwin and network filesystems can restrict exclusive read-only locks.
    # All locks are on writable, regular marker files.
    with (app / ".owner").open("r+b") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH)
        if not os.fstat(lock.fileno()).st_nlink:
            raise ValueError("The installation was removed concurrently. Retry the command.")
        yield


def installed_release(app):
    current = app / "current"
    if not current.is_symlink():
        raise ValueError(f"Missing release link at {current}. Rerun install.sh.")
    name = os.readlink(current)
    return checked_release(app, name)


def checked_release(app, name):
    if not name.startswith("release-") or "/" in name or not owned(app / name):
        raise ValueError(f"Unrecognized release in {app}")
    return app / name


def check_commands(prefix):
    for name in COMMANDS:
        path = prefix / "bin" / name
        if os.path.lexists(path) and not (path.is_symlink() and os.readlink(path) == LAUNCHER):
            raise ValueError(f"A different file occupies {path}. Move it or choose another LOBSTER_PREFIX.")


def unused_releases(app, current=None, previous=None):
    for directory in app.glob("release-*"):
        if directory in (current, previous) or not owned(directory):
            continue
        fd = os.open(str(directory / ".owner"), os.O_RDWR)
        try:
            # A running session can still need its Python and Lua helpers.
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(fd)
            if current is None:
                raise ValueError("Close running Lobster sessions and retry uninstall.")
            continue
        os.close(fd)
        yield directory


def remove_release(directory):
    for name in (*FILES, "lifecycle.py", ".owner", ".previous", ".skip-deps"):
        path = directory / name
        if path.is_file() or path.is_symlink():
            path.unlink()
    if not any(directory.iterdir()):
        directory.rmdir()


def validate(release):
    for name in (*FILES, "lifecycle.py"):
        path = release / name
        if not path.stat().st_size:
            raise ValueError(f"Empty release file: {name}")
        if name.endswith(".py"):
            compile(path.read_bytes(), name, "exec")
        elif name.endswith(".sh"):
            subprocess.run(["/bin/sh", "-n", str(path)], check=True, timeout=10)
    result = subprocess.run(["/bin/sh", str(release / "lobster.sh"), "--version"],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                            check=True, timeout=10)
    if not result.stdout.startswith(b"Lobster Version: "):
        raise ValueError("Release did not report its version")


def install(prefix, source):
    app = prefix / "lib" / "lobster"
    bin_dir = prefix / "bin"
    app.parent.mkdir(parents=True, exist_ok=True)
    check_commands(prefix)
    create = source is not None and not os.environ.get("LOBSTER_REQUIRE_INSTALLED")
    with installation_lock(app, exclusive=True, create=create):
        check_commands(prefix)
        legacy = (app / ".owner").read_text() == LEGACY_OWNER
        previous = installed_release(app) if legacy or os.path.lexists(app / "current") else None
        rollback = source is None
        if rollback:
            if not previous or not (previous / ".previous").is_file():
                raise ValueError("No previous Lobster release is available.")
            source = checked_release(app, (previous / ".previous").read_text())
        # Use the current launcher for a restored payload, including pre-rename versions.
        launcher = Path(__file__).resolve() if rollback else source / "scripts" / "lifecycle.py"
        files = [(launcher.parent if rollback and name in ("install.sh", "update.sh", "uninstall.sh")
                  else source) / name for name in FILES] + [launcher]
        for path in files:
            if not path.is_file() or path.is_symlink():
                raise ValueError(f"Incomplete Lobster source tree: missing {path.name}")
        bin_dir.mkdir(parents=True, exist_ok=True)
        release = Path(tempfile.mkdtemp(prefix="release-", dir=str(app)))
        pending = app / (".activate-" + release.name)
        created = []
        try:
            for path in files:
                shutil.copyfile(path, release / path.name)
            (release / "lifecycle.py").chmod(0o755)
            (release / ".owner").write_text(OWNER)
            validate(release)
            if previous:
                (release / ".previous").write_text(previous.name)
            if (rollback and (previous / ".skip-deps").exists()) or os.environ.get("LOBSTER_SKIP_DEPS") == "1":
                (release / ".skip-deps").touch()
            for name in COMMANDS:
                path = bin_dir / name
                if not path.is_symlink():
                    path.symlink_to(LAUNCHER)
                    created.append(path)
            pending.symlink_to(release.name)
            os.replace(pending, app / "current")
        except BaseException:
            if pending.is_symlink():
                pending.unlink()
            # A signal can arrive immediately after a successful activation.
            if not (app / "current").is_symlink() or os.readlink(app / "current") != release.name:
                for path in created:
                    if path.is_symlink() and os.readlink(path) == LAUNCHER:
                        path.unlink()
                shutil.rmtree(release)
            raise
        for retired in unused_releases(app, release, previous):
            remove_release(retired)
        if legacy:
            # Publish the new lock inode last. Waiters on the old inode check st_nlink.
            with tempfile.TemporaryDirectory(dir=str(app)) as temp:
                marker = Path(temp) / ".owner"
                marker.write_text(OWNER)
                os.replace(marker, app / ".owner")
    print(f"Installed Lobster at {bin_dir / 'lobster'}")
    if not rollback:
        configure_path(bin_dir)


def configure_path(bin_dir):
    # Only the explicitly requested --add-path mode appends to a startup file.
    home = Path.home()
    shell = Path(os.environ.get("SHELL", "sh")).name
    profile = {"zsh": ".zshrc", "bash": ".bashrc", "sh": ".profile"}.get(shell)
    if shell == "bash" and sys.platform == "darwin":
        profile = next((p for p in (".bash_profile", ".bash_login", ".profile")
                        if (home / p).exists()), ".bash_profile")
    brew = os.environ.get("LOBSTER_BREW_BIN")
    if str(bin_dir) in os.environ.get("PATH", "").split(os.pathsep) and not brew:
        return
    paths = [str(bin_dir)]
    if brew in ("/opt/homebrew/bin", "/usr/local/bin"):
        paths.append(brew)
    command = 'export PATH=' + shlex.quote(":".join(paths)) + ':"$PATH"'
    if os.environ.get("LOBSTER_ADD_PATH") == "1" and profile:
        path = home / profile
        if not path.is_symlink() and (not path.exists() or path.is_file()):
            line = command + "  # Lobster PATH"
            try:
                with path.open("a+", encoding="utf-8") as stream:
                    stream.seek(0)
                    if line not in stream.read().splitlines():
                        stream.write("\n" + line + "\n")
                print(f"Open a new terminal to use lobster ({path}).")
                return
            except (OSError, UnicodeError) as exc:
                print(f"Could not configure {path}: {exc}", file=sys.stderr)
    print(f"Add this to your shell profile: {command}")


def dispatch(prefix, name, args):
    app = prefix / "lib" / "lobster"
    if (name == "lobster-update" and args == ["--rollback"]) or (
            name == "lobster" and args == ["--update", "--rollback"]):
        return install(prefix, None)
    with installation_lock(app, exclusive=(name == "lobster-uninstall")):
        release = installed_release(app)
        if name == "lobster-uninstall":
            if args:
                raise ValueError("Usage: lobster-uninstall")
            check_commands(prefix)
            # Check every release before removing any files.
            retired = list(unused_releases(app))
            for cmd in COMMANDS:
                path = prefix / "bin" / cmd
                if path.is_symlink():
                    path.unlink()
            (app / "current").unlink()
            for directory in retired:
                remove_release(directory)
            if set(app.iterdir()) == {app / ".owner"}:
                (app / ".owner").unlink()
                app.rmdir()
            print("Uninstalled Lobster. Your configuration and watch history were preserved.")
            return
        os.environ["LOBSTER_PREFIX"] = str(prefix)
        if name == "lobster-update" or args[:1] in (["-u"], ["-U"], ["--update"]):
            if name == "lobster":
                args = args[1:]
            if (release / ".skip-deps").is_file() and "--skip-deps" not in args:
                args.append("--skip-deps")
            script, args = "install.sh", ["--update"] + args
        else:
            script = "lobster.sh"
        # Keep this release while the process uses it. The next update can
        # reclaim unused releases. Close the parent lock automatically at exec.
        with (release / ".owner").open("r+b") as marker:
            # The shell uses low file descriptors for logging and menu I/O.
            lease = fcntl.fcntl(marker, fcntl.F_DUPFD, 10)
            fcntl.flock(lease, fcntl.LOCK_SH)
        os.set_inheritable(lease, True)
        os.execv("/bin/sh", ["sh", str(release / script), *args])


def main():
    launcher = Path(sys.argv[0])
    if launcher.name in COMMANDS:
        dispatch(launcher.absolute().parent.parent.resolve(), launcher.name, sys.argv[1:])
    else:
        prefix = Path(os.environ.get("LOBSTER_PREFIX") or Path.home() / ".local")
        if not prefix.is_absolute():
            raise ValueError("LOBSTER_PREFIX must be an absolute path")
        install(prefix.resolve(), Path(sys.argv[1]))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, SyntaxError, subprocess.SubprocessError) as exc:
        sys.exit(f"lobster: {exc}")
