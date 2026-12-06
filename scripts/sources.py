#!/usr/bin/env python3
"""What sources.txt pins, for the workflows.

    python3 scripts/sources.py download <dir>   every source into <dir>, each checked against its
                                                SHA-256, and ffmpeg's release against FFmpeg's
                                                release signing key (gpg, keys/)
    python3 scripts/sources.py name             mdm-ffmpeg-<ffmpeg major.minor>-<build>
    python3 scripts/sources.py tag              <ffmpeg major.minor>-<build>, the release's tag
    python3 scripts/sources.py version          ffmpeg's version (9.1, 9.0.3...)

Standard library only (and gpg for `download`).
"""

import hashlib
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
# FFmpeg's release signing key ("FFmpeg release signing key <ffmpeg-devel@ffmpeg.org>"), as
# https://ffmpeg.org/download.html names it; its public key is keys/ffmpeg-release-signing-key.asc.
FFMPEG_KEY = "FCF986EA15E6E293A5644F10B4322F04D67658D8"


def pins():
    """(build date, [(name, url, sha256, targets)]) from sources.txt."""
    build, sources = None, []
    for line in (ROOT / "sources.txt").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("build "):
            build = line.split()[1]
            continue
        name, url, sha, targets = line.split("|")
        sources.append((name, url, sha, targets))
    if not build or not re.fullmatch(r"\d{8}", build):
        sys.exit("sources.txt: no `build YYYYMMDD` line")
    return build, sources


def ffmpeg_version(sources):
    for name, url, _, _ in sources:
        if name == "ffmpeg":
            m = re.fullmatch(r"https://ffmpeg\.org/releases/ffmpeg-(\d+\.\d+(?:\.\d+)?)\.tar\.xz", url)
            if not m:
                sys.exit(f"sources.txt: ffmpeg's address isn't a release of ffmpeg.org: {url}")
            return m.group(1)
    sys.exit("sources.txt: no ffmpeg line")


def line(version):
    return ".".join(version.split(".")[:2])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def get(url, path):
    req = urllib.request.Request(url, headers={"User-Agent": "mdm-ffmpeg-build"})
    with urllib.request.urlopen(req, timeout=300) as r, open(path, "wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)


def verify_ffmpeg(tarball, signature):
    """gpg --verify with only FFmpeg's release key in a keyring of its own; the signature must be
    a good one by that key's fingerprint."""
    with tempfile.TemporaryDirectory() as home:
        env = {**os.environ, "GNUPGHOME": home}
        subprocess.run(["gpg", "--batch", "--quiet", "--import", str(ROOT / "keys" / "ffmpeg-release-signing-key.asc")],
                       env=env, check=True)
        out = subprocess.run(["gpg", "--batch", "--status-fd", "1", "--verify", str(signature), str(tarball)],
                             env=env, capture_output=True, text=True)
        good = re.search(r"^\[GNUPG:\] VALIDSIG (\S+) .* (\S+)$", out.stdout, re.M)
        if out.returncode or not good or FFMPEG_KEY not in (good.group(1), good.group(2)):
            sys.exit(f"{tarball.name}: not signed by FFmpeg's release key\n{out.stdout}{out.stderr}")
    print(f"{tarball.name}: good signature by FFmpeg's release key {FFMPEG_KEY}")


def download(folder):
    folder = pathlib.Path(folder)
    folder.mkdir(parents=True, exist_ok=True)
    _, sources = pins()
    for name, url, sha, _ in sources:
        path = folder / url.rsplit("/", 1)[1]
        get(url, path)
        got = sha256(path)
        if got != sha:
            sys.exit(f"{name}: SHA-256 {got}, pinned {sha}")
        print(f"{path.name}: SHA-256 checked")
        if name == "ffmpeg":
            sig = folder / (path.name + ".asc")
            get(url + ".asc", sig)
            verify_ffmpeg(path, sig)


def main():
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    build, sources = pins()
    version = ffmpeg_version(sources)
    if cmd == "download" and len(sys.argv) == 3:
        download(sys.argv[2])
    elif cmd == "name":
        print(f"mdm-ffmpeg-{line(version)}-{build}")
    elif cmd == "tag":
        print(f"{line(version)}-{build}")
    elif cmd == "version":
        print(version)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
