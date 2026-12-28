"""Exercise the installed CLI with real mpv and FFmpeg against a local Archive fixture."""

import functools
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import threading
from urllib.parse import parse_qs, unquote, urlsplit


class Archive(BaseHTTPRequestHandler):
    def __init__(self, *args, clip, **kwargs):
        self.clip = clip
        super().__init__(*args, **kwargs)

    def log_message(self, *args):
        pass

    def stall_once(self, body):
        # Send half the video, then hold the connection open without closing it.
        self.server.stalled = True
        self.wfile.write(body[:len(body) // 2])
        self.wfile.flush()
        self.server.finished.wait(60)
        self.close_connection = True

    def do_GET(self):
        url = urlsplit(self.path)
        path = unquote(url.path)
        mime = "application/json"
        if path == "/advancedsearch.php":
            query = parse_qs(url.query)["q"][0]
            key = next((k for k in ("series", "broken", "missing", "stalled") if f'"{k}"' in query), "movie")
            docs = [] if key == "missing" else [{
                "title": "Test " + key, "identifier": key,
                "collection": ["classic_tv" if key == "series" else "feature_films"], "year": "1960",
            }]
            body = json.dumps({"response": {"docs": docs}}).encode()
        elif path.startswith("/metadata/"):
            names = ["S01E01.mp4", "S01E02.mp4"] if path.endswith("/series") else ["Test & film.mp4"]
            files = [{"name": name, "height": "64", "length": "8"} for name in names]
            files.append({"name": "Test & film.en.srt", "language": "en"})
            body = json.dumps({"files": files}).encode()
        elif path.startswith("/download/") and "/broken/" not in path:
            if path.endswith(".mp4"):
                mime, body = "video/mp4", self.clip
            else:
                mime, body = "application/x-subrip", b"1\n00:00:00,000 --> 00:00:04,000\nHello Lobster\n"
        else:
            self.send_error(404)
            return
        size = len(body)
        requested = self.headers.get("Range", "")
        if requested.startswith("bytes="):
            first, _, end = requested[6:].partition("-")
            start = int(first or 0)
            stop = min(int(end) + 1, size) if end else size
            if start >= stop:
                self.send_error(416)
                return
            self.send_response(206)
            self.send_header("Content-Range", f"bytes {start}-{stop - 1}/{size}")
            body = body[start:stop]
        else:
            self.send_response(200)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if "/stalled/" in path and len(body) > size // 2 and not self.server.stalled:
            self.stall_once(body)
            return
        self.wfile.write(body)


def executable(path, script):
    path.write_bytes(("#!/bin/sh\n" + script).encode())
    path.chmod(0o755)


def exercise(tmp, server):
    repo = Path(__file__).resolve().parents[1]
    source = tmp / "source"
    shutil.copytree(repo, source, ignore=shutil.ignore_patterns(".git", "__pycache__"))
    adapter = source / "lobster_sources.py"
    original = 'ARCHIVE = "https://archive.org"'
    code = adapter.read_text(encoding="utf-8")
    assert code.count(original) == 1
    base = f"http://127.0.0.1:{server.server_port}"
    adapter.write_text(code.replace(original, f'ARCHIVE = "{base}"'), encoding="utf-8")

    prefix, tools = tmp / "install prefix", tmp / "tools"
    tools.mkdir()
    # Choose the first catalog row or episode, then exit the post-play menu.
    executable(tools / "fzf", """awk 'NR==1 {first=$0} $0=="Exit" {choice=$0} END {print choice ? choice : first}'\n""")
    real_mpv = shutil.which("mpv")
    assert real_mpv, "mpv must be on PATH"
    driver = tmp / "quit.lua"
    driver.write_text("""
if os.getenv("TEST_QUIT_EARLY") == "1" then
    mp.add_periodic_timer(0.1, function()
        if (mp.get_property_number("time-pos") or 0) >= 2.5 then mp.commandv("quit", 0) end
    end)
end
""")
    executable(tools / "mpv", 'printf "%s\\n" "$@" >"$TEST_MPV_ARGS"\n'
               f'exec {shlex.quote(Path(real_mpv).as_posix())} --no-config --vo=null --ao=null --no-terminal '
               f'--speed="${{TEST_SPEED:-1}}" --script={shlex.quote(driver.as_posix())} "$@"\n')
    config = tmp / "config/lobster"
    config.mkdir(parents=True)
    setup = "history=true\nprovider=archive\n"
    if os.name == "nt":
        setup += 'PATH="$(cygpath -u "$LOBSTER_TEST_TOOLS"):$PATH"\n'
        command = str(prefix / "lobster.cmd")
        uninstall = str(prefix / "lobster-uninstall.cmd")
        install = ["powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
                   "-File", str(source / "install.ps1"), "-InstallDir", str(prefix),
                   "-SkipDependencies", "-NoPath"]
    else:
        command, uninstall = "lobster", "lobster-uninstall"
        install = ["sh", str(source / "install.sh"), "--skip-deps"]
    (config / "lobster_config.sh").write_bytes(setup.encode())
    env = dict(os.environ, LOBSTER_PREFIX=str(prefix), XDG_CONFIG_HOME=config.parent.as_posix(),
               XDG_DATA_HOME=(tmp / "data").as_posix(), TMPDIR=tmp.as_posix(),
               LOBSTER_TEST_TOOLS=tools.as_posix(), TEST_MPV_ARGS=(tmp / "mpv-args").as_posix(),
               PATH=os.pathsep.join((str(tools), str(prefix / "bin"), os.environ["PATH"])))
    subprocess.run(install, env=env, check=True, timeout=60)

    def lobster(*args, fails=False, **variables):
        proc = subprocess.run([command, *(a.as_posix() if isinstance(a, Path) else str(a) for a in args)], env=dict(env, **variables),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=40)
        assert (proc.returncode != 0) == fails, (args, proc.returncode, proc.stdout, proc.stderr)
        return proc.stdout

    movie = json.loads(lobster("--json", "movie"))
    assert movie["sources"][0]["file"] == base + "/download/movie/Test%20%26%20film.mp4"
    assert movie["tracks"][0]["label"] == "english"
    tv = json.loads(lobster("--json", "series"))
    assert tv["sources"][0]["file"] == base + "/download/series/S01E01.mp4"
    lobster("--json", "missing", fails=True)

    for disable_subs in (False, True):
        folder = tmp / ("without subtitles" if disable_subs else "with subtitles")
        args = ["--no-subs"] if disable_subs else []
        lobster("--download", folder, *args, "movie")
        output, = folder.glob("*.mkv")
        probe = subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "stream=codec_type",
                                         "-of", "json", str(output)], timeout=10)
        tracks = [stream["codec_type"] for stream in json.loads(probe)["streams"]]
        assert {"video", "audio"}.issubset(tracks) and ("subtitle" in tracks) == (not disable_subs), tracks
        lobster("--download", folder, "movie", fails=True)
    broken = tmp / "failed download"
    lobster("--download", broken, "broken", fails=True)
    assert not list(broken.glob("*"))

    histfile = tmp / "data/lobster/lobster_history.txt"
    lobster("movie", TEST_QUIT_EARLY="1")
    fields = histfile.read_text().strip().split("\t")
    assert fields[2:4] == ["ia-movie", "movie"] and fields[1] in ("00:00:01", "00:00:02", "00:00:03"), fields
    lobster("--continue", TEST_SPEED="4")
    assert "--start=" + fields[1] in (tmp / "mpv-args").read_text().splitlines()
    assert not histfile.read_text().strip()
    # Migrate a pre-5.0 history row through the selected catalog.
    histfile.write_text("Test movie\t00:00:01\t12345\tmovie\t-\tmovie/watch-test-movie-12345\n")
    lobster("--continue", TEST_QUIT_EARLY="1")
    assert "--start=00:00:01" in (tmp / "mpv-args").read_text().splitlines()
    assert [line.split("\t")[2] for line in histfile.read_text().splitlines()] == ["ia-movie"]
    # Finishing a series episode should populate the next episode in history.
    lobster("series", TEST_SPEED="4")
    assert "s1e2" in histfile.read_text().split("\t")
    # A silent connection must not freeze playback. The run has a 40 second limit.
    lobster("stalled")
    assert server.stalled and not histfile.read_text().count("ia-stalled")
    assert "--network-timeout=10" in (tmp / "mpv-args").read_text().splitlines()
    lobster("--clear-history")
    assert not histfile.exists()
    subprocess.run([uninstall], env=env, check=True, timeout=10)


def main():
    with tempfile.TemporaryDirectory(prefix="lobster-cli-") as temp:
        tmp = Path(temp)
        clip = tmp / "sample.mp4"
        subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=blue:s=64x64:r=10",
                        "-f", "lavfi", "-i", "sine=frequency=220", "-t", "8", "-c:v", "mpeg4", "-c:a", "aac",
                        "-movflags", "+faststart", str(clip)], check=True, timeout=15)
        handler = functools.partial(Archive, clip=clip.read_bytes())
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            server.stalled, server.finished = False, threading.Event()
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                exercise(tmp, server)
            finally:
                server.finished.set()
                server.shutdown()
                thread.join()
    print("Playback, downloads, subtitles and resume passed")


if __name__ == "__main__":
    main()
