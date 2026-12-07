# -*- coding: utf-8 -*-
"""Offline probability / pool-table checks (design v3.2, no game required).

Reads only repository files:

    Mods/SalvageCrucible/ScriptExtender/Lua/Shared/Data/Consts.lua
    Mods/SalvageCrucible/ScriptExtender/Lua/Shared/Data/Pools.lua

and asserts the numbers the design document pins down:

  1. second-round conditional probabilities for tiers 0..5, recomputed from
     P0 / P1 / TIER_Q  (10/45/35/10 ... 5/35/40/20)
  2. real per-draw probabilities = conditional x (1 - FAIL_CHANCE) = x0.95
  3. consumable rarity real per-draw = consumable share x RARITY_P
  4. material / consumable quantity tables (3+tier, 5*(3+tier), 2+tier, caps)
  5. invariants that the rework must NOT move (fail rate, A cap, perm tiers)

It also prints live pool counts (supplies / alchemy / consumables by rarity) so
a human can eyeball the data.  Exits non-zero on any failed assertion.

Usage: python tools/check_tables.py
"""
import io
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import paths  # noqa: E402

CONSTS = os.path.join(paths.MOD, "ScriptExtender", "Lua", "Shared", "Data", "Consts.lua")
POOLS = os.path.join(paths.MOD, "ScriptExtender", "Lua", "Shared", "Data", "Pools.lua")

CATS = ("material", "consumable", "temp", "permanent")
RARITIES = ("Common", "Uncommon", "Rare", "VeryRare")
TIER_Q = (0.0, 0.2, 0.4, 0.6, 0.8, 1.0)

#: design v3.2 §4.2 "第二轮条件概率（通过第一轮后）"
COND = (
    (10, 45, 35, 10),
    (9, 43, 36, 12),
    (8, 41, 37, 14),
    (7, 39, 38, 16),
    (6, 37, 39, 18),
    (5, 35, 40, 20),
)
#: design v3.2 §4.2 "真实每抽概率（x 0.95）"
REAL = (
    (9.500, 42.750, 33.250, 9.500),
    (8.550, 40.850, 34.200, 11.400),
    (7.600, 38.950, 35.150, 13.300),
    (6.650, 37.050, 36.100, 15.200),
    (5.700, 35.150, 37.050, 17.100),
    (4.750, 33.250, 38.000, 19.000),
)
#: design v3.2 §4.3 "消耗品真实每抽概率"
CONSUMABLE_REAL = (
    (4.275, 21.375, 12.825, 4.275),
    (4.085, 20.425, 12.255, 4.085),
    (3.895, 19.475, 11.685, 3.895),
    (3.705, 18.525, 11.115, 3.705),
    (3.515, 17.575, 10.545, 3.515),
    (3.325, 16.625, 9.975, 3.325),
)
#: design v3.2 §4.4 数量表
QTY_TABLE = {
    "food": (3, 4, 5, 6, 7, 8),
    "pack": (1, 2, 3, 4, 5, 6),
    "herb": (15, 20, 25, 30, 35, 40),
    "consumable": (5, 8, 11, 14, 17, 20),
}

TOL = 1e-6


# ---------------------------------------------------------------------------
# minimal Lua literal reader (tables of names / strings / numbers only)
# ---------------------------------------------------------------------------
class LuaTable(object):
    def __init__(self):
        self.arr = []
        self.map = {}

    def __getitem__(self, key):
        if isinstance(key, int):
            return self.arr[key - 1]
        return self.map[key]

    def __contains__(self, key):
        return key in self.map

    def __len__(self):
        return len(self.arr)


class LuaParseError(Exception):
    pass


def _tokenize(src):
    toks, i, n = [], 0, len(src)
    while i < n:
        c = src[i]
        if c in " \t\r\n":
            i += 1
        elif src.startswith("--", i):
            if src.startswith("--[[", i):
                end = src.find("]]", i + 4)
                if end < 0:
                    raise LuaParseError("unterminated long comment")
                i = end + 2
            else:
                end = src.find("\n", i)
                i = n if end < 0 else end + 1
        elif c == '"':
            i += 1
            buf = []
            while i < n and src[i] != '"':
                if src[i] == "\\":
                    i += 1
                    esc = src[i] if i < n else ""
                    buf.append({"n": "\n", "r": "\r", "t": "\t"}.get(esc, esc))
                else:
                    buf.append(src[i])
                i += 1
            if i >= n:
                raise LuaParseError("unterminated string")
            i += 1
            toks.append(("str", "".join(buf)))
        elif c.isdigit() or (c == "-" and i + 1 < n and src[i + 1].isdigit()):
            j = i + 1
            while j < n and (src[j].isdigit() or src[j] in ".eE+-"):
                if src[j] in "+-" and src[j - 1] not in "eE":
                    break
                j += 1
            raw = src[i:j]
            toks.append(("num", float(raw) if any(ch in raw for ch in ".eE") else int(raw)))
            i = j
        elif c.isalpha() or c == "_":
            j = i + 1
            while j < n and (src[j].isalnum() or src[j] == "_"):
                j += 1
            toks.append(("name", src[i:j]))
            i = j
        elif c in "{}[]=,":
            toks.append(("punct", c))
            i += 1
        else:
            raise LuaParseError("unexpected character %r" % c)
    return toks


def _parse_value(toks, i):
    kind, val = toks[i]
    if kind == "str" or kind == "num":
        return val, i + 1
    if kind == "name":
        return {"true": True, "false": False, "nil": None}[val], i + 1
    if val == "{":
        return _parse_table(toks, i)
    raise LuaParseError("unexpected token %r" % (toks[i],))


def _parse_table(toks, i):
    if toks[i] != ("punct", "{"):
        raise LuaParseError("expected {")
    i += 1
    table = LuaTable()
    while True:
        if i >= len(toks):
            raise LuaParseError("unterminated table")
        if toks[i] == ("punct", "}"):
            return table, i + 1
        if toks[i][0] == "name" and i + 1 < len(toks) and toks[i + 1] == ("punct", "="):
            key = toks[i][1]
            value, i = _parse_value(toks, i + 2)
            table.map[key] = value
        else:
            value, i = _parse_value(toks, i)
            table.arr.append(value)
        if i < len(toks) and toks[i] == ("punct", ","):
            i += 1
        elif i < len(toks) and toks[i] == ("punct", "}"):
            continue
        else:
            raise LuaParseError("expected , or }")


def load_lua_table(path):
    with io.open(path, encoding="utf-8") as fh:
        toks = _tokenize(fh.read())
    for i, tok in enumerate(toks):
        if tok == ("name", "return"):
            value, _ = _parse_value(toks, i + 1)
            if not isinstance(value, LuaTable):
                raise LuaParseError("%s: return value is not a table" % path)
            return value
    raise LuaParseError("%s: no return statement" % path)


# ---------------------------------------------------------------------------
# reporting helpers
# ---------------------------------------------------------------------------
class Reporter(object):
    def __init__(self):
        self.failures = []

    def check(self, ok, label, detail=""):
        mark = "OK  " if ok else "FAIL"
        print("[%s] %s%s" % (mark, label, ("  " + detail) if detail else ""))
        if not ok:
            self.failures.append(label)

    def close(self, label, got, want):
        ok = abs(got - want) <= TOL
        self.check(ok, label, "got %.6f want %.6f" % (got, want))
        return ok


def pct(weight, total):
    return 100.0 * weight / total


def main():
    rep = Reporter()
    C = load_lua_table(CONSTS)
    P = load_lua_table(POOLS)

    print("== constants ==")
    rep.close("A.RATE == 1.00 (no value discount)", C["A"]["RATE"], 1.00)
    rep.check(C["DRAW"]["ITEM_LIMIT"] == 100, "DRAW.ITEM_LIMIT == 100",
              "got %s" % C["DRAW"]["ITEM_LIMIT"])
    for cat in CATS:
        rep.check(C["P0"][cat] == COND[0][CATS.index(cat)],
                  "P0.%s == %s" % (cat, COND[0][CATS.index(cat)]),
                  "got %s" % C["P0"][cat])
        rep.check(C["P1"][cat] == COND[5][CATS.index(cat)],
                  "P1.%s == %s" % (cat, COND[5][CATS.index(cat)]),
                  "got %s" % C["P1"][cat])
    for i, rarity in enumerate(RARITIES):
        rep.check(C["RARITY_P"][rarity] == (10, 50, 30, 10)[i],
                  "RARITY_P.%s == %s" % (rarity, (10, 50, 30, 10)[i]),
                  "got %s" % C["RARITY_P"][rarity])

    # unchanged invariants from the old design
    print("\n== unchanged invariants ==")
    rep.close("DRAW.FAIL_CHANCE == 0.05", C["DRAW"]["FAIL_CHANCE"], 0.05)
    rep.check(C["A"]["CAP"] == 2400, "A.CAP == 2400", "got %s" % C["A"]["CAP"])
    rep.check((C["PERM_TIER_P"]["gold"], C["PERM_TIER_P"]["purple"],
               C["PERM_TIER_P"]["blue"]) == (10, 30, 60),
              "PERM_TIER_P == 10/30/60", "got %s" % C["PERM_TIER_P"].map)
    rep.check(sum(C["RING_P"].arr) == 100, "RING_P sums to 100",
              "got %s" % sum(C["RING_P"].arr))

    fail = C["DRAW"]["FAIL_CHANCE"]
    print("\n== 2nd round conditional probability: (1-q)*P0 + q*P1 ==")
    print("tier | material | consumable |   temp | permanent")
    for tier in range(6):
        q = C["TIER_Q"].arr[tier]
        if abs(q - TIER_Q[tier]) > TOL:
            rep.check(False, "TIER_Q[%d] == %s" % (tier, TIER_Q[tier]), "got %s" % q)
        w = [((1 - q) * C["P0"][cat] + q * C["P1"][cat]) for cat in CATS]
        total = sum(w)
        got = [pct(x, total) for x in w]
        print("  %d  | %6.2f%% | %8.2f%% | %5.2f%% | %8.2f%%" % ((tier,) + tuple(got)))
        for i, cat in enumerate(CATS):
            rep.close("tier %d %s conditional" % (tier, cat), got[i], COND[tier][i])

    print("\n== real per-draw probability: conditional x (1 - %.2f) ==" % fail)
    print("tier | material | consumable |   temp | permanent")
    for tier in range(6):
        q = TIER_Q[tier]
        w = [((1 - q) * C["P0"][cat] + q * C["P1"][cat]) for cat in CATS]
        total = sum(w)
        got = [pct(x, total) * (1 - fail) for x in w]
        print("  %d  | %6.3f%% | %8.3f%% | %6.3f%% | %8.3f%%" % ((tier,) + tuple(got)))
        for i, cat in enumerate(CATS):
            rep.close("tier %d %s real" % (tier, cat), got[i], REAL[tier][i])

    print("\n== consumable rarity, real per draw: consumable share x RARITY_P ==")
    print("tier |  Common | Uncommon |    Rare | VeryRare")
    for tier in range(6):
        q = TIER_Q[tier]
        share = pct((1 - q) * C["P0"]["consumable"] + q * C["P1"]["consumable"], 100.0) * (1 - fail)
        got = [share * C["RARITY_P"][r] / 100.0 for r in RARITIES]
        print("  %d  | %6.3f%% | %7.3f%% | %6.3f%% | %7.3f%%" % ((tier,) + tuple(got)))
        for i, r in enumerate(RARITIES):
            rep.close("tier %d %s real" % (tier, r), got[i], CONSUMABLE_REAL[tier][i])

    print("\n== quantity table (§4.4) ==")
    for tier in range(6):
        food = min(C["QTY"]["food"] + tier, C["QTY_CAP"]["food"])
        pack = min(C["QTY"]["pack"] + tier, C["QTY_CAP"]["pack"])
        herb = min(C["QTY"]["herbMul"] * (C["QTY"]["herbBase"] + tier), C["QTY_CAP"]["herb"])
        step = C["QTY"]["consumableStep"] if "consumableStep" in C["QTY"] else 1
        cons = min(C["QTY"]["consumable"] + step * tier, C["QTY_CAP"]["consumable"])
        got = {"food": food, "pack": pack, "herb": herb, "consumable": cons}
        print("  tier %d: food=%d pack=%d herb=%d consumable=%d"
              % (tier, food, pack, herb, cons))
        for key in ("food", "pack", "herb", "consumable"):
            rep.check(got[key] == QTY_TABLE[key][tier],
                      "tier %d %s qty == %d" % (tier, key, QTY_TABLE[key][tier]),
                      "got %d" % got[key])

    # ---- pools -----------------------------------------------------------
    print("\n== pools ==")
    rep.check("materials" not in P, "Pools.materials removed (no tableware sales)" )
    supplies = P["supplies"].arr
    packs = [e for e in supplies if e.map.get("kind") == "pack"]
    foods = [e for e in supplies if e.map.get("kind") == "food"]
    bad = [e.map["stat"] for e in supplies
           if e.map.get("kind") not in ("pack", "food") or (e.map.get("supply") or 0) < 20]
    print("supplies: %d entries (pack=%d food=%d)" % (len(supplies), len(packs), len(foods)))
    rep.check(not bad, "supplies only pack/food with supply >= 20", "bad=%s" % bad[:5])
    rep.check(len(packs) == 2, "supplies have 2 camp packs", "got %d" % len(packs))

    alchemy = P["alchemy"].arr
    uuid_ok = all(len(e.map.get("tpl", "")) == 36 and e.map["tpl"].count("-") == 4
                  for e in alchemy)
    zh_missing = [e.map["stat"] for e in alchemy if not e.map.get("zh")]
    kinds = set(e.map.get("kind") for e in alchemy)
    print("alchemy: %d entries (kind=%s, tpl uuid ok=%s, zh missing=%d)"
          % (len(alchemy), ",".join(sorted(kinds)), uuid_ok, len(zh_missing)))
    print("         first=%s last=%s"
          % (alchemy[0].map["stat"] if alchemy else "-",
             alchemy[-1].map["stat"] if alchemy else "-"))
    rep.check(len(alchemy) > 0, "alchemy pool is not empty", "got %d" % len(alchemy))
    rep.check(uuid_ok, "alchemy tpl all look like UUIDs")
    rep.check(not zh_missing, "alchemy zh never empty", "missing=%s" % zh_missing[:5])
    rep.check(kinds == {"alchemy"}, "alchemy kind field", "got %s" % kinds)

    consumables = P["consumables"].arr

    def rarity_of(entry):
        r = entry.map.get("rarity")
        return "Common" if r in (None, "", "无") else r

    def is_low_scroll(entry):
        lvl = entry.map.get("lvl")
        return entry.map.get("cat") == "scroll" and isinstance(lvl, int) and lvl < 2

    by_rarity = {r: 0 for r in RARITIES}
    for entry in consumables:
        by_rarity[rarity_of(entry)] = by_rarity[rarity_of(entry)] + 1
    dropped = [e for e in consumables if is_low_scroll(e)]
    drawable = [e for e in consumables if not is_low_scroll(e)]
    draw_by_rarity = {r: 0 for r in RARITIES}
    for entry in drawable:
        draw_by_rarity[rarity_of(entry)] = draw_by_rarity[rarity_of(entry)] + 1
    print("consumables: %d entries  %s" % (len(consumables), by_rarity))
    print("  after removing cantrip/1st-level scrolls: %d entries  %s"
          % (len(drawable), draw_by_rarity))
    print("  removed scrolls: %d (%s)"
          % (len(dropped), ", ".join(e.map["stat"] for e in dropped[:4]) + (" ..." if len(dropped) > 4 else "")))
    rep.check(all(not is_low_scroll(e) for e in drawable), "draw pool has no cat=scroll lvl<2")
    for r in RARITIES:
        rep.check(draw_by_rarity[r] > 0, "drawable consumables at %s" % r,
                  "got %d" % draw_by_rarity[r])

    mods = P["modConsumables"].arr if "modConsumables" in P else []
    no_lvl = [e for e in mods if not isinstance(e.map.get("lvl"), int)]
    print("modConsumables: %d entries, %d without lvl (kept, logged by Rewards.lua)"
          % (len(mods), len(no_lvl)))

    print()
    if rep.failures:
        print("FAILED: %d check(s): %s" % (len(rep.failures), ", ".join(rep.failures)))
        return 1
    print("ALL CHECKS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
