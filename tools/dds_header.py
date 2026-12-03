# -*- coding: utf-8 -*-
"""dds_header.py -- inspect / validate BG3 icon DDS headers.

A wrong header crashes the game at startup, so every new DDS must be compared
against a known-good vanilla texture before it is packed.

Usage:
  python tools/dds_header.py <file.dds> [file2.dds ...]
  python tools/dds_header.py --compare <new.dds> <reference.dds>
  python tools/dds_header.py --batch <dir>

Checks (BC1/BC2/BC3):
  * magic == "DDS "
  * dwSize == 124
  * dwFlags: CAPS|HEIGHT|WIDTH|PIXELFORMAT|MIPMAPCOUNT|LINEARSIZE == 0xA1007
  * pitchOrLinearSize == top-mip byte size
  * mip count matches the full chain (log2(w)+1)
  * fourcc is DXT1/DXT3/DXT5 and file size == 128 + payload of the whole chain
  * caps == 0x401008 (TEXTURE|COMPLEX|MIPMAP), caps2 == 0
"""
import os
import struct
import sys

DDSD = {
    0x1: "CAPS", 0x2: "HEIGHT", 0x4: "WIDTH", 0x8: "PITCH",
    0x1000: "PIXELFORMAT", 0x20000: "MIPMAPCOUNT", 0x80000: "LINEARSIZE",
}
DDSCAPS = {0x8: "COMPLEX", 0x1000: "TEXTURE", 0x400000: "MIPMAP"}
DDPF = {0x1: "ALPHAPIXELS", 0x2: "ALPHA", 0x4: "FOURCC", 0x40: "RGB", 0x200: "YUV"}

EXPECT_FLAGS = 0xA1007
EXPECT_CAPS = 0x401008

BLOCK_BYTES = {"DXT1": 8, "DXT3": 16, "DXT5": 16}


def _bits(v, table):
    return "|".join(n for b, n in table.items() if v & b) or "0"


def read_header(path):
    with open(path, "rb") as fh:
        data = fh.read(128)
    if len(data) < 128:
        raise ValueError("%s: shorter than a DDS header" % path)
    (magic, size, flags, height, width, pitch, depth, mips,
     reserved) = struct.unpack("<4sIIIIIII44s", data[:76])
    (pf_size, pf_flags, fourcc, rgb_bits, rmask, gmask, bmask,
     amask) = struct.unpack("<II4sIIIII", data[76:108])
    caps, caps2, caps3, caps4, _r = struct.unpack("<IIIII", data[108:128])
    return {
        "path": path,
        "magic": magic,
        "size": size,
        "flags": flags,
        "height": height,
        "width": width,
        "pitch": pitch,
        "depth": depth,
        "mips": mips,
        "pf_size": pf_size,
        "pf_flags": pf_flags,
        "fourcc": fourcc.decode("ascii", "replace").rstrip("\x00"),
        "rgb_bits": rgb_bits,
        "caps": caps,
        "caps2": caps2,
        "filesize": os.path.getsize(path),
    }


def expected_payload(width, height, fourcc, mips):
    bb = BLOCK_BYTES.get(fourcc)
    if bb is None:
        return None
    total = 0
    w, h = width, height
    for _ in range(mips):
        total += max(1, (w + 3) // 4) * max(1, (h + 3) // 4) * bb
        w, h = max(1, w // 2), max(1, h // 2)
    return total


def chain_len(width, height):
    n = 1
    while width > 1 or height > 1:
        width, height = max(1, width // 2), max(1, height // 2)
        n += 1
    return n


def check(path):
    """Return (header dict, list of problems)."""
    h = read_header(path)
    p = []
    if h["magic"] != b"DDS ":
        p.append("magic %r != b'DDS '" % h["magic"])
    if h["size"] != 124:
        p.append("dwSize %d != 124" % h["size"])
    if h["flags"] != EXPECT_FLAGS:
        p.append("flags 0x%X != 0x%X" % (h["flags"], EXPECT_FLAGS))
    if h["caps"] != EXPECT_CAPS:
        p.append("caps 0x%X != 0x%X" % (h["caps"], EXPECT_CAPS))
    if h["caps2"] != 0:
        p.append("caps2 0x%X != 0" % h["caps2"])
    if h["fourcc"] not in BLOCK_BYTES:
        p.append("fourcc %r not in %s" % (h["fourcc"], sorted(BLOCK_BYTES)))
        return h, p
    bb = BLOCK_BYTES[h["fourcc"]]
    top = max(1, (h["width"] + 3) // 4) * max(1, (h["height"] + 3) // 4) * bb
    if h["pitch"] != top:
        p.append("pitch %d != top-mip bytes %d" % (h["pitch"], top))
    chain = chain_len(h["width"], h["height"])
    if h["mips"] != chain:
        p.append("mipcount %d != full chain %d" % (h["mips"], chain))
    payload = expected_payload(h["width"], h["height"], h["fourcc"], chain)
    if h["filesize"] - 128 != payload:
        p.append("payload %d != expected %d (file %d)"
                 % (h["filesize"] - 128, payload, h["filesize"]))
    return h, p


def show(h):
    print("  file      : %s (%d bytes)" % (os.path.basename(h["path"]), h["filesize"]))
    print("  size      : %dx%d  mips=%d  pitch=%d"
          % (h["width"], h["height"], h["mips"], h["pitch"]))
    print("  flags     : 0x%X  [%s]" % (h["flags"], _bits(h["flags"], DDSD)))
    print("  pf        : flags=0x%X [%s] fourcc=%r"
          % (h["pf_flags"], _bits(h["pf_flags"], DDPF), h["fourcc"]))
    print("  caps      : 0x%X [%s]  caps2=0x%X"
          % (h["caps"], _bits(h["caps"], DDSCAPS), h["caps2"]))


def fmt(h):
    return ("%dx%d mips=%d pipe=%d flags=0x%X caps=0x%X caps2=0x%X fourcc=%s pitch=%d"
            % (h["width"], h["height"], h["mips"], 0, h["flags"], h["caps"],
               h["caps2"], h["fourcc"], h["pitch"]))


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    if not argv[1:] or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0
    if argv[1] == "--batch":
        bad = 0
        for name in sorted(os.listdir(args[0])):
            if not name.lower().endswith(".dds"):
                continue
            path = os.path.join(args[0], name)
            try:
                h, problems = check(path)
            except Exception as exc:  # noqa: BLE001
                print("ERR  %s: %s" % (name, exc))
                bad += 1
                continue
            print("%s  %s" % ("OK  " if not problems else "BAD ", fmt(h)))
            for msg in problems:
                print("       - " + msg)
            bad += bool(problems)
        return 1 if bad else 0
    if argv[1] == "--compare":
        a, b = args[0], args[1]
        ha, pa = check(a)
        hb, pb = check(b)
        print("new     :", a)
        show(ha)
        print("         problems:", pa or "none")
        print("reference:", b)
        show(hb)
        print("         problems:", pb or "none")
        diff = [k for k in ("size", "flags", "fourcc", "pf_flags", "caps", "caps2")
                if ha[k] != hb[k]]
        print("DIFF    :", diff or "none (layout fields identical)")
        return 0 if (not pa and not diff) else 1
    bad = 0
    for path in args:
        h, problems = check(path)
        print(("OK   " if not problems else "BAD  ") + path)
        show(h)
        for msg in problems:
            print("  - " + msg)
        bad += bool(problems)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
