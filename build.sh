#!/usr/bin/env bash
# Mister Download Manager's own ffmpeg: ffmpeg built from its release source with only what MDM
# uses (components.txt), in place of a general-purpose build ten times its size.
#
#   ./build.sh <target> <out dir>
#
#   win64, win32       Windows 7 SP1 and later, 64-bit and 32-bit (llvm-mingw, msvcrt: no
#                      Universal C Runtime needed, so no KB2999226 on Windows 7)
#   winarm64           Windows 10 and 11 on ARM (llvm-mingw, UCRT, which every such Windows has)
#   linux-x86_64,      Linux, any distribution: static programs (musl), nothing needed from the
#   linux-aarch64      system; run inside Alpine (the workflow's container)
#   macos-x86_64,      macOS 11 and later, on the Mac of that processor (Xcode's clang); the
#   macos-arm64        programs use only macOS's own libraries
#
# Windows builds run on Linux (x86-64) with curl, make, nasm, meson, ninja, pkg-config, python3,
# perl and zip. Every source (sources.txt) and the Windows toolchain is downloaded at a pinned
# version and checked against its SHA-256 before anything is unpacked; a mismatch stops the build.
# Windows: ffmpeg's libraries are DLLs that ffmpeg.exe and ffprobe.exe share, every other library
# linked into them. Linux and macOS: two static programs. Then: nothing but the system's own
# libraries is needed (checked at the end). The archive:
#
#   mdm-ffmpeg-<ffmpeg version>-<BUILD>-<target>.zip (Windows) or .tar.xz (Linux, macOS)
#     <same name>/bin/ ffmpeg[.exe], ffprobe[.exe] (and the DLLs on Windows), README.txt
#     (versions, sources and their SHA-256, the configure line) and each library's licence
#     (LICENSE-*.txt)
#
# Licences: Windows' builds are LGPL 2.1 or later (no --enable-gpl; TLS by Windows' own Schannel).
# Linux and macOS have no TLS of their own for a program, and yt-dlp hands a live stream's HLS over
# HTTPS to ffmpeg: OpenSSL 3 (Apache-2.0) is linked in, which makes those builds LGPL 3 or later
# (--enable-version3). Their certificates: the system's, where OpenSSL looks (/etc/ssl), or the
# file SSL_CERT_FILE names.
#
# Mister Download Manager installs this build as version <ffmpeg's major.minor>.<BUILD>
# (9.1.20261207): BUILD is this recipe's date, raised whenever the recipe changes. Reproducible
# where the tools allow: fixed timestamps in the archive (SOURCE_DATE_EPOCH, the recipe's date),
# no link timestamp in the Windows programs, sorted entries.
set -euo pipefail

TARGET=${1:?target: win64, win32, winarm64, linux-x86_64, linux-aarch64, macos-x86_64 or macos-arm64}
OUT=$(mkdir -p "${2:?out dir}" && cd "$2" && pwd)
HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-$PWD/ffmpeg-build-$TARGET}

BUILD=$(sed -n 's/^build *//p' "$HERE/sources.txt")
FFMPEG_VERSION=$(sed -n 's/^ffmpeg|https:\/\/ffmpeg.org\/releases\/ffmpeg-\([0-9.]*\)\.tar\.xz|.*/\1/p' "$HERE/sources.txt")
[ -n "$BUILD" ] && [ -n "$FFMPEG_VERSION" ] || { echo "sources.txt: no build date or ffmpeg version" >&2; exit 1; }
# ffmpeg's major.minor, the line MDM names its version by.
LINE=$(echo "$FFMPEG_VERSION" | cut -d. -f1-2)
export SOURCE_DATE_EPOCH=$(TZ=UTC date -u -d "${BUILD:0:4}-${BUILD:4:2}-${BUILD:6:2}" +%s 2>/dev/null \
  || TZ=UTC date -u -j -f %Y%m%d%H%M%S "${BUILD}000000" +%s)

case "$(uname -s)" in
  Darwin) JOBS=${JOBS:-$(sysctl -n hw.ncpu)}; sha256() { shasum -a 256 "$@"; } ;;
  *) JOBS=${JOBS:-$(nproc)}; sha256() { sha256sum "$@"; } ;;
esac

KIND= ; OPUS= ; VPX_AS= ; TOOLCHAIN= ; H264ASM=Yes
case "$TARGET" in
  win64) KIND=win; TOOLCHAIN=llvm-mingw-msvcrt; TRIPLE=x86_64-w64-mingw32; ARCH=x86_64; FAMILY=x86_64
    VPX=x86_64-win64-gcc; H264=x86_64; VPX_AS=--as=nasm; WINNT=0x0601 ;;
  win32) KIND=win; TOOLCHAIN=llvm-mingw-msvcrt; TRIPLE=i686-w64-mingw32; ARCH=x86; FAMILY=x86
    VPX=x86-win32-gcc; H264=i386; VPX_AS=--as=nasm; WINNT=0x0601 ;;
  # Opus can't ask Windows on ARM what the processor has: its NEON code always, as ARM64 has it.
  # OpenH264's ARM assembly is left out (its syntax isn't llvm-mingw's).
  winarm64) KIND=win; TOOLCHAIN=llvm-mingw-ucrt; TRIPLE=aarch64-w64-mingw32; ARCH=aarch64; FAMILY=aarch64
    VPX=arm64-win64-gcc; H264=arm64; OPUS=--disable-rtcd; H264ASM=No; WINNT=0x0A00 ;;
  linux-x86_64) KIND=linux; ARCH=x86_64; VPX=x86_64-linux-gcc; H264=x86_64; VPX_AS=--as=nasm; OSSL=linux-x86_64 ;;
  linux-aarch64) KIND=linux; ARCH=aarch64; VPX=arm64-linux-gcc; H264=arm64; OSSL=linux-aarch64 ;;
  macos-x86_64) KIND=macos; ARCH=x86_64; VPX=x86_64-darwin20-gcc; H264=x86_64; VPX_AS=--as=nasm; OSSL=darwin64-x86_64-cc ;;
  macos-arm64) KIND=macos; ARCH=arm64; VPX=arm64-darwin20-gcc; H264=arm64; OSSL=darwin64-arm64-cc ;;
  *) echo "unknown target $TARGET" >&2; exit 2 ;;
esac
# A source is for every target (all), Windows (win), or Linux and macOS (unix); the toolchains
# name themselves.
uses() {
  case "$1" in
    all) true ;;
    win) [ "$KIND" = win ] ;;
    unix) [ "$KIND" != win ] ;;
    *) [ "$1" = "$TOOLCHAIN" ] ;;
  esac
}

mkdir -p "$WORK/dl" "$WORK/src"
PREFIX="$WORK/prefix"
mkdir -p "$PREFIX/include" "$PREFIX/lib/pkgconfig"

# Each source, downloaded once, checked, unpacked into src/<name>.
fetch() {
  local name=$1 url=$2 sum=$3 file="$WORK/dl/${2##*/}"
  if [ ! -f "$file" ]; then curl -fsSL --retry 3 -o "$file.tmp" "$url" && mv "$file.tmp" "$file"; fi
  echo "$sum  $file" | sha256 -c --quiet - || { echo "$name: SHA-256 mismatch" >&2; rm -f "$file"; exit 1; }
  rm -rf "$WORK/src/$name" && mkdir -p "$WORK/src/$name"
  tar -xf "$file" -C "$WORK/src/$name" --strip-components=1
}
SOURCES=()
while IFS='|' read -r name url sum for; do
  case "$name" in ''|'#'*|build*) continue ;; esac
  SOURCES+=("$name|$url|$sum|$for")
  if uses "$for"; then fetch "$name" "$url" "$sum"; fi
done <"$HERE/sources.txt"
# mdm-ffmpeg's changes to FFmpeg's release source, each explained in its file (patches/).
for p in "$HERE"/patches/ffmpeg-*.patch; do
  patch -d "$WORK/src/ffmpeg" -p1 --forward <"$p"
done

case "$KIND" in
  win)
    export PATH="$WORK/src/$TOOLCHAIN/bin:$PATH"
    export CC=$TRIPLE-clang CXX=$TRIPLE-clang++ AR=llvm-ar RANLIB=llvm-ranlib NM=llvm-nm STRIP=llvm-strip
    # 32-bit: SSE2 (LAME's SSE code needs it; MDM's own 32-bit build needs it already). Every
    # library and ffmpeg see the same oldest Windows (_WIN32_WINNT: 7 for x64 and x86), so no
    # newer Windows function is called directly; the import check at the end proves it.
    SSE=; [ "$TARGET" = win32 ] && SSE="-msse2"
    OPT="-O2 $SSE -D_WIN32_WINNT=$WINNT -DWINVER=$WINNT"
    export CFLAGS="$OPT -I$PREFIX/include" CXXFLAGS="$OPT -I$PREFIX/include"
    export LDFLAGS="-L$PREFIX/lib -Wl,--no-insert-timestamp"
    SYSROOT="$WORK/src/$TOOLCHAIN/$TRIPLE/lib"
    HOST=$TRIPLE ;;
  linux)
    export CC=gcc CXX=g++ AR=ar RANLIB=ranlib NM=nm STRIP=strip
    export CFLAGS="-O2 -fPIC -I$PREFIX/include" CXXFLAGS="-O2 -fPIC -I$PREFIX/include" LDFLAGS="-L$PREFIX/lib"
    HOST= ;;
  macos)
    export MACOSX_DEPLOYMENT_TARGET=11.0
    export CC=clang CXX=clang++ AR=ar RANLIB=ranlib NM=nm STRIP=strip
    export CFLAGS="-O2 -arch $ARCH -I$PREFIX/include" CXXFLAGS="-O2 -arch $ARCH -I$PREFIX/include"
    export LDFLAGS="-arch $ARCH -L$PREFIX/lib"
    HOST= ;;
esac
host() { [ -n "$HOST" ] && echo "--host=$HOST" || true; }
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig" PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"

# zlib (PNG pictures, compressed MKV and MP4 headers), compiled from its sources as they are.
( cd "$WORK/src/zlib"
  # Linux and macOS: what zlib's ./configure would set there (unistd.h and stdarg.h are present),
  # so zlib and everything built against it see the same zconf.h.
  if [ "$KIND" != win ]; then
    perl -pi -e 's/^#if HAVE_UNISTD_H-0 /#if 1 /; s/^#if HAVE_STDARG_H-0 /#if 1 /' zconf.h
    [ "$(grep -c '^#if 1 .*may be set to #if 1 by ./configure' zconf.h)" = 2 ] || { echo "zconf.h: unexpected" >&2; exit 1; }
  fi
  for c in adler32 compress crc32 deflate gzclose gzlib gzread gzwrite infback inffast inflate \
           inftrees trees uncompr zutil; do $CC $CFLAGS -c $c.c -o $c.o; done
  $AR rcs "$PREFIX/lib/libz.a" ./*.o
  cp zlib.h zconf.h "$PREFIX/include/"
  printf 'prefix=%s\nlibdir=${prefix}/lib\nincludedir=${prefix}/include\n\nName: zlib\nDescription: zlib\nVersion: 1.4\nLibs: -L${libdir} -lz\nCflags: -I${includedir}\n' \
    "$PREFIX" >"$PREFIX/lib/pkgconfig/zlib.pc" )

# LAME: MP3.
( cd "$WORK/src/lame"
  ./configure $(host) --prefix="$PREFIX" --disable-shared --enable-static --with-pic \
    --disable-frontend --disable-decoder --disable-gtktest
  make -j"$JOBS" >/dev/null && make install >/dev/null )

# Opus.
( cd "$WORK/src/opus"
  ./configure $(host) --prefix="$PREFIX" --disable-shared --enable-static --with-pic \
    --disable-doc --disable-extra-programs --disable-stack-protector $OPUS
  make -j"$JOBS" >/dev/null && make install >/dev/null )

# libvpx: the VP9 encoder only (ffmpeg decodes VP8 and VP9 itself).
( cd "$WORK/src/libvpx"
  pic=; [ "$KIND" = linux ] && pic=--enable-pic
  if [ "$KIND" = win ]; then export CROSS=$TRIPLE-; fi
  ./configure --target=$VPX --prefix="$PREFIX" --disable-shared --enable-static $pic \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    --disable-vp8 --disable-vp9-decoder --enable-vp9-encoder $VPX_AS
  make -j"$JOBS" >/dev/null && make install >/dev/null )

# OpenH264: H.264 for an exact part in an MP4.
( cd "$WORK/src/openh264"
  case "$KIND" in
    win) make -j"$JOBS" OS=mingw_nt ARCH=$H264 USE_ASM=$H264ASM CC=$CC CXX=$CXX AR=$AR \
           CFLAGS_OPT="-O2 -D_WIN32_WINNT=$WINNT" PREFIX="$PREFIX" install-static >/dev/null ;;
    linux) make -j"$JOBS" OS=linux ARCH=$H264 USE_ASM=Yes PREFIX="$PREFIX" install-static >/dev/null ;;
    macos) make -j"$JOBS" OS=darwin ARCH=$H264 USE_ASM=Yes CC="$CC -arch $ARCH" CXX="$CXX -arch $ARCH" \
             PREFIX="$PREFIX" install-static >/dev/null ;;
  esac )

# dav1d: AV1, for an exact part of an AV1 video.
cross=()
if [ "$KIND" = win ]; then
  cat >"$WORK/cross-$TARGET.ini" <<EOF
[binaries]
c = '$TRIPLE-clang'
cpp = '$TRIPLE-clang++'
ar = 'llvm-ar'
strip = 'llvm-strip'
windres = '$TRIPLE-windres'
nasm = 'nasm'
[built-in options]
c_args = ['-D_WIN32_WINNT=$WINNT', '-DWINVER=$WINNT']
[host_machine]
system = 'windows'
cpu_family = '$FAMILY'
cpu = '$FAMILY'
endian = 'little'
EOF
  cross=(--cross-file "$WORK/cross-$TARGET.ini")
fi
( cd "$WORK/src/dav1d"
  meson setup build ${cross[@]+"${cross[@]}"} --prefix="$PREFIX" --libdir=lib --buildtype=release \
    --default-library=static -Denable_tools=false -Denable_tests=false >/dev/null
  ninja -C build install >/dev/null )

# OpenSSL (Linux, macOS): TLS for HTTPS, static, without its programs, engines or legacy ciphers;
# the system's certificates where OpenSSL looks for them (/etc/ssl).
if [ "$KIND" != win ]; then
  ( cd "$WORK/src/openssl"
    # Its own target's flags (the processor, -O3), not the ones above.
    env -u CFLAGS -u CXXFLAGS -u LDFLAGS ./Configure $OSSL --prefix="$PREFIX" --libdir=lib \
      --openssldir=/etc/ssl no-shared no-module no-engine no-dso no-legacy no-tests no-apps \
      no-docs no-ui-console no-comp no-ssl3 no-weak-ssl-ciphers >/dev/null
    env -u CFLAGS -u CXXFLAGS -u LDFLAGS make -j"$JOBS" build_libs >/dev/null
    env -u CFLAGS -u CXXFLAGS -u LDFLAGS make install_dev >/dev/null )
fi

# Windows: the static libraries' own .pc files may name C++'s and pthreads' import libraries,
# linked from the toolchain's static archives instead (below), so no DLL of theirs is needed.
if [ "$KIND" = win ]; then sed -i -E 's/ -l(stdc\+\+|c\+\+|pthread)\b//g' "$PREFIX"/lib/pkgconfig/*.pc; fi

# ffmpeg: everything off, then the components MDM uses.
enable=()
while read -r kind name _; do
  case "$kind" in ''|'#'*) continue ;; esac
  enable+=("--enable-$kind=$name")
done <"$HERE/components.txt"

case "$KIND" in
  win)
    system=(--enable-cross-compile --target-os=mingw32 --arch=$ARCH --cross-prefix=$TRIPLE-
      --cc="$CC" --cxx="$CXX" --windres=$TRIPLE-windres --ar=llvm-ar --ranlib=llvm-ranlib
      --nm=llvm-nm --strip=llvm-strip --extra-ldflags="$LDFLAGS"
      --extra-libs="$SYSROOT/libc++.a $SYSROOT/libunwind.a $SYSROOT/libwinpthread.a"
      --disable-static --enable-shared --enable-w32threads --enable-schannel) ;;
  linux)
    # One static program each: musl's libc, libstdc++ (OpenH264 is C++) and the rest linked in.
    system=(--extra-ldflags="-L$PREFIX/lib -static" --extra-libs="-lstdc++ -lm -lpthread"
      --enable-static --disable-shared --enable-pthreads --enable-version3 --enable-openssl) ;;
  macos)
    system=(--arch=$ARCH --cc="$CC" --cxx="$CXX" --extra-ldflags="$LDFLAGS" --extra-libs="-lc++"
      --enable-static --disable-shared --enable-pthreads --enable-version3 --enable-openssl) ;;
esac

build="$WORK/src/ffmpeg/build"
mkdir -p "$build"
( cd "$build"
  ../configure --prefix="$WORK/ffmpeg" ${system[@]+"${system[@]}"} --pkg-config=pkg-config \
    --pkg-config-flags=--static --extra-cflags="$CFLAGS" \
    --disable-everything --disable-autodetect --disable-debug --disable-doc \
    --disable-avdevice --disable-ffplay --enable-network --enable-zlib \
    --enable-libmp3lame --enable-libopus --enable-libvpx --enable-libopenh264 --enable-libdav1d \
    "${enable[@]}" >"$WORK/configure.txt" || { tail -n 40 ffbuild/config.log >&2; exit 1; }
  make -j"$JOBS" >/dev/null && make install >/dev/null )

# Every component asked for must be in (configure drops one whose library it couldn't find).
python3 - "$HERE/components.txt" "$build/config_components.h" <<'EOF'
import re, sys
wanted = [l.split()[:2] for l in open(sys.argv[1]) if l.strip() and not l.startswith("#")]
have = set(re.findall(r"#define CONFIG_(\w+) 1", open(sys.argv[2]).read()))
missing = [f"{k} {n}" for k, n in wanted if f"{n}_{k}".upper() not in have]
sys.exit("not built: " + ", ".join(missing) if missing else 0)
EOF

name="mdm-ffmpeg-$LINE-$BUILD-$TARGET"
pack="$WORK/pack/$name"
rm -rf "$WORK/pack"
src="$WORK/src"
bin="$pack/bin"
mkdir -p "$bin"
if [ "$KIND" = win ]; then
  cp "$WORK/ffmpeg/bin/"*.exe "$WORK/ffmpeg/bin/"*.dll "$bin/"
  $STRIP --strip-unneeded "$bin/"*
  cp "$src/ffmpeg/COPYING.LGPLv2.1" "$bin/LICENSE-ffmpeg.txt"
else
  cp "$WORK/ffmpeg/bin/ffmpeg" "$WORK/ffmpeg/bin/ffprobe" "$bin/"
  if [ "$KIND" = macos ]; then strip -x "$bin/ffmpeg" "$bin/ffprobe"; codesign --force -s - "$bin/ffmpeg" "$bin/ffprobe"
  else $STRIP --strip-unneeded "$bin/ffmpeg" "$bin/ffprobe"; fi
  cp "$src/ffmpeg/COPYING.LGPLv3" "$bin/LICENSE-ffmpeg.txt"
  cp "$src/ffmpeg/COPYING.GPLv3" "$bin/LICENSE-ffmpeg-GPLv3.txt"
  cp "$src/openssl/LICENSE.txt" "$bin/LICENSE-openssl.txt"
fi
cp "$src/zlib/LICENSE" "$bin/LICENSE-zlib.txt"
cp "$src/lame/COPYING" "$bin/LICENSE-lame.txt"
cp "$src/opus/COPYING" "$bin/LICENSE-opus.txt"
cat "$src/libvpx/LICENSE" "$src/libvpx/PATENTS" >"$bin/LICENSE-libvpx.txt"
cp "$src/openh264/LICENSE" "$bin/LICENSE-openh264.txt"
cp "$src/dav1d/COPYING" "$bin/LICENSE-dav1d.txt"
{
  echo "ffmpeg $FFMPEG_VERSION for Mister Download Manager ($TARGET, build $BUILD)"
  echo "https://github.com/anefzaoui/mdm-ffmpeg"
  echo
  if [ "$KIND" = win ]; then
    echo "FFmpeg is licensed under the GNU Lesser General Public License 2.1 or later"
    echo "(LICENSE-ffmpeg.txt); this build enables no GPL part. It contains LAME (LGPL),"
    echo "Opus, libvpx, OpenH264, dav1d (BSD) and zlib (zlib licence): LICENSE-*.txt."
  else
    echo "FFmpeg is licensed under the GNU Lesser General Public License; this build is LGPL"
    echo "version 3 or later (LICENSE-ffmpeg.txt, with the GPL 3 it adds to in"
    echo "LICENSE-ffmpeg-GPLv3.txt), as it contains OpenSSL 3 (Apache License 2.0). It enables no"
    echo "GPL part. It contains LAME (LGPL), Opus, libvpx, OpenH264, dav1d (BSD), zlib (zlib"
    echo "licence) and OpenSSL: LICENSE-*.txt."
  fi
  echo "OpenH264 here is built from its source, not Cisco's binary."
  echo
  echo "The source of everything in it: the release's mdm-ffmpeg-$LINE-$BUILD-sources.tar, and"
  echo "the recipe at https://github.com/anefzaoui/mdm-ffmpeg/tree/$LINE-$BUILD (build.sh,"
  echo "components.txt, sources.txt, and the changes to FFmpeg's source in patches/:"
  echo "$(cd "$HERE/patches" && echo ffmpeg-*.patch)). Sources (SHA-256):"
  for s in "${SOURCES[@]}"; do
    IFS='|' read -r n u h for <<<"$s"
    if uses "$for"; then echo "  $u"; echo "    $h"; fi
  done
  echo
  echo "Configured with:"
  grep -o 'FFMPEG_CONFIGURATION "[^"]*"' "$build/config.h" | sed 's/^FFMPEG_CONFIGURATION //; s/"//g' \
    | sed "s#$WORK#<build>#g" | fold -s -w 100 | sed 's/^/  /'
} >"$bin/README.txt"
if [ "$KIND" = win ]; then sed -i 's/$/\r/' "$bin/"*.txt; fi

case "$KIND" in
  win)
    # Nothing but Windows' own DLLs and its own; on x64 and x86 not even the Universal C Runtime
    # (api-ms-win-crt-*), which a Windows 7 without KB2999226 lacks.
    python3 - "$bin" "$TOOLCHAIN" <<'EOF'
import pathlib, re, subprocess, sys
own = {p.name.lower() for p in pathlib.Path(sys.argv[1]).glob("*.dll")}
crt = r"msvcrt" if sys.argv[2].endswith("msvcrt") else r"api-ms-win-crt-[a-z0-9-]+"
system = re.compile(r"(kernel32|user32|advapi32|bcrypt|ncrypt|crypt32|secur32|ws2_32|ole32|shell32|"
                    r"shlwapi|psapi|gdi32|" + crt + r")\.dll")
bad = []
for f in sorted(pathlib.Path(sys.argv[1]).glob("*.[ed][xl][el]")):
    out = subprocess.run(["llvm-readobj", "--coff-imports", str(f)], capture_output=True, text=True, check=True).stdout
    dlls = sorted({d.lower() for d in re.findall(r"Name: (\S+\.dll)", out, re.I)})
    print(f.name, ", ".join(dlls))
    for dll in dlls:
        if dll not in own and not system.fullmatch(dll):
            bad.append(f"{f.name} needs {dll}")
sys.exit("\n".join(bad) if bad else 0)
EOF
    ;;
  linux)
    # Static: no interpreter, no shared library.
    for f in "$bin/ffmpeg" "$bin/ffprobe"; do
      if readelf -d "$f" 2>/dev/null | grep -q NEEDED || readelf -l "$f" | grep -q INTERP; then
        echo "$f isn't static" >&2; readelf -d "$f" >&2; exit 1
      fi
      echo "$(basename "$f"): static"
    done ;;
  macos)
    # Only macOS's own libraries.
    for f in "$bin/ffmpeg" "$bin/ffprobe"; do
      otool -L "$f"
      if otool -L "$f" | tail -n +2 | awk '{print $1}' | grep -v -E '^/usr/lib/|^/System/Library/'; then
        echo "$f needs a library macOS doesn't have" >&2; exit 1
      fi
    done ;;
esac

# The archive: fixed timestamps and order.
find "$pack" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + 2>/dev/null \
  || find "$pack" -exec touch -h -t "$(date -u -r "$SOURCE_DATE_EPOCH" +%Y%m%d%H%M.%S)" {} +
( cd "$WORK/pack"
  if [ "$KIND" = win ]; then
    rm -f "$OUT/$name.zip"
    find "$name" -print | LC_ALL=C sort | TZ=UTC zip -qX -@ "$OUT/$name.zip"
    ls -l "$OUT/$name.zip"
  else
    rm -f "$OUT/$name.tar.xz"
    find "$name" -print | LC_ALL=C sort >"$WORK/files.txt"
    if tar --version 2>/dev/null | grep -q GNU; then
      tar --no-recursion --owner=0 --group=0 --numeric-owner --mtime="@$SOURCE_DATE_EPOCH" \
        -T "$WORK/files.txt" -cf - | xz -9 -T1 >"$OUT/$name.tar.xz"
    else
      tar --no-recursion --uid 0 --gid 0 --numeric-owner -T "$WORK/files.txt" -cf - | xz -9 -T1 >"$OUT/$name.tar.xz"
    fi
    ls -l "$OUT/$name.tar.xz"
  fi )
du -k "$bin"/* | sort -n
