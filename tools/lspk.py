"""BG3 LSPK v18 pak reader, pure python (with LZ4 block codec).

Layout determined empirically:
  header: 'LSPK' u32 version(18) u64 fileListOffset u32 fileListSize u8 flags u8 priority 16B md5 u16 numParts
  file list (LZ4 block compressed): u32 numFiles, u32 compressedSize, LZ4 block
    entry (fixed 272 bytes): name[256] null-padded, u32 offset, u32 unknown(0x42000000),
                             u32 sizeOnDisk, u32 uncompressedSize
"""
import struct


def lz4_decompress(src):
    out = bytearray()
    i = 0
    n = len(src)
    while i < n:
        token = src[i]
        i += 1
        lit = token >> 4
        if lit == 15:
            while True:
                b = src[i]
                i += 1
                lit += b
                if b != 255:
                    break
        out += src[i:i + lit]
        i += lit
        if i + 1 >= n:
            break
        off = src[i] | (src[i + 1] << 8)
        i += 2
        mlen = (token & 15) + 4
        if (token & 15) == 15:
            while True:
                b = src[i]
                i += 1
                mlen += b
                if b != 255:
                    break
        st = len(out) - off
        if st < 0:
            raise ValueError('bad match offset')
        for k in range(mlen):
            out.append(out[st + k])
    return bytes(out)


def lz4_compress_literals(src):
    """Valid LZ4 block that stores everything as literals (no compression)."""
    out = bytearray()
    lit = len(src)
    token = 0xF0 if lit >= 15 else (lit << 4)
    out.append(token)
    if lit >= 15:
        rem = lit - 15
        while rem >= 255:
            out.append(255)
            rem -= 255
        out.append(rem)
    out += src
    return bytes(out)


class PakFile:
    def __init__(self, path):
        self.path = path
        self.f = open(path, 'rb')
        self._read_header()
        self._read_file_list()

    def _read_header(self):
        b = self.f.read(40)
        if b[:4] != b'LSPK':
            raise ValueError('%s: not a pak' % self.path)
        self.version = struct.unpack_from('<I', b, 4)[0]
        self.file_list_offset = struct.unpack_from('<Q', b, 8)[0]
        self.file_list_size = struct.unpack_from('<I', b, 16)[0]
        self.flags = b[20]
        self.priority = b[21]
        self.md5 = b[22:38].hex()
        self.num_parts = struct.unpack_from('<H', b, 38)[0]

    def _read_file_list(self):
        self.f.seek(self.file_list_offset)
        fl = self.f.read(self.file_list_size)
        num_files = struct.unpack_from('<I', fl, 0)[0]
        self.files = []
        if num_files == 0:
            return
        data = lz4_decompress(fl[8:])
        entry_size = len(data) // num_files
        for i in range(num_files):
            chunk = data[i * entry_size:(i + 1) * entry_size]
            name = chunk[:256].split(b'\x00', 1)[0].decode('utf-8', 'replace')
            offset, unk, size_on_disk, uncompressed = struct.unpack('<IIII', chunk[256:272])
            self.files.append({
                'name': name,
                'offset': offset,
                'unknown': unk,
                'size_on_disk': size_on_disk,
                'uncompressed_size': uncompressed,
            })

    def read_entry(self, e):
        self.f.seek(e['offset'])
        raw = self.f.read(e['size_on_disk'])
        # uncompressed_size == 0 is used by some files for "stored, not compressed"
        # (e.g. Public/SharedDev/Stats/Generated/Data/Data.txt has disk=69, unc=0 and
        #  contains plain text).  Only decompress when a real uncompressed size exists
        #  and differs from the on-disk size.
        if e['uncompressed_size'] and e['size_on_disk'] != e['uncompressed_size']:
            raw = lz4_decompress(raw)
        return raw

    def find(self, name):
        low = name.lower()
        for e in self.files:
            if e['name'].lower() == low:
                return e
        return None

    def close(self):
        self.f.close()

    def __enter__(self):
        return self

    def __exit__(self, *a):
        self.close()


if __name__ == '__main__':
    import sys
    with PakFile(sys.argv[1]) as p:
        print('version=%d flags=%d numParts=%d files=%d size=%d' % (
            p.version, p.flags, p.num_parts, len(p.files),
            p.file_list_offset + p.file_list_size))
        for e in p.files:
            print('%-100s off=%-10d disk=%-9d size=%d' % (
                e['name'], e['offset'], e['size_on_disk'], e['uncompressed_size']))
