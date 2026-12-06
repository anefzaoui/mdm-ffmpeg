# ffmpeg for Mister Download Manager (mdm-ffmpeg)

[![Latest release](https://img.shields.io/github/v/release/anefzaoui/mdm-ffmpeg?label=ffmpeg%20for%20MDM)](https://github.com/anefzaoui/mdm-ffmpeg/releases/latest)
[![Build](https://github.com/anefzaoui/mdm-ffmpeg/actions/workflows/build.yml/badge.svg)](https://github.com/anefzaoui/mdm-ffmpeg/actions/workflows/build.yml)

**A small, LGPL ffmpeg and ffprobe for Windows (including Windows 7 SP1), Linux and macOS,** built
from FFmpeg's own release source in GitHub Actions, with only what a video downloader needs:
joining a video and its sound, remuxing HLS and DASH, recording live streams, cutting parts,
converting to MP3, Opus, FLAC and M4A, subtitles, chapters and covers. About 7 MB on Windows
instead of the 70 to 100 MB of a general-purpose build. Every release has SHA-256 checksums, a
build provenance attestation, its full source and the exact configure line.

These are **not** made or supported by the FFmpeg project. They are the ffmpeg that
[Mister Download Manager](https://github.com/anefzaoui/misterdownloadmanager) (MDM), a free and
open-source download manager, installs for itself and for yt-dlp; you can use them on their own
too, from the command line.

## Downloads

[Releases](https://github.com/anefzaoui/mdm-ffmpeg/releases), tagged `<ffmpeg major.minor>-<build
date>` (`9.1-20261207`): one per ffmpeg release, and a new build date whenever the recipe changes.

| File | For |
|---|---|
| `mdm-ffmpeg-<version>-win64.zip` | Windows 7 SP1 and later, 64-bit |
| `mdm-ffmpeg-<version>-win32.zip` | Windows 7 SP1 and later, 32-bit |
| `mdm-ffmpeg-<version>-winarm64.zip` | Windows 10 and 11 on ARM64 |
| `mdm-ffmpeg-<version>-linux-x86_64.tar.xz` | Linux on x86-64, any distribution (static) |
| `mdm-ffmpeg-<version>-linux-aarch64.tar.xz` | Linux on ARM64, any distribution (static) |
| `mdm-ffmpeg-<version>-macos-x86_64.tar.xz` | macOS 11 and later, Intel |
| `mdm-ffmpeg-<version>-macos-arm64.tar.xz` | macOS 11 and later, Apple silicon |
| `mdm-ffmpeg-<version>-sources.tar` | every source it is built from, and the recipe |
| `SHA256SUMS.txt`, `BUILD-INPUTS.json` | checksums of every file; the exact inputs and the workflow run |

Each archive holds `bin/` with `ffmpeg`, `ffprobe` (and their DLLs on Windows), a `README.txt`
with the versions, the sources and their SHA-256, the exact configure line, and every licence.

**Not signed yet.** Check the checksums, or the attestation:

```sh
sha256sum -c SHA256SUMS.txt --ignore-missing
gh attestation verify mdm-ffmpeg-9.1-20261207-win64.zip -R anefzaoui/mdm-ffmpeg
```

On Windows 7: `certutil -hashfile mdm-ffmpeg-9.1-20261207-win64.zip SHA256`.

## Windows 7

The 64-bit and 32-bit Windows builds run on **Windows 7 SP1 as it is**, with no update: no
Universal C Runtime (KB2999226), no Visual C++ redistributable. They are compiled with
[llvm-mingw](https://github.com/mstorsjo/llvm-mingw) against Windows' own `msvcrt.dll` (which every
Windows has) for Windows 7 (`_WIN32_WINNT=0x0601`), with C++ and threads linked in. On every
build, each function each program and DLL imports is looked up in what a bare Windows 7 SP1
really exports (its DLLs' export tables, x64 and x86, in [`pins/`](pins);
[`scripts/win7_imports.py`](scripts/win7_imports.py)), and the build fails on anything newer.
HTTPS uses Windows' own Schannel; on Windows 7, which leaves TLS 1.1 and 1.2 off unless a program
asks for them, ffmpeg asks for them
([`patches/ffmpeg-schannel-tls12-windows7.patch`](patches/ffmpeg-schannel-tls12-windows7.patch)).

The ARM64 build uses the Universal C Runtime, which every Windows on ARM has.

## What's in it

Only what [`components.txt`](components.txt) names, each line with the feature that needs it:
FFmpeg's `--disable-everything`, then those demuxers, muxers, decoders, encoders, parsers,
bitstream filters, filters and protocols. In short:

- **Containers:** MP4, M4A, MOV, WebM, MKV, MPEG-TS, HLS, FLV (RTMP), MP3, AAC (ADTS), AC-3,
  E-AC-3, Ogg, Opus, FLAC, WAV; subtitles in WebVTT, SRT and ASS; ffmetadata for chapters;
  JPEG, PNG, WebP and GIF pictures for covers.
- **Encoding again** (exact parts, audio conversion, covers): H.264 (OpenH264, built from its
  source), VP9 (libvpx), MPEG-4, AAC, Opus (libopus), MP3 (LAME), FLAC, WAV, MJPEG; decoding
  H.264, HEVC, VP8, VP9, AV1 (dav1d), MPEG-4, AAC, Opus, Vorbis, MP3, FLAC, AC-3, E-AC-3.
- **Protocols:** file, pipe, HTTP, HTTPS, TLS, TCP, an HTTP proxy, crypto (HLS's AES-128),
  data, FTP, RTMP and RTMPS.
- **ffprobe**, for lengths and codecs.

Not in it: anything else, including every GPL part (x264, x265...), hardware encoders, devices
and ffplay. For a general-purpose ffmpeg, take one of the builds
[FFmpeg's download page](https://ffmpeg.org/download.html) links to.

## Licences

FFmpeg is licensed under the GNU Lesser General Public License. **No GPL part is enabled.**

- **Windows: LGPL 2.1 or later.** It contains LAME (LGPL), Opus, libvpx, OpenH264, dav1d (BSD)
  and zlib (zlib licence).
- **Linux and macOS: LGPL 3 or later,** because they contain OpenSSL 3 (Apache License 2.0) for
  HTTPS, which the LGPL 2.1 can't combine with (`--enable-version3`); plus the same libraries.

Each archive's `bin/` carries every licence (`LICENSE-*.txt`). **Source:** each release carries
`mdm-ffmpeg-<version>-sources.tar`, every source tarball it was built from (FFmpeg's own release
tarball and each library's) with this recipe and the one change made to FFmpeg's source
([`patches/`](patches), applied by `build.sh`); its `README.txt` and the release
notes give each source's address and SHA-256, and the configure line. You can rebuild it with
`build.sh` (below) or relink it against your own build of FFmpeg's libraries (the Windows DLLs
are FFmpeg's own `avcodec`, `avformat`... libraries).

This repository's scripts are GPL-3.0, as Mister Download Manager, where they come from
([LICENSE](LICENSE)); [`scripts/win7_imports.py`](scripts/win7_imports.py) and the Windows 7
export lists in [`pins/`](pins) come from
[mdm-win7-helpers](https://github.com/anefzaoui/mdm-win7-helpers) (MIT).

## How it is built

[`.github/workflows/build.yml`](.github/workflows/build.yml), on every push and pull request, and
on a tag to publish:

1. **Sources** ([`scripts/sources.py`](scripts/sources.py)): every source in
   [`sources.txt`](sources.txt) is downloaded and checked against its pinned SHA-256; FFmpeg's
   release tarball is also checked against FFmpeg's release signing key
   (`FCF986EA15E6E293A5644F10B4322F04D67658D8`, [`keys/`](keys)). [`build.sh`](build.sh) checks
   each SHA-256 again before it unpacks anything.
2. **Windows** (x64, x86, ARM64): [`build.sh`](build.sh) with llvm-mingw (pinned, SHA-256
   checked) on Ubuntu: zlib, LAME, Opus, libvpx, OpenH264 and dav1d as static libraries, then
   FFmpeg, with [`patches/`](patches) applied, with only the components above, its libraries as DLLs shared by `ffmpeg.exe` and
   `ffprobe.exe`. Then: every component asked for is in; the programs need nothing but Windows'
   own DLLs (listed with `llvm-readobj --coff-imports`, as `dumpbin /imports` would); and, for
   x64 and x86, every imported function is in a bare Windows 7 SP1.
3. **Linux** (x86-64, ARM64): the same in Alpine Linux (musl) in Docker, with OpenSSL, linked
   statically: two programs that need nothing from the system. Checked: no interpreter, no
   shared library; they also run in an Ubuntu 16.04 container.
4. **macOS** (Intel, Apple silicon): the same with Xcode's clang on each Mac, for macOS 11 and
   later; the programs use only macOS's own libraries (`otool -L` checked).
5. **Test** ([`scripts/test.py`](scripts/test.py)): each build, on its own system (Windows,
   Windows on ARM, Linux, Linux on ARM, both Macs), runs every command line MDM and yt-dlp run
   with it against local media served on 127.0.0.1: joining video and sound, the fix-ups, an
   encrypted HLS live stream over HTTP and HTTPS, quick and exact parts, MP3, Opus, FLAC and M4A,
   subtitles, chapters, covers and ffprobe's checks. A component missing fails it.
6. **Release** on a tag `<major.minor>-<build>`: the archives, the sources, `SHA256SUMS.txt`,
   `BUILD-INPUTS.json`, and a build provenance attestation.

Reproducible where the tools allow: fixed timestamps and order in the archives, no link
timestamp in the Windows programs. Actions are pinned by commit SHA and kept current by
Dependabot.

**Staying current:** [`.github/workflows/bump.yml`](.github/workflows/bump.yml) looks for a new
FFmpeg release every week ([`scripts/bump.py`](scripts/bump.py)); when there is one, it checks
its signature, pins it on a branch, opens a pull request and starts the build there. A person
merges it once it is green and tags it to publish; Mister Download Manager's signed list of
helper builds then names the new release, and MDM updates to it.

### Build it yourself

```sh
python3 scripts/sources.py download sources        # optional: check the signature first
bash build.sh win64 out                            # on Linux: also win32, winarm64
docker run --rm -v "$PWD:/w" -w /w alpine:3.25 sh -c \
  'apk add bash build-base coreutils curl diffutils findutils linux-headers meson nasm ninja perl pkgconf python3 tar xz zip binutils && bash build.sh linux-x86_64 out'
bash build.sh macos-arm64 out                      # on a Mac, with nasm, meson, ninja, pkg-config
```

## How Mister Download Manager uses it

MDM installs ffmpeg only from its own list of checked builds, signed with MDM's release key: the
list names each archive of a release here with its SHA-256, and MDM refuses anything else. On
Windows, MDM installs this ffmpeg on first need (Windows 7 included); on Linux and macOS it uses
the system's ffmpeg for now.
