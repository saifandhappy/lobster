#!/usr/bin/env python3
"""Install a coherent Lobster release and dispatch its Unix launchers."""

import contextlib
import errno
import fcntl
import os
import shutil
import sys
import tempfile
from pathlib import Path


COMMANDS = ("lobster", "lobster-update", "lobster-uninstall")
LAUNCHER = "../lib/lobster/current/lifecycle.py"
OWNER = "saifandhappy/lobster installer v1\n"
FILES = (
    "lobster.sh", "lobster_sources.py", "lobster_runtime.py", "lobster-progress.lua",
    "install.sh", "update.sh", "uninstall.sh",
)


def owned(directory):
    marker = directory / ".owner"
    return (directory.is_dir() and not directory.is_symlink()
            and marker.is_file() and not marker.is_symlink() and marker.read_text() == OWNER)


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
    if not name.startswith("release-") or "/" in name or not owned(app / name):
        raise ValueError(f"Unrecognized release link at {current}")
    return app / name


def check_commands(prefix):
    for name in COMMANDS:
        path = prefix / "bin" / name
        if os.path.lexists(path) and not (path.is_symlink() and os.readlink(path) == LAUNCHER):
            raise ValueError(f"A different file occupies {path}. Move it or choose another LOBSTER_PREFIX.")


def unused_releases(app, current=None):
    for directory in app.glob("release-*"):
        if directory == current or not owned(directory):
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
    for name in (*FILES, "lifecycle.py", ".owner"):
        path = directory / name
        if path.is_file() or path.is_symlink():
            path.unlink()
    if not any(directory.iterdir()):
        directory.rmdir()


def install(prefix, source):
    app = prefix / "lib" / "lobster"
    bin_dir = prefix / "bin"
    app.parent.mkdir(parents=True, exist_ok=True)
    files = [source / name for name in FILES] + [source / "scripts" / "lifecycle.py"]
    for path in files:
        if not path.is_file():
            raise ValueError(f"Incomplete Lobster source tree: missing {path.name}")
    check_commands(prefix)
    with installation_lock(app, exclusive=True, create=not os.environ.get("LOBSTER_REQUIRE_INSTALLED")):
        check_commands(prefix)
        if os.path.lexists(app / "current"):
            installed_release(app)
        bin_dir.mkdir(parents=True, exist_ok=True)
        release = Path(tempfile.mkdtemp(prefix="release-", dir=str(app)))
        pending = app / (".activate-" + release.name)
        try:
            for path in files:
                shutil.copyfile(path, release / path.name)
            (release / "lifecycle.py").chmod(0o755)
            (release / ".owner").write_text(OWNER)
            pending.symlink_to(release.name)
            os.replace(pending, app / "current")
        except BaseException:
            if pending.is_symlink():
                pending.unlink()
            # A signal can arrive immediately after a successful activation.
            if not (app / "current").is_symlink() or os.readlink(app / "current") != release.name:
                shutil.rmtree(release)
            raise
        for name in COMMANDS:
            path = bin_dir / name
            if not path.is_symlink():
                path.symlink_to(LAUNCHER)
        for retired in unused_releases(app, release):
            remove_release(retired)
    print(f"Installed Lobster at {bin_dir / 'lobster'}")
    if str(bin_dir) not in os.environ.get("PATH", "").split(os.pathsep):
        import shlex
        print(f"Add this to your shell profile: export PATH={shlex.quote(str(bin_dir))}:\"$PATH\"")


def dispatch(prefix, name, args):
    app = prefix / "lib" / "lobster"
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
    except (OSError, ValueError) as exc:
        sys.exit(f"lobster: {exc}")
