"""Check .NET 10 bundle v6 entries before shipping a Windows desktop build."""
import struct
import sys
from collections import Counter
from pathlib import Path

NATIVE = {"D3DCompiler_47_cor3.dll", "PenImc_cor3.dll", "PresentationNative_cor3.dll",
          "vcruntime140_cor3.dll", "wpfgfx_cor3.dll"}
SIGNATURE = bytes.fromhex("8b1202b96a612038727b930214d7a03213f5b9e6efae3318ee3b2dce24b36aae")


def entries(data):
    header, = struct.unpack_from("<q", data, data.index(SIGNATURE) - 8)
    major, minor, count = struct.unpack_from("<IIi", data, header)
    if (major, minor) != (6, 0) or not 0 < count < 10000:
        raise ValueError("Review the new .NET bundle format before packaging")
    cursor = header + 12

    def read_string():
        nonlocal cursor
        size = 0
        for shift in range(0, 35, 7):
            byte = data[cursor]
            cursor += 1
            size |= (byte & 127) << shift
            if byte < 128:
                cursor += size
                return data[cursor-size:cursor].decode("utf-8")
        raise ValueError("Bad .NET bundle string")

    read_string()  # Bundle ID
    cursor += 32  # deps.json and runtimeconfig.json descriptors
    flags, = struct.unpack_from("<Q", data, cursor)
    if flags:
        raise ValueError("Unexpected bundle flags, possible extract-all mode")
    cursor += 8
    for _ in range(count):
        offset, size, compressed, kind = struct.unpack_from("<qqqB", data, cursor)
        cursor += 25
        path = read_string()
        if offset < 0 or min(size, compressed) < 0 or offset + (compressed or size) > header:
            raise ValueError("Invalid bundle entry: " + path)
        yield path, kind, offset, size, compressed


def check(data, directory):
    counts = Counter()
    for path, kind, *_ in entries(data):
        if kind not in (1, 3, 4):
            raise ValueError("Bundle contains an entry requiring disk extraction: " + path)
        counts[kind] += 1
    if not counts[1] or counts[3] != 1 or counts[4] != 1:
        raise ValueError("Incomplete .NET bundle")
    names = {path.name for path in directory.iterdir()}
    diff = names ^ (NATIVE | {"TaskIsland.exe"})
    if diff:
        raise ValueError("Missing or unexpected publish files: " + ", ".join(sorted(diff)))
    for name in names:
        path = directory / name
        if path.is_symlink() or not path.is_file() or path.stat().st_size == 0:
            raise ValueError("Invalid publish file: " + name)
    print(f"Verified bundle: {counts[1]} managed assemblies, no extractable files, {len(NATIVE)} adjacent native DLLs")


if __name__ == "__main__":
    directory = Path(sys.argv[1])
    check((directory / "TaskIsland.exe").read_bytes(), directory)
