"""Pack a dict of {virtual path: bytes} into a BG3 LSPK v18 .pak (literal-only storage).

Layout (as parsed by lspk.py):
  header 40B: 'LSPK' u32 ver=18 u64 fileListOffset u32 fileListSize u8 flags u8 priority
              16B md5(zeros ok) u16 numParts=1
  data: raw file bytes (no compression: sizeOnDisk == uncompressedSize)
  file list: u32 numFiles, u32 compressedSize, LZ4 block of 272-byte entries
    entry: name[256] null-padded utf-8, u32 offset, u32 unknown(0x12000000),
           u32 sizeOnDisk, u32 uncompressedSize
"""
import os, struct, random, uuid, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import paths
from lspk import lz4_compress_literals, PakFile

UNKNOWN = 0x12000000


def build_pak(files, out_path, priority=0, flags=0):
    """files: dict name -> bytes (insertion order used). Each file is stored LZ4-compressed
    (literal-only block), the same pattern real BG3 paks use (sizeOnDisk != uncompressedSize)."""
    blobs = []
    pos = 40
    for name, data in files.items():
        comp = lz4_compress_literals(data)
        blobs.append((name, pos, comp, len(data)))
        pos += len(comp)

    fl = bytearray()
    fl += struct.pack('<I', len(blobs))
    body = bytearray()
    for name, off, comp, raw_size in blobs:
        nb = name.encode('utf-8')
        if len(nb) > 255:
            raise ValueError('name too long: %s' % name)
        body += nb + b'\x00' * (256 - len(nb))
        body += struct.pack('<IIII', off, UNKNOWN, len(comp), raw_size)
    comp = lz4_compress_literals(bytes(body))
    fl += struct.pack('<I', len(comp))
    fl += comp
    file_list_offset = pos
    file_list_size = len(fl)

    header = bytearray(b'LSPK')
    header += struct.pack('<I', 18)
    header += struct.pack('<Q', file_list_offset)
    header += struct.pack('<I', file_list_size)
    header += struct.pack('<BB', flags & 0xFF, priority & 0xFF)
    header += b'\x00' * 16
    header += struct.pack('<H', 1)

    with open(out_path, 'wb') as f:
        f.write(bytes(header))
        for _, _, comp, _ in blobs:
            f.write(comp)
        f.write(bytes(fl))
    return out_path


def self_test():
    """Round-trip a tiny synthetic pak through the reader (no game data needed).

        python tools/pack_lspk.py selftest
    """
    p = os.path.join(paths.work("pack_lspk"), 'test.pak')
    files = {
        'Mods/TestMod/meta.lsx': b'<save>hello</save>' * 100,
        'Mods/TestMod/Localization/Chinese/english.xml': '<contentList><content contentuid="h1234">\u4e2d\u6587</content></contentList>'.encode('utf-8'),
    }
    build_pak(files, p, priority=100)
    with PakFile(p) as pk:
        print('selftest: ver=%d flags=%d prio=%d files=%d' % (pk.version, pk.flags, pk.priority, len(pk.files)))
        for e in pk.files:
            got = pk.read_entry(e)
            ok = got == files[e['name']]
            print('  %-70s disk=%-6d unc=%-6d roundtrip=%s' % (e['name'], e['size_on_disk'], e['uncompressed_size'], ok))
            assert ok, e['name']
    print('selftest OK ->', p)


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == 'selftest':
        self_test()
