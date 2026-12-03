# -*- coding: utf-8 -*-
"""dds.py — PNG -> BG3 icon DDS (BC3/DXT5, 64x64, mipmaps).

Library used by icon_pipeline.py; also usable stand-alone:

  python tools/dds.py <src.png> <out.dds> [--size=64] [--no-mips]
  python tools/dds.py --batch <src_dir> <out_dir> [--size=64]

Pillow cannot write compressed DDS, so this implements a small BC3 encoder:
  * alpha: 8-bit endpoints (a0/a1) + 3-bit indices, 8-step mode
  * color: RGB565 endpoints (4-color mode) + 2-bit indices
Quality is "good enough for 64px game icons"; verified by decoding back with Pillow.
"""
import io
import os
import struct
import sys

from PIL import Image


def _rgb565(r, g, b):
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)


def _from565(c):
    r = (c >> 11) & 0x1F
    g = (c >> 5) & 0x3F
    b = c & 0x1F
    return ((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2))


def _color_block(pixels):
    """pixels: list of 16 (r,g,b) tuples. Return 8 bytes (4-color mode)."""
    lo = min(pixels, key=lambda p: p[0] + p[1] + p[2])
    hi = max(pixels, key=lambda p: p[0] + p[1] + p[2])
    c0, c1 = _rgb565(*hi), _rgb565(*lo)
    if c0 == c1:
        # 3-color mode with identical endpoints still decodes as flat color
        pass
    r0, g0, b0 = _from565(c0)
    r1, g1, b1 = _from565(c1)
    palette = [
        (r0, g0, b0),
        (r1, g1, b1),
        ((2 * r0 + r1) // 3, (2 * g0 + g1) // 3, (2 * b0 + b1) // 3),
        ((r0 + 2 * r1) // 3, (g0 + 2 * g1) // 3, (b0 + 2 * b1) // 3),
    ]
    bits = 0
    for i, p in enumerate(pixels):
        best, bestd = 0, 1 << 30
        for k, q in enumerate(palette):
            d = (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 + (p[2] - q[2]) ** 2
            if d < bestd:
                best, bestd = k, d
        bits |= best << (2 * i)
    return struct.pack("<HHI", c0, c1, bits)


def _alpha_block(alphas):
    """alphas: list of 16 ints 0..255. Return 8 bytes (8-step mode)."""
    a0 = max(alphas)
    a1 = min(alphas)
    if a0 == a1:
        return bytes([a0, a1]) + b"\x00" * 6
    # ensure 8-alpha mode: a0 > a1
    if a0 == a1:
        a0 = min(255, a0 + 1)
    palette = [a0, a1]
    for i in range(1, 7):
        palette.append(((7 - i) * a0 + i * a1) // 7)
    bits = 0
    for i, a in enumerate(alphas):
        best, bestd = 0, 1 << 30
        for k, q in enumerate(palette):
            d = abs(a - q)
            if d < bestd:
                best, bestd = k, d
        bits |= best << (3 * i)
    b = bits.to_bytes(6, "little")
    return bytes([a0, a1]) + b


def encode_bc3(img):
    w, h = img.size
    # DXT blocks are 4x4; tiny mips (2x2, 1x1) must be padded to 4x4
    if w % 4 or h % 4:
        pw, ph = ((w + 3) // 4) * 4, ((h + 3) // 4) * 4
        padded = Image.new("RGBA", (pw, ph), (0, 0, 0, 0))
        padded.paste(img.convert("RGBA"), (0, 0))
        img = padded
        w, h = pw, ph
    rgba = img.convert("RGBA")
    out = bytearray()
    for by in range(0, h, 4):
        for bx in range(0, w, 4):
            block = [rgba.getpixel((bx + x, by + y)) for y in range(4) for x in range(4)]
            out += _alpha_block([p[3] for p in block])
            out += _color_block([(p[0], p[1], p[2]) for p in block])
    return bytes(out)


def make_mips(img, size):
    imgs = [img]
    cur = img
    while cur.size[0] > 1:
        nxt = max(1, cur.size[0] // 2)
        cur = cur.resize((nxt, nxt), Image.LANCZOS)
        imgs.append(cur)
    return imgs


def write_dds(path, img, mips=True, depth=1):
    """Write a BC3/DXT5 DDS.

    Two header families are supported (both byte-verified against reference files):

      * atlas (mips=True): flags 0xA1007, caps 0x401008 (TEXTURE|COMPLEX|MIPMAP),
        mipcount == full chain      -> vanilla public Icons_*.dds
      * path icon (mips=False): flags 0xA1007, caps 0x1000 (TEXTURE), mipcount == 1
        -> third-party path icons, e.g. a 380x380 EasyCheat tooltip DDS

    dwDepth is 1 in both references (vanilla atlases and EasyCheat icons), which is
    why the caller also writes 1 instead of the older 0.
    """
    w, h = img.size
    levels = make_mips(img, w) if mips else [img]
    payload = b"".join(encode_bc3(lv) for lv in levels)
    mipcount = len(levels)
    top = (w // 4) * (h // 4) * 16  # DXT5 top-mip linear size
    # CAPS|HEIGHT|WIDTH|PIXELFORMAT|MIPMAPCOUNT|LINEARSIZE -- 0xA1007 in every reference
    flags = 0x1 | 0x2 | 0x4 | 0x1000 | 0x20000 | 0x80000
    header = struct.pack(
        "<4sIIIIIII44s",
        b"DDS ",
        124,
        flags,
        h,
        w,
        top,
        depth,
        mipcount,
        b"\x00" * 44,
    )
    # pixel format: DDPF_FOURCC, DXT5
    pf = struct.pack("<II4sIIIII", 32, 0x4, b"DXT5", 0, 0, 0, 0, 0)
    caps_bits = 0x1000  # DDSCAPS_TEXTURE
    if mipcount > 1:
        caps_bits |= 0x8 | 0x400000  # COMPLEX | MIPMAP
    caps = struct.pack("<IIIII", caps_bits, 0, 0, 0, 0)
    with io.open(path, "wb") as fh:
        fh.write(header)
        fh.write(pf)
        fh.write(caps)
        fh.write(payload)
    return path


def verify(path):
    """Decode back with Pillow and report whether it loads."""
    im = Image.open(path)
    im.load()
    return im.size, im.mode


def main(argv):
    args = [a for a in argv[1:] if not a.startswith("--")]
    size = 64
    mips = True
    for a in argv:
        if a.startswith("--size="):
            size = int(a.split("=", 1)[1])
        elif a == "--no-mips":
            mips = False
    if argv[1] == "--batch":
        src_dir, out_dir = args[0], args[1]
        os.makedirs(out_dir, exist_ok=True)
        n = 0
        for name in sorted(os.listdir(src_dir)):
            if not name.lower().endswith(".png"):
                continue
            src = os.path.join(src_dir, name)
            dst = os.path.join(out_dir, os.path.splitext(name)[0] + ".dds")
            im = Image.open(src).convert("RGBA")
            if im.size[0] != size:
                im = im.resize((size, size), Image.LANCZOS)
            write_dds(dst, im, mips=mips)
            sz, mode = verify(dst)
            print("OK", name, "->", os.path.basename(dst), sz, mode, os.path.getsize(dst), "bytes")
            n += 1
        print("converted", n)
        return
    src, dst = args[0], args[1]
    im = Image.open(src).convert("RGBA")
    if im.size[0] != size:
        im = im.resize((size, size), Image.LANCZOS)
    write_dds(dst, im, mips=mips)
    sz, mode = verify(dst)
    print("OK", dst, sz, mode, os.path.getsize(dst), "bytes")


if __name__ == "__main__":
    main(sys.argv)
