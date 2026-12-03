# -*- coding: utf-8 -*-
"""icon_pipeline.py -- SalvageCrucible icon pipeline (one command rebuild).

    python tools/icon_pipeline.py              # build everything
    python tools/icon_pipeline.py --dry-run    # print the plan, write nothing
    python tools/icon_pipeline.py --prune      # also delete stale path DDS (no source png)
    python tools/icon_pipeline.py --icons-dir <dir>   # alternate PNG source folder
    python tools/icon_pipeline.py --write-lsf         # force-rewrite _merged.lsf

The table ICONS holds every icon of the art spec
(docs/icon_spec.md §3 + §6) in atlas order.  A source PNG that does not exist
yet is SKIPPED -- it is never replaced by another icon, so the atlas simply
contains fewer cells until the real art arrives.  The run prints
"已入图集 N 张 / 缺 M 张" and the missing file names.

Input (read only):
    art/icons/*.png     512x512 RGBA (override with --icons-dir)

Output, all under the repository root:

    Public/SalvageCrucible/Assets/Textures/Icons/SC_Icons.dds
        1024x1024 BC3/DXT5, 16x16 grid of 64px cells, full mip chain
    Public/SalvageCrucible/GUI/Icons_Skills.lsx
        region IconUVList      MapKey / U1 U2 V1 V2 (half-pixel inset, vanilla rule)
        region TextureAtlasInfo 64x64 icon size, atlas path, atlas UUID, 1024x1024
    Public/SalvageCrucible/Content/UI/[PAK]_UI/_merged.lsx   TextureBank
    Public/SalvageCrucible/Content/UI/[PAK]_UI/_merged.lsf   TextureBank (binary,
        the form vanilla actually ships; 5eSpells/EasyCheat/Expansion ship both)
        -> binds the atlas UUID to SC_Icons.dds.  Without this registration the
           DDS is never loaded and every icon shows the "missing image"
           placeholder even though the UV list itself is correct.
    Public/Game/GUI/Assets/Tooltips/Icons/<Icon>.DDS                380x380, 1 mip
    Public/Game/GUI/Assets/ControllerUIIcons/skills_png/<Icon>.DDS  144x144, 1 mip
        path-style icons for tooltips / controller UI, EasyCheat header
    stats wiring: data "Icon" only (SC_Perm.txt), never gameplay values

The ICONS table is the single place to edit when the real art arrives.
Header layout (both families) is byte-verified against reference files at the end.

LSLib (bg3loc.exe) is optional here and is NOT vendored: with it, _merged.lsf is
written as well; without it the pipeline prints how to install LSLib, skips only
the .lsf step and still writes the atlas, the UV list and every DDS.

LSLib's lsj2lsf is not byte-reproducible, so the committed _merged.lsf is kept
untouched as long as it already describes the generated TextureBank (it is read
back and compared as JSON).  --write-lsf forces a rewrite; the result is then
verified semantically, because two runs of the same input never share a hash.
"""
import io
import json
import os
import re
import struct
import subprocess
import sys
import xml.etree.ElementTree as ET

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import paths  # noqa: E402
import dds as D          # noqa: E402  (BC3 encoder, takes depth/mips)

WS = paths.ROOT
P1 = paths.OUT
MOD = paths.PUB
SRC_DIR = paths.ART

ATLAS = "SC_Icons"
ATLAS_UUID = "d34b7c1a-9f2e-4c6b-8a51-0c7d2e9f4b13"
CELL, GRID, SIZE = 64, 16, 1024

ATLAS_DDS = os.path.join(MOD, "Assets", "Textures", "Icons", ATLAS + ".dds")
ATLAS_LSX = os.path.join(MOD, "GUI", "Icons_Skills.lsx")
OLD_ATLAS_LSX = os.path.join(MOD, "GUI", "SC_Icons.lsx")
TB_DIR = os.path.join(MOD, "Content", "UI", "[PAK]_UI")
TB_LSX = os.path.join(TB_DIR, "_merged.lsx")
TB_LSF = os.path.join(TB_DIR, "_merged.lsf")
TB_SOURCEFILE = "Public/SalvageCrucible/Assets/Textures/Icons/SC_Icons.dds"
TB_VERSION = (4, 0, 4, 602)           # version line of the 5eSpells TextureBank template

TOOLTIP_DIR = os.path.join(P1, "Public", "Game", "GUI", "Assets", "Tooltips", "Icons")
CTRL_DIR = os.path.join(P1, "Public", "Game", "GUI", "Assets",
                        "ControllerUIIcons", "skills_png")
TOOLTIP_SIZE, CTRL_SIZE = 380, 144

# LSLib is optional and never vendored: "" means "not available".
BG3LOC = paths.lsllib()
TB_TEMPLATE_LSF = os.path.join(paths.DATA, "texturebank_template.lsf")
TB_TEMPLATE_LSX = os.path.join(paths.DATA, "texturebank_template.lsx")   # optional
# Optional third-party reference icons (header equality checks); point
# $SC_REF_ICONS_DIR at a folder with Tooltips/Icons + ControllerUIIcons/skills_png.
REF_ROOT = os.environ.get("SC_REF_ICONS_DIR", "")
REF_TOOLTIP = os.path.join(REF_ROOT, "Tooltips", "Icons",
                           "Spell_Abjuration_DumbProtection.DDS") if REF_ROOT else ""
REF_CTRL = os.path.join(REF_ROOT, "ControllerUIIcons", "skills_png",
                        "Spell_Stalk.DDS") if REF_ROOT else ""
# Optional: vanilla Icons.pak for the header comparison (never hard-coded).
VANILLA_DATA_DIR = paths.game_data_dir()
VANILLA_ATLAS_PAK = (os.path.join(VANILLA_DATA_DIR, "Icons.pak")
                     if VANILLA_DATA_DIR else "")
VANILLA_ATLAS_NAME = "Public/Shared/Assets/Textures/Icons/Icons_Items_4.dds"

STAT_DIR = os.path.join(MOD, "Stats", "Generated", "Data")
BAG_TEMPLATE = os.path.join(MOD, "RootTemplates", "5c100001-0000-4000-8000-000000000001.lsf")

# Every icon of the art spec (docs/icon_spec.md §3 + §6), in atlas order.
# name -> source png.  A missing png is SKIPPED (never substituted by another icon):
# the atlas/lsx/TextureBank then simply contain fewer cells.  Edit this table only.
ICONS = (
    [("SC_Icon_Buff_%02d" % i, "SC_Icon_Buff_%02d.png" % i) for i in range(1, 21)] +
    [("SC_Icon_Debuff_%02d" % i, "SC_Icon_Debuff_%02d.png" % i) for i in range(1, 21)] +
    [("SC_Icon_DB17_Action", "SC_Icon_DB17_Action.png"),
     ("SC_Icon_DB17_Sack", "SC_Icon_DB17_Sack.png"),
     ("SC_Icon_Item_Bag", "SC_Icon_Item_Bag.png"),
     ("SC_Icon_Item_Liquid", "SC_Icon_Item_Liquid.png"),
     ("SC_Icon_Item_ConcGold", "SC_Icon_Item_ConcGold.png"),
     ("SC_Icon_Item_ConcPurple", "SC_Icon_Item_ConcPurple.png"),
     ("SC_Icon_Item_ConcBlue", "SC_Icon_Item_ConcBlue.png"),
     # 物品图标命名（2026-12-03 对齐）：Item_Liquid = 熔炉灵液（深红瓶，模板 5c100002）；
     # Item_ConcGold/Purple/Blue = 熔炉原液（金/紫/蓝，模板 5c100003/4/5）。
     # 4 个奖励液体技能（RwLiq/RwGold/RwPurple/RwBlue）复用上述物品图标，不单独生图，
     # 所以本表只有 3 张 Spell_ 图（献祭/奖励材料/奖励消耗品）。
     ("SC_Icon_Spell_Sacrifice", "SC_Icon_Spell_Sacrifice.png"),
     ("SC_Icon_Spell_RwMat", "SC_Icon_Spell_RwMat.png"),
     ("SC_Icon_Spell_RwCons", "SC_Icon_Spell_RwCons.png")])

SPEC_MD = os.path.join(paths.DOCS, "icon_spec.md")


def spec_icon_names():
    """`SC_Icon_*.png` names listed in the art spec md (read only). None if absent."""
    if not os.path.exists(SPEC_MD):
        return None
    with io.open(SPEC_MD, encoding="utf-8") as fh:
        text = fh.read()
    names = sorted(set(re.findall(r"`(SC_Icon_[A-Za-z0-9_]+)\.png`", text)))
    return names


def scan_sources():
    """Split ICONS into (available [(name, abs png)], missing [png])."""
    have, missing = [], []
    for name, png in ICONS:
        p = os.path.join(SRC_DIR, png)
        if os.path.exists(p):
            have.append((name, p))
        else:
            missing.append(png)
    return have, missing


def stale_path_dds(have_names):
    """Path DDS left over from an earlier run whose source png is now missing."""
    stale = []
    for d in (TOOLTIP_DIR, CTRL_DIR):
        if not os.path.isdir(d):
            continue
        for fn in sorted(os.listdir(d)):
            stem = os.path.splitext(fn)[0]
            if fn.upper().endswith(".DDS") and stem.startswith("SC_Icon_") \
                    and stem not in have_names:
                stale.append(os.path.join(d, fn))
    return stale

# stats wiring: file, entry, icon name (only `data "Icon"` changes)
STAT_WIRES = [
    ("SC_Perm.txt", "SCR_PB_01", "SC_Icon_Buff_01"),
]

# TextureBank Resource, field order and types exactly as the 5eSpells template
TB_FIELDS = [
    ("ID", "FixedString", ATLAS_UUID),
    ("Localized", "bool", False),
    ("Name", "LSString", ATLAS),
    ("SRGB", "bool", True),
    ("SourceFile", "LSString", TB_SOURCEFILE),
    ("Streaming", "bool", True),
    ("Template", "FixedString", "Icons_Items"),
    ("Type", "int32", 0),
    ("_OriginalFileVersion_", "int64", 144115188075855873),
]
TB_LSF_VERSION = "4.0.9.0"            # header.version of the vanilla Shared [PAK]_UI bank

DDS_FLAGS = "CAPS|HEIGHT|WIDTH|PIXELFORMAT|MIPMAPCOUNT|LINEARSIZE = 0xA1007"

PIND = []


def note(msg):
    print(msg)


def pin(ok, msg):
    """Record a self-test assertion."""
    PIND.append((bool(ok), msg))
    print("  [%s] %s" % ("OK" if ok else "FAIL", msg))
    return ok


# --------------------------------------------------------------------------- #
# DDS helpers
# --------------------------------------------------------------------------- #
def chain_len(w, h):
    n = 1
    while w > 1 or h > 1:
        w, h = max(1, w // 2), max(1, h // 2)
        n += 1
    return n


def payload_bytes(w, h, mips, block=16):
    total, ww, hh = 0, w, h
    for _ in range(mips):
        total += max(1, (ww + 3) // 4) * max(1, (hh + 3) // 4) * block
        ww, hh = max(1, ww // 2), max(1, hh // 2)
    return total


def dds_header(path):
    with io.open(path, "rb") as fh:
        data = fh.read(128)
    magic, size, flags, height, width, pitch, depth, mips = struct.unpack(
        "<4sIIIIIII", data[:32])
    pf_size, pf_flags, fourcc, rgb_bits = struct.unpack("<II4sI", data[76:92])
    caps, caps2, caps3, caps4 = struct.unpack("<IIII", data[108:124])
    return {
        "path": path, "magic": magic, "size": size, "flags": flags,
        "height": height, "width": width, "pitch": pitch, "depth": depth,
        "mips": mips, "pf_size": pf_size, "pf_flags": pf_flags,
        "fourcc": fourcc.decode("ascii", "replace").rstrip("\x00"),
        "caps": caps, "caps2": caps2, "caps3": caps3, "caps4": caps4,
        "filesize": os.path.getsize(path),
    }


def raw_header(path, n=128):
    with io.open(path, "rb") as fh:
        return fh.read(n)


def show_header(tag, h):
    print("  %-26s %4dx%-4d mips=%-2d depth=%d pitch=%-7d fourcc=%s "
          "flags=0x%X caps=0x%X caps2=0x%X  %s bytes"
          % (tag, h["width"], h["height"], h["mips"], h["depth"], h["pitch"],
             h["fourcc"], h["flags"], h["caps"], h["caps2"],
             h.get("filesize", "?")))


def check_dds(path, expect_w, expect_h, expect_mips, expect_caps, problems):
    h = dds_header(path)
    show_header(os.path.basename(path), h)
    if h["magic"] != b"DDS ":
        problems.append("%s: bad magic" % path)
    if h["size"] != 124:
        problems.append("%s: dwSize %d" % (path, h["size"]))
    if (h["width"], h["height"]) != (expect_w, expect_h):
        problems.append("%s: %dx%d != %dx%d"
                        % (path, h["width"], h["height"], expect_w, expect_h))
    if h["mips"] != expect_mips:
        problems.append("%s: mips %d != %d" % (path, h["mips"], expect_mips))
    if h["depth"] != 1:
        problems.append("%s: depth %d != 1" % (path, h["depth"]))
    if h["flags"] != 0xA1007:
        problems.append("%s: flags 0x%X != 0xA1007" % (path, h["flags"]))
    if h["caps"] != expect_caps:
        problems.append("%s: caps 0x%X != 0x%X" % (path, h["caps"], expect_caps))
    if h["caps2"] or h["caps3"] or h["caps4"]:
        problems.append("%s: caps2/3/4 not zero" % path)
    if h["pf_flags"] != 0x4 or h["pf_size"] != 32 or h["fourcc"] != "DXT5":
        problems.append("%s: pixel format %d/0x%X/%s"
                        % (path, h["pf_size"], h["pf_flags"], h["fourcc"]))
    top = max(1, (expect_w + 3) // 4) * max(1, (expect_h + 3) // 4) * 16
    if h["pitch"] != top:
        problems.append("%s: pitch %d != top mip %d" % (path, h["pitch"], top))
    want = 128 + payload_bytes(expect_w, expect_h, expect_mips)
    if h["filesize"] != want:
        problems.append("%s: size %d != %d" % (path, h["filesize"], want))
    return h


# --------------------------------------------------------------------------- #
# atlas + UV list
# --------------------------------------------------------------------------- #
def num(v):
    """Exact decimal for dyadic UV values: 0.00048828125 stays exact."""
    s = ("%.12f" % v).rstrip("0").rstrip(".")
    return s if s else "0"


def uv_rect(col, row):
    """Vanilla rule, verified against all 1018 entries of Shared Icons_Skills.lsx:
    U1=(col*64+0.5)/size, U2=(col*64+63.5)/size, V likewise."""
    half = 0.5
    u1 = (col * CELL + half) / float(SIZE)
    u2 = (col * CELL + CELL - half) / float(SIZE)
    v1 = (row * CELL + half) / float(SIZE)
    v2 = (row * CELL + CELL - half) / float(SIZE)
    return u1, u2, v1, v2


def build_atlas(placed_src):
    """Compose the 1024x1024 atlas, write the DDS, return [(name, col, row)]."""
    grid = SIZE // CELL
    assert len(placed_src) <= grid * grid
    img = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    placed = []
    for i, (name, png) in enumerate(placed_src):
        col, row = i % grid, i // grid
        im = Image.open(png).convert("RGBA").resize((CELL, CELL), Image.LANCZOS)
        img.paste(im, (col * CELL, row * CELL), im)
        placed.append((name, col, row))
    os.makedirs(os.path.dirname(ATLAS_DDS), exist_ok=True)
    D.write_dds(ATLAS_DDS, img, mips=True)
    return placed


def write_atlas_lsx(placed):
    lines = ['<?xml version="1.0" encoding="UTF-8"?>',
             '<save>',
             '    <version major="4" minor="0" revision="9" build="328"/>',
             '    <region id="IconUVList">',
             '        <node id="root">',
             '            <children>']
    for name, col, row in placed:
        u1, u2, v1, v2 = uv_rect(col, row)
        lines += ['                <node id="IconUV">',
                  '                    <attribute id="MapKey" type="FixedString" value="%s"/>' % name,
                  '                    <attribute id="U1" type="float" value="%s"/>' % num(u1),
                  '                    <attribute id="U2" type="float" value="%s"/>' % num(u2),
                  '                    <attribute id="V1" type="float" value="%s"/>' % num(v1),
                  '                    <attribute id="V2" type="float" value="%s"/>' % num(v2),
                  '                </node>']
    lines += ['            </children>',
              '        </node>',
              '    </region>',
              '    <region id="TextureAtlasInfo">',
              '        <node id="root">',
              '            <children>',
              '                <node id="TextureAtlasIconSize">',
              '                    <attribute id="Height" type="int32" value="%d"/>' % CELL,
              '                    <attribute id="Width" type="int32" value="%d"/>' % CELL,
              '                </node>',
              '                <node id="TextureAtlasPath">',
              '                    <attribute id="Path" type="string" value="Assets/Textures/Icons/%s.dds"/>' % ATLAS,
              '                    <attribute id="UUID" type="FixedString" value="%s"/>' % ATLAS_UUID,
              '                </node>',
              '                <node id="TextureAtlasTextureSize">',
              '                    <attribute id="Height" type="int32" value="%d"/>' % SIZE,
              '                    <attribute id="Width" type="int32" value="%d"/>' % SIZE,
              '                </node>',
              '            </children>',
              '        </node>',
              '    </region>',
              '</save>', '']
    os.makedirs(os.path.dirname(ATLAS_LSX), exist_ok=True)
    io.open(ATLAS_LSX, "w", encoding="utf-8", newline="\n").write("\n".join(lines))
    return "\n".join(lines)


# --------------------------------------------------------------------------- #
# TextureBank: .lsx (5eSpells layout) + .lsf (vanilla binary form)
# --------------------------------------------------------------------------- #
def tb_lsx_text():
    lines = ['<?xml version="1.0" encoding="utf-8"?>',
             '<save>',
             '\t<version major="%d" minor="%d" revision="%d" build="%d" />' % TB_VERSION,
             '\t<region id="TextureBank">',
             '\t\t<node id="TextureBank">',
             '\t\t\t<children>',
             '\t\t\t\t<node id="Resource">']
    for key, typ, val in TB_FIELDS:
        if typ == "bool":
            sv = "True" if val else "False"
        elif typ == "FixedString" or typ == "LSString":
            sv = val
        else:
            sv = str(val)
        lines.append('\t\t\t\t\t<attribute id="%s" type="%s" value="%s" />' % (key, typ, sv))
    lines += ['\t\t\t\t</node>',
              '\t\t\t</children>',
              '\t\t</node>',
              '\t</region>',
              '</save>', '']
    return "\n".join(lines)


def write_tb_lsx():
    os.makedirs(TB_DIR, exist_ok=True)
    text = tb_lsx_text()
    io.open(TB_LSX, "w", encoding="utf-8", newline="\n").write(text)
    return text


def _norm_lsx(text):
    """Ignore BOM / line endings / trailing spaces (5eSpells ships BOM+CRLF)."""
    text = text.lstrip("\ufeff").replace("\r\n", "\n").replace("\r", "\n")
    return "\n".join(line.rstrip() for line in text.split("\n")).strip("\n")


def _canon(elem):
    return (elem.tag, tuple(sorted(elem.attrib.items())),
            tuple(_canon(c) for c in elem))


def tb_lsx_vs_template():
    """Compare our TextureBank lsx with the 5eSpells template after the 3
    documented substitutions (ID / Name / SourceFile).
    Returns (text_equal_mod_whitespace, xml_structure_equal), or None."""
    if not os.path.exists(TB_TEMPLATE_LSX):
        return None
    with io.open(TB_TEMPLATE_LSX, encoding="utf-8") as fh:
        tpl = fh.read()
    tpl = tpl.replace("Public/5eSpells/Assets/Textures/Icons/Icons_5e_Spells.dds",
                      TB_SOURCEFILE)
    tpl = tpl.replace('value="Icons_5e_Spells"', 'value="SC_Icons"')
    tpl = tpl.replace("10b8d5a8-c07e-4822-9e74-34bf22692833", ATLAS_UUID)
    with io.open(TB_LSX, encoding="utf-8") as fh:
        ours = fh.read()
    text_eq = _norm_lsx(tpl) == _norm_lsx(ours)
    struct_eq = _canon(ET.fromstring(tpl.encode("utf-8"))) == \
                _canon(ET.fromstring(ours.encode("utf-8")))
    return text_eq, struct_eq


def _run(args):
    r = subprocess.run(args, capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        raise SystemExit("command failed (%d): %s\nSTDOUT:\n%s\nSTDERR:\n%s"
                         % (r.returncode, " ".join(args), r.stdout, r.stderr))
    return r.stdout.strip()


def tb_resource():
    """Build the single Resource dict.

    Preferred: take the vanilla `Icons_Items` entry out of the Shared [PAK]_UI
    bank and change only ID/Name/SourceFile -- field order and types then come
    straight from the vanilla binary.  Fallback: the same 9 fields spelled out
    in TB_FIELDS (used when the unpacked vanilla bank is not on disk).
    """
    header = {"time": 0, "version": TB_LSF_VERSION}
    order = [f[0] for f in TB_FIELDS]
    tmp = paths.work("icon_pipeline")
    if os.path.exists(TB_TEMPLATE_LSF) and BG3LOC:
        van_lsj = os.path.join(tmp, "tb_vanilla.lsj")
        _run([BG3LOC, "lsf2lsj", TB_TEMPLATE_LSF, van_lsj])
        with io.open(van_lsj, encoding="utf-8") as fh:
            doc = json.load(fh)
        header = doc["save"]["header"]
        resources = doc["save"]["regions"]["TextureBank"]["Resource"]
        tpl = next(r for r in resources if r["Name"]["value"] == "Icons_Items")
        if [k for k in tpl] != order:
            raise SystemExit("vanilla Icons_Items fields %s != expected %s"
                             % ([k for k in tpl], order))
        res = json.loads(json.dumps(tpl))
        for key, typ, val in TB_FIELDS:
            if res[key]["type"] != typ:
                raise SystemExit("vanilla %s type %r != %r" % (key, res[key]["type"], typ))
            res[key]["value"] = val
        note("  TextureBank: field template = vanilla Icons_Items (Shared [PAK]_UI bank)")
    else:
        res = {k: {"type": t, "value": v} for k, t, v in TB_FIELDS}
        note("  TextureBank: vanilla bank not on disk, using built-in template")
    return {"save": {"header": header,
                     "regions": {"TextureBank": {"Resource": [res]}}}}


def write_tb_lsf(force=False):
    """Keep or write _merged.lsf through LSLib. Returns (doc, readback) / (None, None).

    LSLib's lsj2lsf is not byte-reproducible (the same input hashes differently on
    every run), so the committed _merged.lsf is KEPT when it already describes
    exactly this TextureBank; it is only rewritten with --write-lsf, and the
    rewrite is verified semantically (lsf -> lsj -> compare), not by hash.
    """
    if not BG3LOC:
        note("   SKIPPED: LSLib (bg3loc.exe) not found -- %s" % paths.lsllib_hint())
        note("            the .lsx TextureBank is still written and the committed"
             " .lsf stays in place")
        return None, None
    tmp = paths.work("icon_pipeline")
    doc = tb_resource()

    def readback(path, tag):
        out = os.path.join(tmp, tag + ".lsj")
        _run([BG3LOC, "lsf2lsj", path, out])
        with io.open(out, encoding="utf-8") as fh:
            return json.load(fh)

    def canon(d):
        return json.dumps(d, sort_keys=True, ensure_ascii=False)

    if os.path.exists(TB_LSF) and not force:
        doc2 = readback(TB_LSF, "tb_check")
        if canon(doc2) == canon(doc):
            note("   kept %s (already describes this TextureBank; LSLib output is"
                 " not byte-reproducible)" % paths.rel(TB_LSF))
            return doc, doc2
        raise SystemExit(
            "%s is out of date with the TextureBank that would be generated.\n"
            "Re-run with --write-lsf to rewrite it (the bytes are then whatever\n"
            "this LSLib build produces and cannot be compared by hash)."
            % paths.rel(TB_LSF))

    lsj = os.path.join(tmp, "tb_out.lsj")
    with io.open(lsj, "w", encoding="utf-8") as fh:
        json.dump(doc, fh, indent=1)
    _run([BG3LOC, "lsj2lsf", lsj, TB_LSF])
    # read back and prove the bank contains exactly our one resource
    doc2 = readback(TB_LSF, "tb_check")
    if canon(doc2) != canon(doc):
        raise SystemExit("%s: read-back does not match the requested TextureBank"
                         % paths.rel(TB_LSF))
    return doc, doc2


# --------------------------------------------------------------------------- #
# per-icon path DDS (tooltips / controller UI)
# --------------------------------------------------------------------------- #
def write_path_dds(name, png, size, out_dir):
    os.makedirs(out_dir, exist_ok=True)
    dst = os.path.join(out_dir, name + ".DDS")
    im = Image.open(png).convert("RGBA").resize((size, size), Image.LANCZOS)
    D.write_dds(dst, im, mips=False)
    return dst


# --------------------------------------------------------------------------- #
# stats wiring (only `data "Icon"`)
# --------------------------------------------------------------------------- #
def set_stat_icon(path, entry, icon):
    with io.open(path, "rb") as fh:
        raw = fh.read()
    text = raw.decode("utf-8")
    lines = text.splitlines(keepends=True)
    cur, hits = None, 0
    for i, line in enumerate(lines):
        s = line.rstrip("\r\n")
        m = re.match(r'^new entry "([^"]+)"$', s)
        if m:
            cur = m.group(1)
            continue
        if cur == entry and s.startswith('data "Icon" '):
            ending = line[len(s):]
            old = s[len('data "Icon" '):]
            lines[i] = 'data "Icon" "%s"%s' % (icon, ending)
            hits += 1
            if old != '"%s"' % icon:
                note("  %s: %s.Icon %s -> %s"
                     % (os.path.basename(path), entry, old, '"%s"' % icon))
    if hits != 1:
        raise SystemExit("%s: entry %s has %d Icon lines (want 1)" % (path, entry, hits))
    new = "".join(lines).encode("utf-8")
    if new != raw:
        with io.open(path, "wb") as fh:
            fh.write(new)


def wire_stats():
    for fname, entry, icon in STAT_WIRES:
        set_stat_icon(os.path.join(STAT_DIR, fname), entry, icon)


# --------------------------------------------------------------------------- #
# cleanup: the old atlas lsx is gone (renamed to Icons_Skills.lsx)
# --------------------------------------------------------------------------- #
def remove_old_atlas_lsx():
    if not os.path.exists(OLD_ATLAS_LSX):
        return "absent"
    refs = []
    for root, _dirs, names in os.walk(P1):
        for name in names:
            p = os.path.join(root, name)
            if os.path.abspath(p) == os.path.abspath(OLD_ATLAS_LSX):
                continue
            try:
                with io.open(p, "rb") as fh:
                    if b"SC_Icons.lsx" in fh.read():
                        refs.append(os.path.relpath(p, WS))
            except OSError:
                pass
    if refs:
        raise SystemExit("refusing to delete %s, still referenced by %s"
                         % (OLD_ATLAS_LSX, refs))
    os.remove(OLD_ATLAS_LSX)
    return "deleted"


# --------------------------------------------------------------------------- #
# self test
# --------------------------------------------------------------------------- #
def _vanilla_atlas_header():
    if not VANILLA_ATLAS_PAK or not os.path.isfile(VANILLA_ATLAS_PAK):
        return None
    try:
        import lspk
        with lspk.PakFile(VANILLA_ATLAS_PAK) as pak:
            entry = pak.find(VANILLA_ATLAS_NAME)
            data = pak.read_entry(entry)[:128]
        return data
    except Exception:  # noqa: BLE001 -- game install is optional
        return None


def verify(placed, tb_doc, tb_doc2, old_lsx_state):
    problems = []
    print("\n== 2. DDS headers ==")
    h_atlas = check_dds(ATLAS_DDS, SIZE, SIZE, chain_len(SIZE, SIZE), 0x401008, problems)
    van = _vanilla_atlas_header()
    if van:
        v = dds_header_bytes(van)
        show_header("[vanilla ref 512]", v)
        same = all(h_atlas[k] == v[k] for k in ("size", "flags", "pf_size", "pf_flags",
                                                "fourcc", "caps", "caps2", "caps3",
                                                "caps4", "depth"))
        pin(same, "atlas header layout == vanilla Icons_Items_4.dds "
                  "(flags/caps/fourcc/depth; w/h/pitch/mipcount scale with 1024)")
    for name, _col, _row in placed:
        t = os.path.join(TOOLTIP_DIR, name + ".DDS")
        c = os.path.join(CTRL_DIR, name + ".DDS")
        check_dds(t, TOOLTIP_SIZE, TOOLTIP_SIZE, 1, 0x1000, problems)
        check_dds(c, CTRL_SIZE, CTRL_SIZE, 1, 0x1000, problems)
        if os.path.exists(REF_TOOLTIP):
            pin(raw_header(t) == raw_header(REF_TOOLTIP),
                "%s tooltip 380: 128-byte header == EasyCheat %s"
                % (name, os.path.basename(REF_TOOLTIP)))
        if os.path.exists(REF_CTRL):
            pin(raw_header(c) == raw_header(REF_CTRL),
                "%s ctrl 144: 128-byte header == EasyCheat %s"
                % (name, os.path.basename(REF_CTRL)))

    print("\n== 3. Icons_Skills.lsx UVs ==")
    try:
        ET.parse(ATLAS_LSX)
        pin(True, "ET.parse Icons_Skills.lsx")
    except Exception as exc:  # noqa: BLE001
        problems.append("Icons_Skills.lsx: %s" % exc)
        pin(False, "ET.parse Icons_Skills.lsx: %s" % exc)
    root = ET.parse(ATLAS_LSX).getroot()
    regions = {r.get("id"): r for r in root.findall("region")}
    pin("IconUVList" in regions and "TextureAtlasInfo" in regions,
        "regions present: %s" % sorted(regions))
    uv = []
    for node in regions["IconUVList"].iter("node"):
        if node.get("id") != "IconUV":
            continue
        a = {x.get("id"): x.get("value") for x in node.findall("attribute")}
        uv.append((a["MapKey"], float(a["U1"]), float(a["U2"]),
                   float(a["V1"]), float(a["V2"])))
    want_delta = (CELL - 1) / float(SIZE)
    print("  MapKeys: %s" % [u[0] for u in uv])
    for key, u1, u2, v1, v2 in uv:
        pin(abs((u2 - u1) - want_delta) < 1e-12 and abs((v2 - v1) - want_delta) < 1e-12,
            "%s: U2-U1 = %.12f == 63/1024 = %.12f" % (key, u2 - u1, want_delta))
        print("           U1=%s U2=%s V1=%s V2=%s" % (num(u1), num(u2), num(v1), num(v2)))
    pin([u[0] for u in uv] == [n for n, _c, _r in placed],
        "MapKey list == available ICONS (%d)" % len(placed))
    spec = spec_icon_names()
    ours = sorted(n for n, _ in ICONS)
    pin(len(ours) == len(ICONS), "ICONS table: %d entries" % len(ours))
    pin(len(set(ours)) == len(ours), "ICONS table has no duplicate names")
    if spec is not None:
        only_md = sorted(set(spec) - set(ours))
        only_table = sorted(set(ours) - set(spec))
        pin(not only_md, "every icon named in the spec md is in ICONS (%d in md)" % len(spec))
        print("  spec md: %d icons | ICONS table: %d" % (len(spec), len(ours)))
        if only_md:
            print("     only in md   : %s" % only_md)
        if only_table:
            print("     only in table: %s  (规格 md 待同步)" % only_table)
    missing = [png for _n, png in ICONS if not os.path.exists(os.path.join(SRC_DIR, png))]
    print("  sources: %d available / %d missing" % (len(placed), len(missing)))
    info = {n.get("id"): {x.get("id"): x.get("value") for x in n.findall("attribute")}
            for n in regions["TextureAtlasInfo"].iter("node")
            if n.get("id") in ("TextureAtlasIconSize", "TextureAtlasPath",
                               "TextureAtlasTextureSize")}
    pin(info.get("TextureAtlasIconSize", {}) == {"Height": "64", "Width": "64"},
        "TextureAtlasIconSize 64/64")
    pin(info.get("TextureAtlasTextureSize", {}) == {"Height": "1024", "Width": "1024"},
        "TextureAtlasTextureSize 1024/1024")
    pin(info.get("TextureAtlasPath", {}).get("Path") == "Assets/Textures/Icons/SC_Icons.dds",
        "TextureAtlasPath = %s" % info.get("TextureAtlasPath", {}).get("Path"))
    pin(info.get("TextureAtlasPath", {}).get("UUID") == ATLAS_UUID,
        "TextureAtlasPath UUID = %s" % ATLAS_UUID)

    print("\n== 4. TextureBank (lsx + lsf) ==")
    try:
        ET.parse(TB_LSX)
        pin(True, "ET.parse _merged.lsx")
    except Exception as exc:  # noqa: BLE001
        problems.append("_merged.lsx: %s" % exc)
        pin(False, "ET.parse _merged.lsx: %s" % exc)
    tbroot = ET.parse(TB_LSX).getroot()
    tb_res = []
    for node in tbroot.iter("node"):
        if node.get("id") != "Resource":
            continue
        tb_res.append({x.get("id"): x.get("value") for x in node.findall("attribute")})
    pin(len(tb_res) == 1, "TextureBank has exactly 1 Resource")
    same_tpl = tb_lsx_vs_template()
    if same_tpl is not None:
        text_eq, struct_eq = same_tpl
        pin(text_eq, "_merged.lsx text == 5eSpells template after ID/Name/SourceFile "
                     "substitution (BOM/CRLF/trailing spaces normalised)")
        pin(struct_eq, "_merged.lsx XML structure == 5eSpells template")
    lx = tb_res[0]
    pin(lx.get("ID") == ATLAS_UUID, "lsx ID %s == atlas UUID" % lx.get("ID"))
    pin(lx.get("Name") == ATLAS, "lsx Name = %s" % lx.get("Name"))
    pin(lx.get("SourceFile") == TB_SOURCEFILE, "lsx SourceFile = %s" % lx.get("SourceFile"))
    src_on_disk = os.path.join(P1, lx.get("SourceFile", "").replace("/", os.sep))
    pin(os.path.exists(src_on_disk),
        "SourceFile resolves to existing file: %s (%d bytes)"
        % (os.path.relpath(src_on_disk, WS), os.path.getsize(src_on_disk)))

    if tb_doc2 is None:
        pin(True, "lsf TextureBank checks SKIPPED (LSLib not available; .lsx is"
                  " authoritative and packed)")
    else:
        back = tb_doc2["save"]["regions"]
        pin(sorted(back) == ["TextureBank"], "lsf regions = %s" % sorted(back))
        bres = back["TextureBank"]["Resource"]
        pin(len(bres) == 1, "lsf TextureBank has exactly 1 Resource")
        b = {k: v["value"] for k, v in bres[0].items()}
        pin(b.get("ID") == ATLAS_UUID, "lsf ID %s == atlas UUID" % b.get("ID"))
        pin(b.get("Name") == ATLAS, "lsf Name = %s" % b.get("Name"))
        pin(b.get("SourceFile") == TB_SOURCEFILE, "lsf SourceFile = %s" % b.get("SourceFile"))
        pin(b.get("Template") == "Icons_Items" and b.get("Type") == 0
            and b.get("SRGB") is True and b.get("Streaming") is True
            and b.get("Localized") is False
            and b.get("_OriginalFileVersion_") == 144115188075855873,
            "lsf Localized/SRGB/Streaming/Template/Type/_OriginalFileVersion_ == template")
        pin(b.get("ID") == lx.get("ID"), "lsf ID == lsx ID (same UUID, both files)")
        pin(tb_doc2["save"]["header"]["version"] == TB_LSF_VERSION,
            "lsf header.version = %s (vanilla Shared bank)" % TB_LSF_VERSION)

    print("\n== 5. Pillow decode ==")
    try:
        im = Image.open(ATLAS_DDS)
        im.load()
        pin(im.size == (SIZE, SIZE), "Pillow Image.open(SC_Icons.dds).load() -> %s %s"
            % (im.size, im.mode))
    except Exception as exc:  # noqa: BLE001
        problems.append("Pillow cannot decode SC_Icons.dds: %s" % exc)
        pin(False, "Pillow decode: %s" % exc)
    for name, _col, _row in placed:
        for d in (TOOLTIP_DIR, CTRL_DIR):
            p = os.path.join(d, name + ".DDS")
            try:
                im = Image.open(p)
                im.load()
                pin(True, "Pillow %s -> %s" % (os.path.basename(os.path.dirname(p))
                                               + "/" + name + ".DDS", im.size))
            except Exception as exc:  # noqa: BLE001
                problems.append("Pillow: %s: %s" % (p, exc))
                pin(False, "Pillow %s: %s" % (p, exc))

    print("\n== 6. lsx parse + old file removal ==")
    pin(old_lsx_state in ("deleted", "absent"),
        "old GUI/SC_Icons.lsx: %s (no references left in the tree)" % old_lsx_state)

    if problems:
        print("\nPROBLEMS:")
        for p in problems:
            print("  -", p)
        raise SystemExit(1)
    bad = [m for ok, m in PIND if not ok]
    if bad:
        raise SystemExit("\n%d assertion(s) failed" % len(bad))


def dds_header_bytes(data):
    magic, size, flags, height, width, pitch, depth, mips = struct.unpack(
        "<4sIIIIIII", data[:32])
    pf_size, pf_flags, fourcc, rgb_bits = struct.unpack("<II4sI", data[76:92])
    caps, caps2, caps3, caps4 = struct.unpack("<IIII", data[108:124])
    return {"magic": magic, "size": size, "flags": flags, "height": height,
            "width": width, "pitch": pitch, "depth": depth, "mips": mips,
            "pf_size": pf_size, "pf_flags": pf_flags,
            "fourcc": fourcc.decode("ascii", "replace").rstrip("\x00"),
            "caps": caps, "caps2": caps2, "caps3": caps3, "caps4": caps4}


# --------------------------------------------------------------------------- #
# main
# --------------------------------------------------------------------------- #
def build(dry_run=False, prune=False, write_lsf=False):
    have, missing = scan_sources()
    if not have:
        raise SystemExit("no source png found in %s (use --icons-dir)" % SRC_DIR)
    have_names = [n for n, _ in have]
    print("0. %s: 已入图集 %d 张 / 缺 %d 张 (共 %d)"
          % (paths.rel(SRC_DIR), len(have), len(missing), len(ICONS)))
    if missing:
        print("   缺 (skip, 不替代): %s" % ", ".join(missing))
    if len(have) > GRID * GRID:
        raise SystemExit("too many icons for a %dx%d grid" % (GRID, GRID))

    print("1. atlas %dx%d, %dx%d cells" % (SIZE, SIZE, GRID, GRID))
    for i, (name, _p) in enumerate(have):
        col, row = i % GRID, i // GRID
        u1, u2, v1, v2 = uv_rect(col, row)
        print("   %-24s cell (%2d,%2d)  U %s..%s  V %s..%s"
              % (name, col, row, num(u1), num(u2), num(v1), num(v2)))

    stale = stale_path_dds(set(have_names))
    if stale:
        if prune and not dry_run:
            for p in stale:
                os.remove(p)
            print("   pruned %d stale path DDS (no source png): %s"
                  % (len(stale), ", ".join(os.path.basename(p) for p in stale)))
        else:
            print("   note: %d stale path DDS from earlier runs (source png missing now):"
                  % len(stale))
            for p in stale:
                print("     %s%s" % (os.path.relpath(p, WS),
                                     "  (would delete with --prune)" if prune else ""))

    if dry_run:
        print("\nDRY-RUN: 未写入任何文件。会写：")
        print("   %s (%dx%d BC3, %d mips, %d icons)"
              % (os.path.relpath(ATLAS_DDS, WS), SIZE, SIZE,
                 chain_len(SIZE, SIZE), len(have)))
        print("   %s (%d IconUV)" % (os.path.relpath(ATLAS_LSX, WS), len(have)))
        print("   %s + .lsf (1 TextureBank resource, UUID %s)"
              % (paths.rel(TB_LSX), ATLAS_UUID))
        print("   %d tooltip 380x380 + %d controller 144x144 DDS"
              % (len(have), len(have)))
        for fname, entry, icon in STAT_WIRES:
            print("   stats %s: %s -> %s" % (fname, entry, icon))
        names = spec_icon_names()
        ours = sorted(n for n, _ in ICONS)
        if names is not None:
            print("   spec md: %d icons | our table: %d" % (len(names), len(ours)))
            only_md = sorted(set(names) - set(ours))
            only_table = sorted(set(ours) - set(names))
            if only_md:
                print("     only in md   : %s" % only_md)
            if only_table:
                print("     only in table: %s  (规格 md 待同步)" % only_table)
        return

    placed = build_atlas(have)
    write_atlas_lsx(placed)
    print("   wrote", paths.rel(ATLAS_DDS), os.path.getsize(ATLAS_DDS), "bytes")
    print("   wrote", paths.rel(ATLAS_LSX), os.path.getsize(ATLAS_LSX), "bytes")

    print("2. TextureBank (lsx + lsf)")
    write_tb_lsx()
    print("   wrote", paths.rel(TB_LSX), os.path.getsize(TB_LSX), "bytes")
    tb_doc, tb_doc2 = write_tb_lsf(force=write_lsf)
    if tb_doc2 is not None and write_lsf:
        print("   wrote", paths.rel(TB_LSF), os.path.getsize(TB_LSF), "bytes")
    elif tb_doc2 is None:
        print("   %s left untouched (LSLib missing)" % paths.rel(TB_LSF))

    print("3. path icons (tooltip 380 / controller 144)")
    for name, p in have:
        a = write_path_dds(name, p, TOOLTIP_SIZE, TOOLTIP_DIR)
        b = write_path_dds(name, p, CTRL_SIZE, CTRL_DIR)
        print("   %-24s %s (%d) / %s (%d)"
              % (name, paths.rel(a), os.path.getsize(a),
                 paths.rel(b), os.path.getsize(b)))

    print("4. stats bootstrap wiring (data \"Icon\" only)")
    wire_stats()

    print("5. remove old atlas lsx")
    state = remove_old_atlas_lsx()
    print("   %s: %s" % (paths.rel(OLD_ATLAS_LSX), state))

    verify(placed, tb_doc, tb_doc2, state)
    print("\nALL CHECKS PASSED (%d assertions)" % len(PIND))


def main(argv):
    global SRC_DIR
    dry = "--dry-run" in argv[1:]
    prune = "--prune" in argv[1:]
    force_lsf = "--write-lsf" in argv[1:]
    for i, a in enumerate(argv[1:]):
        if a == "--icons-dir":
            if i + 2 >= len(argv):
                raise SystemExit("--icons-dir needs a directory")
            SRC_DIR = os.path.abspath(argv[i + 2])
    build(dry_run=dry, prune=prune, write_lsf=force_lsf)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
