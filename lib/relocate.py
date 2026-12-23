#!/usr/bin/env python3
"""Makes a copied installation independent of the one it was copied from.

Usage: relocate.py OLD NEW DIRECTORY...

OLD and NEW are the directories of the two instances, and the DIRECTORY
arguments are what was copied to NEW. PostgreSQL finds its files relative to its
binaries, but the run path in the binaries and libraries names OLD: without this,
the copy would load libpq, or a library of a component, from the other instance,
and fail once that is deleted.

A run path is replaced in place by one relative to the file ($ORIGIN), which is
shorter. Text files, such as Makefile.global of PGXS, get NEW for OLD.
"""
import os
import re
import struct
import sys

SHT_DYNAMIC, SHT_DYNSYM = 6, 11
DT_NULL, DT_RPATH, DT_RUNPATH = 0, 15, 29


def relocate_elf(path, data, old, new):
    """Returns the bytes of the file with the new run path, or None if it needs none."""
    old_bytes = os.fsencode(old)
    if data[4:6] != b"\x02\x01":
        if old_bytes in data:
            raise ValueError("only 64-bit little-endian files are supported")
        return None
    data = bytearray(data)
    offset, = struct.unpack_from("<Q", data, 40)
    size, count = struct.unpack_from("<HH", data, 58)
    sections = [struct.unpack_from("<IIQQQQIIQQ", data, offset + i * size) for i in range(count)]
    dynamic = next((s for s in sections if s[1] == SHT_DYNAMIC), None)
    if dynamic is None:
        return None
    strings = sections[dynamic[6]][4]

    run_paths = []
    for entry in range(dynamic[4], dynamic[4] + dynamic[5], 16):
        tag, value = struct.unpack_from("<qQ", data, entry)
        if tag == DT_NULL:
            break
        if tag in (DT_RPATH, DT_RUNPATH):
            run_paths.append(value)

    changed = False
    for value in run_paths:
        start = strings + value
        end = data.index(0, start)
        current = os.fsdecode(bytes(data[start:end]))
        entries = []
        for entry in current.split(":"):
            if entry == old or entry.startswith(old + "/"):
                target = new + entry[len(old):]
                entry = "$ORIGIN/" + os.path.relpath(target, os.path.dirname(path))
            entries.append(entry)
        result = os.fsencode(":".join(entries))
        if result == bytes(data[start:end]):
            continue
        if len(result) > end - start:
            raise ValueError(f"no room for the run path {os.fsdecode(result)}")
        # A linker may let a symbol name be the end of another string
        for s in sections:
            if s[1] == SHT_DYNSYM:
                for symbol in range(s[4], s[4] + s[5], 24):
                    name, = struct.unpack_from("<I", data, symbol)
                    if value < name <= value + end - start:
                        raise ValueError("a symbol name shares the string of the run path")
        data[start:end] = result + bytes(end - start - len(result))
        changed = True
    return bytes(data) if changed else None


def main():
    old, new = (os.path.abspath(a) for a in sys.argv[1:3])
    # The name of an instance can be the start of that of another
    text_path = re.compile(re.escape(os.fsencode(old)) + rb"(?![A-Za-z0-9._-])")
    for top in sys.argv[3:]:
        for directory, _, names in os.walk(top):
            for name in names:
                path = os.path.join(directory, name)
                if os.path.islink(path) or not os.path.isfile(path):
                    continue
                with open(path, "rb") as f:
                    data = f.read()
                if data[:4] == b"\x7fELF":
                    try:
                        result = relocate_elf(path, data, old, new)
                    except (ValueError, struct.error, IndexError) as e:
                        sys.exit(f"{path}: {e}")
                elif b"\0" not in data[:8192] and text_path.search(data):
                    result = text_path.sub(lambda _: os.fsencode(new), data)
                else:
                    continue
                if result is None:
                    continue
                # A new file, as this one may share its blocks, with the same times,
                # which 'make' looks at
                stat = os.stat(path)
                with open(path + ".new", "wb") as f:
                    f.write(result)
                os.chmod(path + ".new", stat.st_mode)
                os.utime(path + ".new", ns=(stat.st_atime_ns, stat.st_mtime_ns))
                os.replace(path + ".new", path)


main()
