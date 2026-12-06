#!/usr/bin/env python3
"""Write a release's BUILD-INPUTS.json, SHA256SUMS.txt and notes.

    python3 scripts/release_files.py <dist dir> <notes.md>

Reads the pins from sources.txt and the run from GitHub's environment. SHA256SUMS.txt is in
`sha256sum` format and covers every file in the release, BUILD-INPUTS.json included.
"""

import hashlib
import json
import os
import pathlib
import sys

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import sources as pins_  # noqa: E402

TARGETS = {
    "win64": "Windows 7 SP1 and later, 64-bit (x64)",
    "win32": "Windows 7 SP1 and later, 32-bit (x86)",
    "winarm64": "Windows 10 and 11 on ARM64",
    "linux-x86_64": "Linux, x86-64 (static)",
    "linux-aarch64": "Linux, ARM64 (static)",
    "macos-x86_64": "macOS 11 and later, Intel",
    "macos-arm64": "macOS 11 and later, Apple silicon",
}


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main():
    dist, notes_path = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    env = os.environ
    build, sources = pins_.pins()
    version = pins_.ffmpeg_version(sources)
    line = pins_.line(version)
    name = f"mdm-ffmpeg-{line}-{build}"
    repo = env["GITHUB_REPOSITORY"]
    run_url = f"{env['GITHUB_SERVER_URL']}/{repo}/actions/runs/{env['GITHUB_RUN_ID']}"
    tag = f"{line}-{build}"

    archives = {}
    for target in TARGETS:
        ext = "zip" if target.startswith("win") else "tar.xz"
        file = dist / f"{name}-{target}.{ext}"
        if not file.is_file():
            sys.exit(f"missing from {dist}: {file.name}")
        archives[target] = file.name
    if not (dist / f"{name}-sources.tar").is_file():
        sys.exit(f"missing from {dist}: {name}-sources.tar")

    inputs = {
        "ffmpeg": {"version": version, "line": line, "build": build},
        "sources": [{"name": n, "url": u, "sha256": s, "targets": t} for n, u, s, t in sources],
        "ffmpeg_signature": f"checked against FFmpeg's release signing key {pins_.FFMPEG_KEY}",
        "recipe": f"https://github.com/{repo}/tree/{env['GITHUB_SHA']}",
        "build": {
            "repository": repo,
            "commit": env["GITHUB_SHA"],
            "workflow_run": run_url,
            "windows": "llvm-mingw on GitHub's ubuntu-24.04 (x64, x86: msvcrt; ARM64: UCRT)",
            "linux": "Alpine (musl) in Docker on GitHub's ubuntu-24.04 and ubuntu-24.04-arm, static",
            "macos": "Xcode's clang on GitHub's macos-15-intel and macos-15, MACOSX_DEPLOYMENT_TARGET 11.0",
            "signed": False,
        },
    }
    (dist / "BUILD-INPUTS.json").write_text(json.dumps(inputs, indent=2) + "\n", encoding="utf-8")

    sums = {p.name: sha256(p) for p in sorted(dist.iterdir()) if p.is_file() and p.name != "SHA256SUMS.txt"}
    (dist / "SHA256SUMS.txt").write_text("".join(f"{h}  {n}\n" for n, h in sums.items()), encoding="utf-8")

    rows = "\n".join(f"| `{archives[t]}` | {what} | `{sums[archives[t]]}` |" for t, what in TARGETS.items())
    others = "\n".join(f"| `{n}` | {'every source it is built from, and the recipe' if n.endswith('-sources.tar') else 'build inputs, checksums or licences'} | `{h}` |"
                       for n, h in sums.items() if n not in archives.values())
    src = "\n".join(f"- [{u.rsplit('/', 1)[1]}]({u}) `{s}`" for n, u, s, t in sources if not n.startswith("llvm-mingw"))
    tool = "\n".join(f"- [{u.rsplit('/', 1)[1]}]({u}) `{s}` (the Windows compiler)" for n, u, s, t in sources if n.startswith("llvm-mingw"))
    notes = f"""ffmpeg **{version}** for [Mister Download Manager](https://github.com/anefzaoui/misterdownloadmanager), built from FFmpeg's release source (its signature checked against FFmpeg's release signing key `{pins_.FFMPEG_KEY}`) with only what MDM and yt-dlp use, by [this run]({run_url}) from [{repo}@{env['GITHUB_SHA'][:12]}](https://github.com/{repo}/tree/{env['GITHUB_SHA']}). Not made or supported by the FFmpeg project.

| File | For | SHA-256 |
|---|---|---|
{rows}
{others}

**Windows 7:** the 64-bit and 32-bit builds need Windows 7 SP1 and nothing else (no KB2999226, no Visual C++ runtime): they use Windows' own `msvcrt.dll`, and every function they import was checked against a bare Windows 7 SP1's DLLs.

**Licence:** FFmpeg is LGPL. The Windows builds are LGPL 2.1 or later; the Linux and macOS builds are LGPL 3 or later, as they contain OpenSSL 3 (Apache 2.0). No GPL part is enabled. Each archive carries its `README.txt` (versions, sources, the exact configure line) and every licence.

**Source:** `{name}-sources.tar` in this release holds every source tarball below and the recipe (`build.sh`, `components.txt`, `sources.txt`, and `patches/`: mdm-ffmpeg's changes to FFmpeg's release source, each explained in its file).
{src}
{tool}

**Check a download:** `sha256sum -c SHA256SUMS.txt --ignore-missing`, `certutil -hashfile <file> SHA256` (Windows 7) or `Get-FileHash <file>`; `gh attestation verify <file> -R {repo}` checks that this workflow built it. These files are **not signed yet**.
"""
    notes_path.write_text(notes, encoding="utf-8")
    print((dist / "SHA256SUMS.txt").read_text(encoding="utf-8"))
    print(f"tag {tag}")


if __name__ == "__main__":
    main()
