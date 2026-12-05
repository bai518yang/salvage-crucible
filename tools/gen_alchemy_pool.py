# -*- coding: utf-8 -*-
"""Rebuild the ``alchemy`` block of Shared/Data/Pools.lua from the item dump.

Design v3.2 §5.1 calls the material sub-pool "草药" but the user's rule is
broader: **all alchemy materials** (herbs + monster parts + extracts).  The
pool is therefore named ``alchemy``, not ``herbs``.

Scope (inclusion is by stat prefix, the item dump has no usable category column):

    ALCH_Extract_*                refined extracts            (63 rows)
    ALCH_Ingredient_Herb_*        herbs                       ( 2 rows)
    ALCH_Ingredient_Loot_*        lootable monster parts      (19 rows)

Deliberately excluded:

    BASE_* / BASE_ALCH_*          fake base rows, not real items
    ALCH_Solution_*               elixirs, already in ``consumables``
    ALCH_Ingredient_Part_*        internal duplicates of the matching Extract_* row
    ALCH_Ingredient_Mushroom_*    same duplicate pattern (ShadowrootSac)

Input : bg3loc/_tmp_items.tsv  (columns: stat, category, rarity, roottemplate, en, zh)
        Override with --items or $SC_ITEMS_TSV; the default is the sibling
        checkout layout ``<repo>/../bg3loc/_tmp_items.tsv`` (no absolute path).
Output: Mods/SalvageCrucible/ScriptExtender/Lua/Shared/Data/Pools.lua,
        only the lines between the two ``gen_alchemy_pool.py`` marker comments.

Deterministic: rows are de-duplicated by stat and sorted by stat, so running the
script twice produces byte-identical output (``--check`` exits 1 on any drift).
"""
import argparse
import csv
import io
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import paths  # noqa: E402

POOLS = os.path.join(paths.MOD, "ScriptExtender", "Lua", "Shared", "Data", "Pools.lua")
DEFAULT_ITEMS = os.path.join(os.path.dirname(paths.ROOT), "bg3loc", "_tmp_items.tsv")

BEGIN = "  -- >>> gen_alchemy_pool.py (auto-generated, do not edit by hand) >>>"
END = "  -- <<< gen_alchemy_pool.py <<<"
BLOCK_RE = re.compile(
    r"(?ms)^" + re.escape(BEGIN) + r"\n.*?^" + re.escape(END) + r"\n")
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")

#: stat prefixes that belong to the pool.
INCLUDE = ("ALCH_Extract_", "ALCH_Ingredient_Herb_", "ALCH_Ingredient_Loot_")
#: never included even if a prefix matches (defensive; none match today).
EXCLUDE = ("BASE_", "ALCH_Solution_", "ALCH_Ingredient_Part_",
           "ALCH_Ingredient_Mushroom_")


def lua_quote(text):
    """Quote a Python string as a single-line Lua string literal."""
    out = []
    for ch in text:
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif ord(ch) < 0x20:
            out.append("\\%03d" % ord(ch))
        else:
            out.append(ch)
    return '"' + "".join(out) + '"'


def load_rows(path):
    """Read the TSV and return the alchemy rows, sorted and de-duplicated."""
    if not os.path.isfile(path):
        raise SystemExit("item dump not found: %s\n"
                         "pass --items <file> or set $SC_ITEMS_TSV" % path)
    with io.open(path, encoding="utf-8", newline="") as fh:
        rows = list(csv.DictReader(fh, delimiter="\t"))
    picked, seen = [], set()
    for row in rows:
        stat = (row.get("stat") or "").strip()
        if not stat or not stat.startswith(INCLUDE):
            continue
        if stat.startswith(EXCLUDE):
            continue
        # ALCH_Ingredient_Part_* / Mushroom_* share a name with Extract_* rows.
        if stat.startswith("ALCH_Ingredient_") and stat.split("_")[2] not in ("Herb", "Loot"):
            continue
        tpl = (row.get("roottemplate") or "").strip().lower()
        if not UUID_RE.match(tpl):
            raise SystemExit("%s: bad roottemplate %r" % (stat, tpl))
        if stat in seen:
            raise SystemExit("%s: duplicate stat in %s" % (stat, path))
        seen.add(stat)
        zh = (row.get("zh") or "").strip() or (row.get("en") or "").strip() or stat
        picked.append({"stat": stat, "tpl": tpl, "zh": zh})
    picked.sort(key=lambda r: r["stat"])
    return picked


def render_block(rows):
    """The exact text that replaces the marker block (trailing newline included)."""
    lines = [
        BEGIN,
        "  -- 炼金材料池（设计 v3.2 §5.1 的「草药」= 全部炼金材料，不含纯卖钱的餐具/厨具）。",
        "  -- 口径：ALCH_Ingredient_Herb_* / ALCH_Ingredient_Loot_* / ALCH_Extract_*；",
        "  --       排除 BASE_* 假物品、ALCH_Solution_*（灵药已在 consumables 池）、",
        "  --       ALCH_Ingredient_Part_* 与 Mushroom_*（与 Extract_* 同素材的重复行）。",
        "  -- 来源：bg3loc/_tmp_items.tsv（roottemplate = 模板 UUID）；按 stat 排序，重复运行一致。",
        "  alchemy = {",
    ]
    for row in rows:
        lines.append('    {stat=%s, tpl=%s, zh=%s, kind="alchemy"},'
                     % (lua_quote(row["stat"]), lua_quote(row["tpl"]), lua_quote(row["zh"])))
    lines.append("  },")
    lines.append(END)
    return "\n".join(lines) + "\n"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--items", default=os.environ.get("SC_ITEMS_TSV", DEFAULT_ITEMS),
                    help="item dump TSV (default: %(default)s)")
    ap.add_argument("--pools", default=POOLS, help="Pools.lua to update (default: repo file)")
    ap.add_argument("--check", action="store_true",
                    help="do not write; exit 1 if Pools.lua is out of date")
    args = ap.parse_args(argv)

    rows = load_rows(args.items)
    if not rows:
        raise SystemExit("no alchemy rows matched in " + args.items)
    block = render_block(rows)

    with io.open(args.pools, encoding="utf-8") as fh:
        text = fh.read()
    if BLOCK_RE.search(text):
        new_text = BLOCK_RE.sub(lambda _m: block, text, count=1)
    else:
        anchor = "  consumables = {\n"
        if anchor not in text:
            raise SystemExit("marker block missing and no consumables anchor in " + args.pools)
        new_text = text.replace(anchor, block + anchor, 1)

    if args.check:
        if new_text != text:
            print("OUT OF DATE: %s" % paths.rel(args.pools))
            return 1
        print("up to date: %s (%d alchemy rows)" % (paths.rel(args.pools), len(rows)))
        return 0

    if new_text != text:
        with io.open(args.pools, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(new_text)
        print("wrote %s" % paths.rel(args.pools))
    else:
        print("unchanged %s" % paths.rel(args.pools))
    kinds = {}
    for row in rows:
        key = ("extract" if row["stat"].startswith("ALCH_Extract_")
               else "herb" if row["stat"].startswith("ALCH_Ingredient_Herb_")
               else "loot")
        kinds[key] = kinds.get(key, 0) + 1
    print("alchemy rows: %d (%s)" % (
        len(rows), ", ".join("%s=%d" % kv for kv in sorted(kinds.items()))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
