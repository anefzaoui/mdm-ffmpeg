#!/usr/bin/env python3
"""Is there a newer ffmpeg release than sources.txt pins? Then pin it.

    python3 scripts/bump.py

Reads https://ffmpeg.org/releases/ for the newest release (`ffmpeg-X.Y[.Z].tar.xz`; no
snapshots), downloads it and its signature, checks the signature against FFmpeg's release signing
key (scripts/sources.py), and writes its address and SHA-256 into sources.txt with today's date
as the build. Prints `version=<X.Y.Z>` to $GITHUB_OUTPUT when it pinned one (nothing when the pin
is current). Never builds or publishes: the workflow opens a pull request for a person to merge.
"""

import datetime
import os
import pathlib
import re
import sys
import tempfile
import urllib.request

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import sources  # noqa: E402

ROOT = sources.ROOT
RELEASES = "https://ffmpeg.org/releases/"


def key(v):
    return tuple(int(p) for p in v.split("."))


def main():
    req = urllib.request.Request(RELEASES, headers={"User-Agent": "mdm-ffmpeg-bump"})
    page = urllib.request.urlopen(req, timeout=60).read().decode("utf-8", "replace")
    found = set(re.findall(r'href="ffmpeg-(\d+\.\d+(?:\.\d+)?)\.tar\.xz"', page))
    if not found:
        sys.exit("no releases found on " + RELEASES)
    newest = max(found, key=key)
    build, pinned = sources.pins()
    current = sources.ffmpeg_version(pinned)
    print(f"pinned {current}, newest {newest}")
    if key(newest) <= key(current):
        return
    url = f"{RELEASES}ffmpeg-{newest}.tar.xz"
    with tempfile.TemporaryDirectory() as tmp:
        tarball = pathlib.Path(tmp) / f"ffmpeg-{newest}.tar.xz"
        sig = pathlib.Path(tmp) / (tarball.name + ".asc")
        sources.get(url, tarball)
        sources.get(url + ".asc", sig)
        sources.verify_ffmpeg(tarball, sig)
        sha = sources.sha256(tarball)
    today = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%d")
    text = (ROOT / "sources.txt").read_text(encoding="utf-8")
    text = re.sub(r"(?m)^ffmpeg\|[^\n]*$", f"ffmpeg|{url}|{sha}|all", text)
    text = re.sub(r"(?m)^build \d{8}$", f"build {today}", text)
    (ROOT / "sources.txt").write_text(text, encoding="utf-8", newline="\n")
    print(f"pinned ffmpeg {newest} ({sha}), build {today}")
    out = os.environ.get("GITHUB_OUTPUT")
    if out:
        with open(out, "a", encoding="utf-8") as f:
            f.write(f"version={newest}\n")


if __name__ == "__main__":
    main()
