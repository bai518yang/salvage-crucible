# -*- coding: utf-8 -*-
"""生成"法术 → 伤害骰型"表（给 #2 奥术掌控的骰数翻倍用）。

输出: Mods/SalvageCrucible/ScriptExtender/Lua/Shared/Data/SpellDice.lua
       Public/SalvageCrucible/Stats/Generated/Data/SC_ArcaneHit.txt

字段：
    lvl   = 法术基础环位（SpellData 的 Level；戏法通常 0）
    dice  = 基础伤害骰（如 "8d6"），只取骰子部分，固定加值不记录
    dtype = 伤害类型（如 Fire）
    up    = 每升一环额外骰（"1d6"），无升环加成则没有该字段

要点：
  * **必须解析 using 继承**——很多法术本身只写 Level，伤害表达式写在父条目里
    （如 Projectile_RayOfFrost 通过 using 继承伤害）。
  * 伤害表达式优先 SpellSuccess，其次 SpellProperties；只取 DealDamage(xdY,Type)。
  * 升环加成取 TooltipUpcastDescriptionParams 的 DealDamage(xdY,Type)。
  * 跳过陷阱/AI 变体；保留戏法（环位 0），运行时由脚本按环位过滤。
"""
import io
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)

import paths  # noqa: E402
from lspk import PakFile  # noqa: E402

# The vanilla game data directory is machine specific, so it is never
# hard-coded: pass --game-data <dir> or set SC_GAME_DATA_DIR.
DATA_DIR = paths.game_data_dir()
PAKS = ([os.path.join(DATA_DIR, "Shared.pak"), os.path.join(DATA_DIR, "Gustav.pak")]
        if DATA_DIR else [])
OUT = os.path.join(paths.MOD, "ScriptExtender", "Lua", "Shared", "Data", "SpellDice.lua")
OUT_HIT = os.path.join(paths.STATS, "SC_ArcaneHit.txt")

ENTRY = re.compile(r'new entry\s+"([^"]+)"\s*\n((?:(?!new entry\s+").)*)', re.S)
FIELD = re.compile(r'^\s*(type|using)\s+"([^"]+)"|^\s*data\s+"([^"]+)"\s+"([^"]*)"', re.M)
DICE = re.compile(r'DealDamage\(\s*(\d+d\d+)\s*(?:[+-]\s*\d+)?\s*,\s*([A-Za-z]+)')

SKIP_SUFFIX = ("_Trap", "_AI")   # 名字含 _Trap 的一律跳过（见下）


def load_index():
    index = {}
    for pak in PAKS:
        with PakFile(pak) as p:
            files = [e for e in p.files
                     if e['name'].lower().endswith('.txt') and '/stats/generated/' in e['name'].lower()]
            for e in files:
                try:
                    txt = p.read_entry(e).decode('utf-8', 'replace')
                except Exception:
                    continue
                for m in ENTRY.finditer(txt):
                    name, body = m.group(1), m.group(2)
                    if name in index:
                        continue
                    typ = using = None
                    data = {}
                    for fm in FIELD.finditer(body):
                        if fm.group(1) == 'type':
                            typ = fm.group(2)
                        elif fm.group(1) == 'using':
                            using = fm.group(2)
                        elif fm.group(4) is not None:
                            data[fm.group(3)] = fm.group(4)
                    index[name] = dict(type=typ, using=using, data=data)
    return index


def resolve(index, name, field, depth=0):
    e = index.get(name)
    if not e or depth > 8:
        return None
    if field in e['data']:
        return e['data'][field]
    if e['using']:
        return resolve(index, e['using'], field, depth + 1)
    return None


def resolve_type(index, name, depth=0):
    e = index.get(name)
    if not e or depth > 8:
        return None
    if e['type']:
        return e['type']
    if e['using']:
        return resolve_type(index, e['using'], depth + 1)
    return None


def _cli(argv):
    """--game-data <dir> overrides the vanilla Data directory for this run."""
    global DATA_DIR, PAKS
    for i, a in enumerate(argv):
        if a == "--game-data" and i + 1 < len(argv):
            DATA_DIR = paths.game_data_dir(argv[i + 1])
            PAKS = ([os.path.join(DATA_DIR, "Shared.pak"), os.path.join(DATA_DIR, "Gustav.pak")]
                    if DATA_DIR else [])


def main():
    missing = [p for p in PAKS if not os.path.isfile(p)]
    if not PAKS or missing:
        raise SystemExit(
            "vanilla game data not found: %s\n"
            "Pass --game-data <...>/Baldurs Gate 3/Data or set $SC_GAME_DATA_DIR.\n"
            "This one-shot generator reads Shared.pak + Gustav.pak; it is not part of\n"
            "the normal rebuild (gen_stats.py / icon_pipeline.py / build_pak.py)."
            % (", ".join(missing) if missing else "no directory configured"))
    index = load_index()
    table = {}
    for name, e in index.items():
        if '_Trap' in name or any(name.endswith(s) for s in SKIP_SUFFIX):
            continue
        if resolve_type(index, name) != 'SpellData':
            continue
        lvl = resolve(index, name, 'Level')
        if lvl is None:
            continue
        try:
            lvl = int(lvl)
        except ValueError:
            continue
        hit = None
        for key in ('SpellSuccess', 'SpellProperties'):
            mm = DICE.search(resolve(index, name, key) or '')
            if mm:
                hit = mm
                break
        if not hit:
            continue
        dice, dtype = hit.group(1), hit.group(2)
        # 伤害类型以 DamageType 字段为准（更稳），没有则用表达式里的
        dfield = resolve(index, name, 'DamageType')
        if dfield:
            dtype = dfield.strip()
        up = None
        mu = DICE.search(resolve(index, name, 'TooltipUpcastDescriptionParams') or '')
        if mu:
            up = mu.group(1)
        if dtype in ('None', ''):
            continue
        # 环位变体（Projectile_Fireball_5 这类）：骰数已按环位写死，运行时不再按 SpellLevel 缩放
        fixed = False
        mv = re.match(r'^(.*)_([2-9])$', name)
        if mv and mv.group(1) in index:
            fixed = True
        table[name] = dict(lvl=lvl, dice=dice, dtype=dtype, up=up, fixed=fixed)

    names = sorted(table)
    lines = ["-- Auto-generated by t292_gen_spell_dice.py (design v3.2 §5.4 #2). DO NOT EDIT.",
             "-- 法术 → 伤害骰型（骰数翻倍用）。dice 只含骰子；up = 每升一环的额外骰。",
             "-- 已解析 using 继承；跳过陷阱/AI 变体。",
             "return {"]
    for n in names:
        v = table[n]
        parts = ['lvl = %d' % v['lvl'], 'dice = "%s"' % v['dice'], 'dtype = "%s"' % v['dtype']]
        if v['up']:
            parts.append('up = "%s"' % v['up'])
        if v['fixed']:
            parts.append('fixed = true')
        lines.append('  ["%s"] = { %s },' % (n, ", ".join(parts)))
    lines.append("}")
    lines.append("")
    io.open(OUT, "w", encoding="utf-8", newline="\n").write("\n".join(lines))
    print("spells with damage dice:", len(names))
    lv = {}
    for v in table.values():
        lv[v['lvl']] = lv.get(v['lvl'], 0) + 1
    print("by level:", dict(sorted(lv.items())))
    print("size:", os.path.getsize(OUT), "bytes")

    # ---- 伤害载体状态：每个 (骰型, 类型) 一条，让伤害走正常伤害管线（有类型、有掷骰过程）----
    def scaled_dice(v, level):
        """基础条目按环位缩放后的骰型；无法缩放时返回原骰型。"""
        if v['fixed'] or not v['up']:
            return v['dice']
        n1, s1 = re.match(r'^(\d+)d(\d+)$', v['dice']).groups() if re.match(r'^(\d+)d(\d+)$', v['dice']) else (None, None)
        m2 = re.match(r'^(\d+)d(\d+)$', v['up'])
        if not n1 or not m2:
            return v['dice']
        n2, s2 = m2.groups()
        if s1 != s2:
            return v['dice']
        extra = max(0, level - v['lvl'])
        return '%dd%s' % (int(n1) + extra * int(n2), s1)

    pairs = []
    seen = set()
    for v in table.values():
        if v['dtype'] in ('None', ''):
            continue
        candidates = [v['dice']]
        if not v['fixed'] and v['up']:
            candidates += [scaled_dice(v, lv) for lv in range(v['lvl'], 10)]
        for dice_s in candidates:
            key = (dice_s, v['dtype'])
            if key in seen:
                continue
            seen.add(key)
            pairs.append(key)
    pairs.sort()
    hit_lines = []
    for dice, dtype in pairs:
        sid = "SCR_AD_%s_%s" % (dice, dtype)
        hit_lines.append('new entry "%s"' % sid)
        hit_lines.append('type "StatusData"')
        hit_lines.append('data "StatusType" "BOOST"')
        hit_lines.append('data "DisplayName" "h5c1a0000000000000000000000000ff3"')
        hit_lines.append('data "Description" "h5c1a000000000000000000000000003a"')
        hit_lines.append('data "Icon" "PassiveFeature_Tough"')
        hit_lines.append('data "StackId" "%s"' % sid)
        hit_lines.append('data "OnApplyFunctors" "DealDamage((%s)/2,%s,Magical);RemoveStatus(SELF,%s)"'
                         % (dice, dtype, sid))
        hit_lines.append('data "StatusPropertyFlags" "DisableOverhead;DisablePortraitIndicator;DisableCombatlog"')
        hit_lines.append('')
    io.open(OUT_HIT, "w", encoding="utf-8", newline="\n").write("\n".join(hit_lines))
    print("damage carrier statuses:", len(pairs), "->", OUT_HIT,
          os.path.getsize(OUT_HIT), "bytes")


if __name__ == "__main__":
    _cli(sys.argv[1:])
    main()
