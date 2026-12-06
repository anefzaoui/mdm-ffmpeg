#!/usr/bin/env python3
"""Windows 7 import check: can a bare Windows 7 SP1 load these programs?

Windows refuses to load a program, or a DLL it loads, that imports a function its system DLLs
don't export ("The procedure entry point ... could not be located", or Python's "Failed to load
Python DLL ... The specified procedure could not be found"). This reads the import tables of
Windows programs (PE files, 32- and 64-bit; no other tool needed) and looks every imported
function up in what Windows 7 SP1 really exports: `pins/win7-sp1-exports-<arch>.txt`, the export
tables of a bare Windows 7 SP1's system DLLs (no update installed), written by `exports` below
from the DLLs themselves.

    python scripts/win7_imports.py check --arch x64|x86 <file or folder>...
        every .exe/.dll/.pyd in the files and folders, as one program: a DLL among them is
        found there first (app-local, as Windows does), its forwarders followed
    python scripts/win7_imports.py pyinstaller --arch x64|x86 <yt-dlp.exe>
        the same for the exe and everything its PyInstaller archive carries
        (needs PyInstaller importable)
    python scripts/win7_imports.py exports <dir of Windows 7 system DLLs> <out.txt>
        write an export list (`dll!function` lines) from a Windows 7 machine's DLLs

Delay-loaded imports are checked too (they fail where they are first called). The check also
fails on a program (.exe) whose header asks for a newer Windows than 7 (operating system or
subsystem version above 6.1). The few functions an update adds, which these builds need and check for themselves
at start, are allowed with a note (`NEEDS_UPDATE`).
"""

import os
import pathlib
import struct
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
WIN7 = (6, 1)
PE_SUFFIXES = (".exe", ".dll", ".pyd")

# Functions a bare Windows 7 SP1 lacks that these builds may import anyway, because the program
# checks for them before anything needs them and says what to install.
NEEDS_UPDATE = {
    # Python 3.9+ (python3XX.dll) imports these; KB2533623, replaced by KB3063858, adds them to
    # Windows 7 SP1. The patched PyInstaller bootloader checks for AddDllDirectory first and
    # names the update (scripts/patch_bootloader.py).
    "kernel32.dll!AddDllDirectory": "KB3063858",
    "kernel32.dll!RemoveDllDirectory": "KB3063858",
    "kernel32.dll!SetDefaultDllDirectories": "KB3063858",
}


class PE:
    def __init__(self, path, data):
        self.path = path
        self.data = data
        if data[:2] != b"MZ":
            raise ValueError(f"{path}: not a Windows program")
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        if data[pe : pe + 4] != b"PE\0\0":
            raise ValueError(f"{path}: no PE header")
        count = struct.unpack_from("<H", data, pe + 6)[0]
        opt_size = struct.unpack_from("<H", data, pe + 20)[0]
        opt = pe + 24
        magic = struct.unpack_from("<H", data, opt)[0]
        if magic == 0x20B:
            self.wide, dirs = True, opt + 112
        elif magic == 0x10B:
            self.wide, dirs = False, opt + 96
        else:
            raise ValueError(f"{path}: unknown optional header {magic:#x}")
        self.os_version = struct.unpack_from("<HH", data, opt + 40)
        self.subsystem_version = struct.unpack_from("<HH", data, opt + 48)
        self.dirs = [struct.unpack_from("<II", data, dirs + 8 * i) for i in range(16)]
        self.sections = []
        sec = opt + opt_size
        for i in range(count):
            vsize, va, rsize, raw = struct.unpack_from("<IIII", data, sec + 40 * i + 8)
            self.sections.append((va, max(vsize, rsize), raw))

    def off(self, rva):
        for va, size, raw in self.sections:
            if va <= rva < va + size:
                return raw + rva - va
        raise ValueError(f"{self.path}: RVA {rva:#x} outside the sections")

    def cstr(self, rva):
        o = self.off(rva)
        return self.data[o : self.data.index(b"\0", o)].decode("ascii", "replace")

    def _thunks(self, rva):
        size, fmt, flag = (8, "<Q", 1 << 63) if self.wide else (4, "<I", 1 << 31)
        o = self.off(rva)
        while True:
            (v,) = struct.unpack_from(fmt, self.data, o)
            if not v:
                return
            yield f"#{v & 0xFFFF}" if v & flag else self.cstr((v & 0x7FFFFFFF) + 2)
            o += size

    def imports(self):
        """[(dll, function or '#ordinal', delayed)]"""
        out = []
        rva, _ = self.dirs[1]
        if rva:
            o = self.off(rva)
            while True:
                ilt, _, _, name, iat = struct.unpack_from("<IIIII", self.data, o)
                if not name:
                    break
                dll = self.cstr(name)
                out += [(dll, f, False) for f in self._thunks(ilt or iat)]
                o += 20
        rva, _ = self.dirs[13]
        if rva:
            o = self.off(rva)
            while True:
                attrs, name, _, _, _, int_rva, _, _ = struct.unpack_from("<8I", self.data, o)
                if not name:
                    break
                base = 0 if attrs & 1 else None  # old-style delay tables hold VAs: not used by MSVC
                if base is None:
                    raise ValueError(f"{self.path}: old-style delay-load table")
                dll = self.cstr(name)
                out += [(dll, f, True) for f in self._thunks(int_rva)]
                o += 32
        return out

    def exports(self):
        """{name: forwarder or None}, plus '#ordinal' keys"""
        rva, size = self.dirs[0]
        if not rva:
            return {}
        o = self.off(rva)
        _, _, _, _, _, base, nfuncs, nnames, funcs, names, ords = struct.unpack_from("<IIHHIIIIIII", self.data, o)
        targets = [struct.unpack_from("<I", self.data, self.off(funcs) + 4 * i)[0] for i in range(nfuncs)]

        def forwarder(t):
            return self.cstr(t) if rva <= t < rva + size else None

        out = {}
        for i in range(nnames):
            n = struct.unpack_from("<I", self.data, self.off(names) + 4 * i)[0]
            idx = struct.unpack_from("<H", self.data, self.off(ords) + 2 * i)[0]
            out[self.cstr(n)] = forwarder(targets[idx])
        for i, t in enumerate(targets):
            if t:
                out[f"#{base + i}"] = forwarder(t)
        return out


def load_exports(arch):
    path = ROOT / "pins" / f"win7-sp1-exports-{arch}.txt"
    table = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        dll, _, rest = line.partition("!")
        name, _, fwd = rest.partition(" -> ")
        table.setdefault(dll.lower(), {})[name] = fwd or None
    return table


class Checker:
    def __init__(self, arch, files):
        self.arch = arch
        self.system = load_exports(arch)
        self.local = {}  # lower-case DLL name -> PE
        self.files = []
        for name, data in files:
            pe = PE(name, data)
            self.files.append(pe)
            base = os.path.basename(name.rsplit(":", 1)[-1].replace("\\", "/")).lower()
            if base.endswith(".dll"):
                self.local.setdefault(base, pe)
        self.local_exports = {}
        self.problems = []
        self.notes = set()

    def exports_of(self, dll):
        dll = dll.lower()
        if not dll.endswith(".dll"):
            dll += ".dll"
        if dll in self.local:
            if dll not in self.local_exports:
                self.local_exports[dll] = self.local[dll].exports()
            return self.local_exports[dll], f"{dll} (carried)"
        if dll in self.system:
            return self.system[dll], f"{dll} (Windows 7 SP1)"
        return None, dll

    def resolve(self, dll, func, depth=0):
        """None if found, else the reason it is not."""
        exports, where = self.exports_of(dll)
        if exports is None and dll.lower().startswith("api-ms-win-"):
            # An API set name a carried DLL forwards to: Windows 7's API set schema maps those
            # to these DLLs.
            for host in ("kernelbase.dll", "kernel32.dll", "ntdll.dll", "advapi32.dll"):
                if func in self.system.get(host, {}):
                    return None
            return f"API set {dll} has no {func} on Windows 7 SP1"
        if exports is None:
            return f"{dll} is not on a bare Windows 7 SP1 and not carried"
        if func not in exports:
            return f"{where} does not export it"
        fwd = exports[func]
        # Forwarders inside Windows' own DLLs are Windows' business; a carried DLL's are ours.
        if fwd and where.endswith("(carried)") and depth < 8:
            target, _, tfunc = fwd.rpartition(".")
            reason = self.resolve(target, tfunc, depth + 1)
            if reason:
                return f"forwarded to {fwd}: {reason}"
        return None

    def run(self):
        for pe in self.files:
            name = pe.path
            # Windows checks these header versions for a program, not for the DLLs it loads (the
            # Universal C Runtime's redistributable DLLs say 10.0 and load on Windows 7).
            for label, ver in (("operating system", pe.os_version), ("subsystem", pe.subsystem_version)):
                if ver > WIN7 and name.lower().endswith(".exe"):
                    self.problems.append(f"{name}: its header asks for Windows {ver[0]}.{ver[1]} ({label} version); Windows 7 is 6.1")
            for dll, func, delayed in pe.imports():
                reason = self.resolve(dll, func)
                if not reason:
                    continue
                key = f"{dll.lower()}!{func}"
                if key in NEEDS_UPDATE:
                    self.notes.add(f"{key}: not on a bare SP1, added by {NEEDS_UPDATE[key]} (checked at start)")
                    continue
                kind = "delay-loaded " if delayed else ""
                self.problems.append(f"{name}: {kind}{dll}!{func}: {reason}")
        for note in sorted(self.notes):
            print(f"note: {note}")
        for problem in self.problems:
            print(f"FAIL: {problem}")
        imports = sum(len(pe.imports()) for pe in self.files)
        print(f"{len(self.files)} files, {imports} imports checked against Windows 7 SP1 ({self.arch}): "
              f"{len(self.problems)} problem(s)")
        return not self.problems


def gather(paths):
    files = []
    for p in map(pathlib.Path, paths):
        if p.is_dir():
            files += [(str(f), f.read_bytes()) for f in sorted(p.rglob("*")) if f.suffix.lower() in PE_SUFFIXES]
        else:
            files.append((str(p), p.read_bytes()))
    return files


def gather_pyinstaller(exe):
    from PyInstaller.archive.readers import CArchiveReader

    files = [(exe, pathlib.Path(exe).read_bytes())]
    reader = CArchiveReader(exe)
    for name in reader.toc:
        if name.lower().endswith(PE_SUFFIXES):
            files.append((f"{os.path.basename(exe)}:{name}", reader.extract(name)))
    return files


def write_exports(folder, out):
    lines = ["# Export tables of a bare Windows 7 SP1's system DLLs (no update installed),",
             "# written by scripts/win7_imports.py exports. `dll!function` or `dll!function -> forwarder`."]
    for f in sorted(pathlib.Path(folder).glob("*.dll"), key=lambda p: p.name.lower()):
        pe = PE(f.name, f.read_bytes())
        for name, fwd in sorted(pe.exports().items(), key=lambda kv: kv[0]):
            lines.append(f"{f.name.lower()}!{name}" + (f" -> {fwd}" if fwd else ""))
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines) + "\n")
    print(f"{len(lines) - 2} exports written to {out}")


def main():
    args = sys.argv[1:]
    if not args:
        sys.exit(__doc__)
    cmd = args.pop(0)
    if cmd == "exports":
        write_exports(*args)
        return
    if len(args) < 3 or args[0] != "--arch" or args[1] not in ("x64", "x86"):
        sys.exit(__doc__)
    arch, paths = args[1], args[2:]
    if cmd == "check":
        files = gather(paths)
    elif cmd == "pyinstaller":
        files = gather_pyinstaller(paths[0])
    else:
        sys.exit(__doc__)
    if not Checker(arch, files).run():
        sys.exit(1)


if __name__ == "__main__":
    main()
