"""Run the installed commands with isolated config, catalog, picker and player."""
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[1]


class InstalledCLI(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = root = Path(scratch.name).resolve() if os.name == "nt" else Path(scratch.name)
        prefix = root / "install prefix"
        self.log = root / "trace"
        self.hist = root / "data/lobster/lobster_history.txt"
        self.hist.parent.mkdir(parents=True)
        self.config = root / "config/lobster/lobster_config.sh"
        self.config.parent.mkdir(parents=True)
        env = dict(os.environ, HOME=root.as_posix(), XDG_DATA_HOME=(root / "data").as_posix(),
                   XDG_CONFIG_HOME=(root / "config").as_posix(), TRACE=self.log.as_posix(),
                   FIXTURES=root.as_posix(), REAL_PYTHON=Path(sys.executable).as_posix(),
                   LOBSTER_PREFIX=str(prefix), SHELL="/bin/sh")
        if os.name == "nt":
            for name in ("TMPDIR", "TEMP", "TMP"):
                env[name] = root.as_posix()
            # Git Bash converts POSIX paths for native programs unless disabled.
            env.pop("MSYS_NO_PATHCONV", None)
            env.pop("MSYS2_ARG_CONV_EXCL", None)
        self.env = env
        if os.name == "nt":
            self.install = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                            "-File", str(REPO / "install.ps1"), "-InstallDir", str(prefix),
                            "-NoPath", "-SkipDependencies"]
            self.cli = prefix / "lobster.cmd"
        else:
            self.install = ["sh", str(REPO / "install.sh"), "--skip-deps", "--add-path"]
            self.cli = prefix / "bin/lobster"
        subprocess.run(self.install, env=self.env, check=True, capture_output=True, timeout=40)
        self.configure("auto")
        self.tool("curl", "exit 22\n")
        self.tool("mpv", 'printf "player %s\\n" "$*" >> "$TRACE"\n')
        self.tool("fzf", r'''
case "$*" in
    *"Select ("*) cat >/dev/null; echo "Select episode" ;;
    *"Select an episode"*)
        if [ "$CANCEL_PICK" = 1 ]; then cat >/dev/null; echo picked >> "$TRACE"; exit 130; fi
        head -1 ;;
    *"Select: "*) cat >/dev/null; echo Exit ;;
    *) head -1 ;;
esac
''')
        self.tool("adapter", r'''
case "$1" in
    *lobster_sources.py)
        echo "$2 $4 $5" >> "$TRACE"
        case "$2" in
            catalog) printf '%s\t%s\ttv\tTest [tv]\ttt123\n' '-' 'tt123' ;;
            seasons) printf 'Season 2\t2\n' ;;
            episodes) printf 'One\t1\n' ;;
            resolve) echo '{"provider":"fixture","sources":[{"file":"https://example.invalid/test.mp4"}]}' ;;
            playback) exec "$REAL_PYTHON" "$@" ;;
            *) exit 2 ;;
        esac ;;
    *) exec "$REAL_PYTHON" "$@" ;;
esac
''')

    def tool(self, name, body):
        path = self.root / name
        path.write_bytes(("#!/bin/sh\n" + body).encode())
        path.chmod(0o755)

    def configure(self, provider):
        self.config.write_bytes((f"history=true\nprovider={provider}\n"
                                 'if command -v cygpath >/dev/null; then FIXTURES=$(cygpath -u "$FIXTURES"); fi\n'
                                 'PATH="$FIXTURES:$PATH"\nLOBSTER_PYTHON="$FIXTURES/adapter"\n').encode())

    def invoke(self, *args, code=0):
        self.log.write_text("")
        result = subprocess.run([str(self.cli), *args], env=self.env, capture_output=True,
                                stdin=subprocess.DEVNULL, timeout=25)
        self.assertEqual(result.returncode, code, (result.stdout, result.stderr, self.log.read_text()))
        return self.log.read_text()

    def test_category_overrides_config(self):
        self.configure("archive")
        for args in [("--anime", "Test"), ("--dub", "Test"), ("--recent", "anime")]:
            self.assertIn("catalog anime", self.invoke(*args))
        self.assertIn("catalog archive", self.invoke("--anime", "--provider", "archive", "Test"))

    def test_matching_episode_in_different_season(self):
        for number in (1, 2):
            self.hist.write_bytes(f"Test\t00:04:20\ttt123\ttv\t{number}\t1\tSeason {number}\tOne\t1\t-\ttt123\n".encode())
            trace = self.invoke("Test")
            self.assertIn("player ", trace)
            self.assertEqual("--start=00:04:20" in trace, number == 2)

    def test_history_restriction(self):
        self.hist.write_bytes(b"Test\t00:04:20\ttt123\ttv\t1\t1\tSeason 1\tOne\t1\t-\ttt123\n")
        self.assertEqual("", self.invoke("--continue", "--provider", "archive", "--json", code=1))

    def test_continue_episode_picker(self):
        self.hist.write_bytes(b"Test\t00:04:20\tmr-fixture\ttv\tsub\t1\tSub\tOne\t1\t-\tmr-fixture\n")
        self.env["CANCEL_PICK"] = "1"
        trace = self.invoke("--continue")
        self.assertIn("--start=00:04:20", trace)
        self.assertIn("picked", trace)

    @unittest.skipIf(os.name == "nt", "Unix shell profile")
    def test_profile_is_idempotent(self):
        subprocess.run(self.install, env=self.env, check=True, capture_output=True, timeout=20)
        self.assertEqual((self.root / ".profile").read_text().count("# Lobster PATH"), 1)
        subprocess.run(["sh", "-c", '. "$HOME/.profile" && lobster --version'],
                       env=self.env, check=True, capture_output=True, timeout=10)
