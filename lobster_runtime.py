"""Persist Lobster's tab-separated history and publish optional Discord activity."""

import json
import os
from pathlib import Path
import re
import socket
import struct
import sys
import tempfile
import time


def download_name(title):
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", title).strip().rstrip(". ")
    if re.match(r"^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)", name, re.I):
        name = "_" + name
    # Leave space for the extension on filesystems with 255-byte components.
    return name.encode("utf-8")[:248].decode("utf-8", "ignore").rstrip(". ") or "video"


def save_history(filename, media_id, media_type, previous_id, fields):
    path = Path(filename)
    path.parent.mkdir(parents=True, exist_ok=True)
    # Lock a stable sibling. The history itself gets replaced atomically.
    with open(str(path) + ".lock", "a+b") as lock:
        if os.name == "nt":
            import msvcrt

            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl

            fcntl.flock(lock, fcntl.LOCK_EX)
        lines = path.read_text(encoding="utf-8").splitlines() if path.exists() else []
        if media_type == "all":
            path.unlink(missing_ok=True)
            return
        replace_keys = {(media_id, media_type)}
        if previous_id:
            replace_keys.add((previous_id, media_type))
        lines = [line for line in lines if tuple(line.split("\t")[2:4]) not in replace_keys]
        if fields:
            lines.append("\t".join(value.replace("\t", " ").replace("\n", " ").replace("\r", " ") for value in fields))
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", newline="\n",
                                         dir=path.parent, delete=False) as temp:
            temp.writelines(line + "\n" for line in lines)
        try:
            os.replace(temp.name, path)
        finally:
            Path(temp.name).unlink(missing_ok=True)


def publish_presence(title, details, cover):
    def send(stream, opcode, payload):
        data = json.dumps(payload, ensure_ascii=False).encode()
        stream.write(struct.pack("<II", opcode, len(data)) + data)

    def receive(stream):
        header = stream.read(8)
        if len(header) != 8:
            raise OSError("Discord closed the connection")
        _, size = struct.unpack("<II", header)
        if size > 65536:
            raise OSError("Invalid Discord response")
        stream.read(size)

    if os.name == "nt":
        stream = open(r"\\.\pipe\discord-ipc-0", "r+b", buffering=0)
    else:
        sock = socket.socket(socket.AF_UNIX)
        sock.settimeout(4)
        sock.connect(str(Path(os.environ.get("XDG_RUNTIME_DIR") or tempfile.gettempdir()) / "discord-ipc-0"))
        stream = sock.makefile("rwb", buffering=0)
    with stream:
        send(stream, 0, {"v": 1, "client_id": "1239340948048187472"})
        receive(stream)
        activity = {"details": details[:128], "state": title[:128], "timestamps": {"start": int(time.time())}}
        if cover.startswith(("https://", "http://")):
            activity["assets"] = {"large_image": cover, "large_text": title[:128]}
        send(stream, 1, {"cmd": "SET_ACTIVITY", "args": {"pid": os.getpid(), "activity": activity}, "nonce": "lobster"})
        receive(stream)
        # The CLI owns this process and closes it when playback ends.
        while True:
            time.sleep(60)


if __name__ == "__main__":
    try:
        if sys.argv[1] == "filename":
            sys.stdout.reconfigure(encoding="utf-8", newline="\n")
            print(download_name(sys.argv[2]))
        elif sys.argv[1] == "history":
            save_history(*sys.argv[2:5], sys.argv[5] if len(sys.argv) > 5 else "", sys.argv[6:])
        elif sys.argv[1] == "presence":
            publish_presence(*sys.argv[2:5])
        else:
            sys.exit("Unknown runtime operation")
    except (OSError, ValueError) as error:
        sys.exit("lobster: " + str(error))
