# -*- coding: utf-8 -*-
"""wire_icons.py -- wire the SC_Icon_* art set onto every target entry.

Default is a DRY RUN: nothing on disk is touched.

    python tools/wire_icons.py                  # plan + diff summary + UNRESOLVED
    python tools/wire_icons.py --apply          # really wire (see below)
    python tools/wire_icons.py --only SCR_DB_   # restrict to entries with this prefix
    python tools/wire_icons.py --apply --only 5c1000

What "--apply" does, in this order:

  1. gen_stats.py owns SC_Perm / SC_Aura / SC_Hunter / SC_Resonance /
     SC_Chaos / SC_Interrupts.  It is patched (idempotently, backup under
     dist/.work/wire_icons/) with an entry->icon table + `icon_for()` and its
     stats_text()/fate entry then honour it, and gen_stats.py is re-run.  Editing
     the generated .txt files alone would be undone by the next gen_stats run.
  2. hand-written stats files (SC_Main.txt, SC_Debuff_*.txt):
     only the `data "Icon"` line of each targeted entry is replaced; every
     other byte of the file is left alone.
  3. RootTemplates: 6 item/container templates get their icon through
     tpl_icon.set_icon() (keeps its backup + read-back verification).

It then verifies: every wired entry carries the mapped icon, no non-Icon
line changed, and a second run is a no-op (idempotent).
"""
import io
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
if HERE not in sys.path:
    sys.path.insert(0, HERE)
import paths                            # noqa: E402
import tpl_icon as T298                 # noqa: E402  (RootTemplate icon read/write)
import icon_pipeline as P299            # noqa: E402  (the SC_Icon_* table)

DATA = paths.STATS
ROOTTPL = paths.ROOTTPL
T291 = os.path.join(HERE, "gen_stats.py")
BACKUP = os.path.join(paths.WORK, "wire_icons")
WORK = BACKUP

SPEC_MD = os.path.join(paths.DOCS, "icon_spec.md")

# files rewritten by gen_stats.py -- must be wired through its source
GENERATED = ["SC_Perm.txt", "SC_Aura.txt", "SC_Hunter.txt", "SC_Resonance.txt",
             "SC_Chaos.txt", "SC_Interrupts.txt"]

# --- explicit entry -> icon -------------------------------------------------
EXPLICIT = {
    # #17 献祭解除（专属动作）. 素材规格 §6 复用表
    "Shout_SCR_DB17_Purge": "SC_Icon_DB17_Action",
    # #18 共鸣演奏 / 维持 + 共鸣本体状态
    "Shout_SCR_Resonance": "SC_Icon_Buff_18",
    "Shout_SCR_Resonance_Maintain": "SC_Icon_Buff_18",
    "SCR_RESONANCE_SELF": "SC_Icon_Buff_18",
    # 反应（规格 §6 复用表）
    "SCR_Interrupt_Fate": "SC_Icon_Buff_05",
    "SCR_Interrupt_Chaos": "SC_Icon_Buff_10",
    # 熔炉流程 / 奖励技能（规格 §6）
    "SCR_Spell_Sacrifice": "SC_Icon_Spell_Sacrifice",
    "SCR_Spell_RwMat": "SC_Icon_Spell_RwMat",
    "SCR_Spell_RwCons": "SC_Icon_Spell_RwCons",
    # 4 个「奖励液体」技能复用它们实际发放的物品图标（2026-12-03 用户裁定）：
    #   RwLiq    -> SCR_MARK_RW_LIQ (liquid)   -> SCR_OBJ_Liquid    / 5c100002 熔炉灵液（深红瓶）
    #   RwGold   -> SCR_MARK_RW_GOLD           -> SCR_OBJ_ConcGold  / 5c100003 熔炉原液（金）
    #   RwPurple -> SCR_MARK_RW_PURPLE         -> SCR_OBJ_ConcPurple/ 5c100004 熔炉原液（紫）
    #   RwBlue   -> SCR_MARK_RW_BLUE           -> SCR_OBJ_ConcBlue  / 5c100005 熔炉原液（蓝）
    "SCR_Spell_RwLiq": "SC_Icon_Item_Liquid",
    "SCR_Spell_RwGold": "SC_Icon_Item_ConcGold",
    "SCR_Spell_RwPurple": "SC_Icon_Item_ConcPurple",
    "SCR_Spell_RwBlue": "SC_Icon_Item_ConcBlue",
}

# --- pattern rules (first match wins; %s = captured number) ------------------
RULES = [
    (re.compile(r"^SCR_PB_(\d{2})(?:_|$)"), "SC_Icon_Buff_%s"),        # #01..#20 + variants
    (re.compile(r"^SCR_PB_DB_(\d{2})(?:_|$)"), "SC_Icon_Debuff_%s"),   # debuff passive A
    (re.compile(r"^SCR_DB_(\d{2})(?:_|$)"), "SC_Icon_Debuff_%s"),      # debuff status A*
    (re.compile(r"^SCR_HUNT_S\d+_\d+$"), "SC_Icon_Buff_13"),           # 猎印 (8 槽 × 4 级)
    (re.compile(r"^SCR_AURA_18_\d+$"), "SC_Icon_Buff_18"),             # 生机共鸣光环
    (re.compile(r"^SCR_RESONANCE_\d+$"), "SC_Icon_Buff_18"),           # 共鸣 (队友身上)
]

# Buff passives are wired even when IsHidden: root asked for "全部变体" and a
# hidden passive has no display cost.
BUFF_ALWAYS = re.compile(r"^SCR_PB_\d{2}(?:_|$)")

# --- entries that must not be guessed --------------------------------------
# --- entries that must not be guessed (currently empty, see 2026-12-03 ruling) --
# #17 passive / #20 status now follow the art spec (Debuff_17 / Debuff_20); the
# #17 dedicated action keeps DB17_Action.  Anything undecidable goes here and is
# only printed by the dry run.
CONFLICTS = {}
UNRESOLVED = {}
RUNTIME_ONLY = {
    "SCR_CHAOS_C_STATIC": "规格 §6：状态 C 运行时复制抽到的法术图标，不需要固定图标",
}

# 4 个「奖励液体」技能复用物品图标（2026-12-03 用户裁定，不再单独生图）
REWARD_REUSE = [
    ("SCR_Spell_RwLiq", "SC_Icon_Item_Liquid", "熔炉灵液（深红瓶，物品 5c100002）"),
    ("SCR_Spell_RwGold", "SC_Icon_Item_ConcGold", "熔炉原液·金（物品 5c100003）"),
    ("SCR_Spell_RwPurple", "SC_Icon_Item_ConcPurple", "熔炉原液·紫（物品 5c100004）"),
    ("SCR_Spell_RwBlue", "SC_Icon_Item_ConcBlue", "熔炉原液·蓝（物品 5c100005）"),
]

# --- RootTemplates (item / container icons) --------------------------------
# 命名对齐（2026-12-03）：Item_Liquid = 熔炉灵液（深红瓶，5c100002）；
# Item_ConcGold/Purple/Blue = 熔炉原液（金/紫/蓝，5c100003/4/5）。
# 献祭容器 = DB17_Sack（root 只列了前 5 个模板，第 6 个 5c100006 是同一张表里的
# 狂饮暴食祭品袋）。
TEMPLATES = [
    ("5c100001-0000-4000-8000-000000000001", "SC_Icon_Item_Bag"),
    ("5c100002-0000-4000-8000-000000000002", "SC_Icon_Item_Liquid"),
    ("5c100003-0000-4000-8000-000000000003", "SC_Icon_Item_ConcGold"),
    ("5c100004-0000-4000-8000-000000000004", "SC_Icon_Item_ConcPurple"),
    ("5c100005-0000-4000-8000-000000000005", "SC_Icon_Item_ConcBlue"),
    ("5c100006-0000-4000-8000-000000000006", "SC_Icon_DB17_Sack"),
]

MARK_OPEN = "# >>> t301 icon table (auto-generated by t301_wire_icons.py; do not edit) >>>"
MARK_CLOSE = "# <<< t301 icon table <<<"


# --------------------------------------------------------------------------- #
# spec / icons
# --------------------------------------------------------------------------- #
def spec_icons():
    """The `SC_Icon_*.png` names listed in the art spec md."""
    with io.open(SPEC_MD, encoding="utf-8") as fh:
        text = fh.read()
    return sorted(set(re.findall(r"`(SC_Icon_[A-Za-z0-9_]+)\.png`", text)))


def table_icons():
    return [name for name, _png in P299.ICONS]


def check_tables():
    spec = set(spec_icons())
    problems, warnings = [], []
    ours = table_icons()
    if len(set(ours)) != len(ours):
        problems.append("icon_pipeline.ICONS contains duplicate names")
    only_md = sorted(spec - set(ours))
    if only_md:
        problems.append("spec md names missing from icon_pipeline.ICONS: %s" % only_md)
    only_table = sorted(set(ours) - spec)
    if only_table:
        warnings.append("规格 md 尚未收录 %d 个名字（文档待同步）: %s"
                        % (len(only_table), only_table))
    used = set(EXPLICIT.values())
    for _pat, repl in RULES:
        used.add(repl.replace("%s", "01"))
        used.add(repl.replace("%s", "20"))
    for icon in sorted(used):
        if icon not in set(ours):
            problems.append("mapping uses an icon missing from icon_pipeline.ICONS: %s" % icon)
    return problems, warnings


# --------------------------------------------------------------------------- #
# stats scan / plan
# --------------------------------------------------------------------------- #
def scan_stats():
    rows = []
    for fn in sorted(os.listdir(DATA)):
        if not fn.endswith(".txt"):
            continue
        with io.open(os.path.join(DATA, fn), encoding="utf-8") as fh:
            lines = fh.read().splitlines()
        cur, d = None, {}

        def flush():
            if cur is None:
                return
            flags = d.get("StatusPropertyFlags") or ""
            props = d.get("Properties") or ""
            rows.append(dict(
                file=fn, entry=cur, type=d.get("type"),
                old=d.get("Icon"), has_icon="Icon" in d,
                hidden=("IsHidden" in props) or ("DisablePortraitIndicator" in flags)
                       or ("ExcludeFromPortraitRendering" in flags)))

        for s in lines:
            m = re.match(r'^new entry "([^"]+)"$', s)
            if m:
                flush()
                cur, d = m.group(1), {}
                continue
            m = re.match(r'^data "([^"]+)" "([^"]*)"$', s)
            if m and cur:
                d[m.group(1)] = m.group(2)
                continue
            m = re.match(r'^type "([^"]+)"$', s)
            if m and cur:
                d["type"] = m.group(1)
        flush()
    return rows


def map_icon(row):
    name = row["entry"]
    if name in CONFLICTS:
        return "conflict", None
    if name in RUNTIME_ONLY:
        return "runtime", None
    if not row["has_icon"]:
        return "skip-noicon", None
    if row["hidden"] and not BUFF_ALWAYS.match(name):
        return "skip-hidden", None
    icon = EXPLICIT.get(name)
    if icon is None:
        for pat, repl in RULES:
            m = pat.match(name)
            if m:
                icon = repl % m.group(1) if "%s" in repl else repl
                break
    if icon is None:
        return "unresolved", None
    if row["old"] == icon:
        return "already", icon
    return "wire", icon


def plan_stats(only=None):
    rows = scan_stats()
    for r in rows:
        action, icon = map_icon(r)
        r["action"], r["new"] = action, icon
    if only:
        rows = [r for r in rows if any(r["entry"].startswith(p) for p in only)]
    return rows


def plan_templates(only=None):
    out = []
    for uid, icon in TEMPLATES:
        if only and not any(uid.startswith(p) for p in only):
            continue
        path = os.path.join(ROOTTPL, uid + ".lsf")
        cur, _node, _lsj = T298.get_icon(path) if os.path.exists(path) else (None, None, None)
        out.append(dict(uid=uid, path=path, old=cur, new=icon,
                        action="already" if cur == icon else "wire"))
    return out


# --------------------------------------------------------------------------- #
# file rewrite helpers
# --------------------------------------------------------------------------- #
def masked(text):
    return "\n".join('<ICON>' if line.startswith('data "Icon" ') else line
                     for line in text.splitlines())


def rewrite_icons(path, changes):
    """Replace the `data "Icon"` line of the given entries. Returns changed count."""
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
        if cur in changes and s.startswith('data "Icon" '):
            ending = line[len(s):]
            new = 'data "Icon" "%s"%s' % (changes[cur], ending)
            if new != line:
                hits += 1
            lines[i] = new
    new_raw = "".join(lines).encode("utf-8")
    if new_raw != raw:
        with io.open(path, "wb") as fh:
            fh.write(new_raw)
    return hits


# --------------------------------------------------------------------------- #
# t291 patch
# --------------------------------------------------------------------------- #
def icon_table_for_t291(rows):
    """Entries that live in t291-generated files and are decided by the plan."""
    table = {}
    for r in rows:
        if r["file"] in GENERATED and r["action"] in ("wire", "already"):
            table[r["entry"]] = r["new"]
    return dict(sorted(table.items()))


def build_t291_block(table):
    lines = [MARK_OPEN,
             "ICON_BY_ENTRY = {"]
    for entry, icon in table.items():
        lines.append('    "%s": "%s",' % (entry, icon))
    lines += ["}",
              "",
              "",
              "def icon_for(entry, fallback):",
              '    """Stats icon override (t301). Unlisted entries keep their default."""',
              "    if entry in ICON_BY_ENTRY:",
              "        return ICON_BY_ENTRY[entry]",
              "    return fallback",
              MARK_CLOSE,
              ""]
    return "\n".join(lines)


def patch_t291_text(src, table):
    """Return (new_src, list of applied change descriptions). Returns same src if
    everything is already in place."""
    acts = []
    block = build_t291_block(table)

    if MARK_OPEN in src:
        start = src.index(MARK_OPEN)
        end = src.index(MARK_CLOSE) + len(MARK_CLOSE) + 1
        src = src[:start] + block + src[end:]
        acts.append("refresh icon table block (%d entries)" % len(table))
    else:
        anchor = 'HIDDEN_ICON = "PassiveFeature_Tough"\n'
        if anchor not in src:
            raise SystemExit("t291 anchor not found: %r" % anchor)
        src = src.replace(anchor, anchor + "\n" + block + "\n", 1)
        acts.append("insert icon table + icon_for() (%d entries)" % len(table))

    if "val = icon_for(entry[0][1], val)" not in src:
        old = ('            for key, val in entry[1:]:\n'
               '                if key == "type":\n')
        new = ('            for key, val in entry[1:]:\n'
               '                if key == "Icon":\n'
               '                    val = icon_for(entry[0][1], val)  # t301\n'
               '                if key == "type":\n')
        if src.count(old) != 1:
            raise SystemExit("stats_text() anchor found %d times" % src.count(old))
        src = src.replace(old, new, 1)
        acts.append("stats_text(): Icon -> icon_for(entry, val)")

    if 'icon_for("SCR_Interrupt_Fate"' not in src:
        old = "        'data \"Icon\" \"PassiveFeature_Lucky_RollAdditionalDie\"',\n"
        new = ('        \'data "Icon" "%s"\' % icon_for("SCR_Interrupt_Fate",'
               ' "PassiveFeature_Lucky_RollAdditionalDie"),\n')
        if src.count(old) != 1:
            raise SystemExit("fate interrupt Icon line found %d times" % src.count(old))
        src = src.replace(old, new, 1)
        acts.append("SC_Interrupts.txt: fate interrupt Icon -> icon_for(...)")
    return src, acts


def patch_t291(table, dry_run):
    with io.open(T291, encoding="utf-8") as fh:
        src = fh.read()
    new_src, acts = patch_t291_text(src, table)
    if new_src == src:
        return "already patched (%d entries in table)" % len(table)
    if dry_run:
        return "would patch: " + "; ".join(acts)
    os.makedirs(BACKUP, exist_ok=True)
    bak = os.path.join(BACKUP, "gen_stats.py.bak")
    if not os.path.exists(bak):
        shutil.copy2(T291, bak)
    tmp = os.path.join(WORK, "gen_stats_patched.py")
    os.makedirs(WORK, exist_ok=True)
    with io.open(tmp, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(new_src)
    r = subprocess.run([sys.executable, "-m", "py_compile", tmp],
                       capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit("patched gen_stats.py does not compile:\n%s\n%s" % (r.stdout, r.stderr))
    with io.open(T291, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(new_src)
    return "patched: " + "; ".join(acts)


def run_t291():
    r = subprocess.run([sys.executable, os.path.join(HERE, "gen_stats.py")],
                       capture_output=True, text=True, cwd=HERE)
    if r.returncode != 0:
        raise SystemExit("gen_stats.py failed:\n%s\n%s" % (r.stdout, r.stderr))
    return [ln for ln in r.stdout.splitlines() if ln.strip()]


# --------------------------------------------------------------------------- #
# apply + verify
# --------------------------------------------------------------------------- #
def snapshot():
    snap = {}
    for fn in sorted(os.listdir(DATA)):
        if fn.endswith(".txt"):
            with io.open(os.path.join(DATA, fn), "rb") as fh:
                snap[fn] = fh.read()
    return snap


def apply(rows, tmpl, only, dry_run):
    generated = sorted({r["file"] for r in rows if r["file"] in GENERATED})
    handwritten = sorted({r["file"] for r in rows
                          if r["file"] not in GENERATED and r["action"] == "wire"})
    snap = snapshot()

    print("\n-- t291 (generated stats) --")
    # t291 always regenerates whole files, so its table must be the FULL plan even
    # when --only is used, otherwise the unselected entries would fall back to
    # their placeholder icon.
    table_rows = plan_stats(None) if only else rows
    table = icon_table_for_t291(table_rows)
    if generated:
        if only:
            print("   note: t291 整表重建（%d 条），不受 --only 限制" % len(table))
        print("   " + patch_t291(table, dry_run))
        if not dry_run:
            print("   note: t291 同时重写 Perms.lua 与 Localization/*/english.xml（内容不变）")
            for line in run_t291():
                print("   t291:", line)
    else:
        print("   skipped (no generated-file entry in this selection)")

    print("\n-- hand-written stats --")
    total = 0
    for fn in handwritten:
        changes = {r["entry"]: r["new"] for r in rows
                   if r["file"] == fn and r["action"] == "wire"}
        n = len(changes)
        if not dry_run:
            n = rewrite_icons(os.path.join(DATA, fn), changes)
        total += n
        print("   %-22s %2d icon line(s)%s" % (fn, n, "" if dry_run else " rewritten"))
    if not handwritten:
        print("   none")

    print("\n-- RootTemplates --")
    for t in tmpl:
        if t["action"] == "already":
            print("   %s  keep %s" % (t["uid"][:8], t["new"]))
            continue
        if dry_run:
            print("   %s  %s -> %s (would call tpl_icon --set)"
                  % (t["uid"][:8], t["old"], t["new"]))
        else:
            got = T298.set_icon(t["path"], t["new"])
            print("   %s  -> %s" % (t["uid"][:8], got))

    if dry_run:
        return snap

    # ---- verify ----
    problems = []
    after = scan_stats()
    by_entry = {r["entry"]: r for r in after}
    for r in rows:
        if r["action"] != "wire":
            continue
        now = by_entry.get(r["entry"])
        if now is None or now["old"] != r["new"]:
            problems.append("%s: icon is %r, expected %r"
                            % (r["entry"], None if now is None else now["old"], r["new"]))
    for t in tmpl:
        got, _n, _l = T298.get_icon(t["path"])
        if got != t["new"]:
            problems.append("%s: template icon %r != %r" % (t["uid"], got, t["new"]))
    for fn in sorted(snap):
        with io.open(os.path.join(DATA, fn), "rb") as fh:
            now = fh.read()
        if now == snap[fn]:
            continue
        if masked(snap[fn].decode("utf-8")) != masked(now.decode("utf-8")):
            problems.append("%s: non-Icon lines changed" % fn)
    if problems:
        for p in problems:
            print("  FAIL", p)
        raise SystemExit("%d verification problem(s)" % len(problems))
    print("\nverify: icons == mapping, no non-Icon line changed, templates OK")


# --------------------------------------------------------------------------- #
# report
# --------------------------------------------------------------------------- #
def report(rows, tmpl, only, dry_run):
    counts = {}
    for r in rows:
        counts[r["action"]] = counts.get(r["action"], 0) + 1
    print("\n== stats entries ==")
    print("   scanned %d entries%s" % (len(scan_stats()),
                                       " (filtered: %s)" % ",".join(only) if only else ""))
    print("   -> wire %d | already correct %d | hidden (skip) %d | no Icon line (skip) %d"
          % (counts.get("wire", 0), counts.get("already", 0),
             counts.get("skip-hidden", 0), counts.get("skip-noicon", 0)))
    print("   -> unresolved %d | conflict %d | runtime-only %d"
          % (counts.get("unresolved", 0), counts.get("conflict", 0),
             counts.get("runtime", 0)))
    hidden_wired = sum(1 for r in rows
                       if r["action"] in ("wire", "already") and r["hidden"])
    print("   隐藏变体已接 %d 条（IsHidden，不显示）" % hidden_wired)
    per_file = {}
    for r in rows:
        if r["action"] == "wire":
            per_file[r["file"]] = per_file.get(r["file"], 0) + 1
    if per_file:
        print("   wire per file: " + ", ".join("%s=%d" % (k, v)
                                               for k, v in sorted(per_file.items())))

    wires = [r for r in rows if r["action"] == "wire"]
    if wires:
        print("\n== diff samples (first 12 of %d) ==" % len(wires))
        for r in wires[:12]:
            print("   %-22s %-34s %s -> %s" % (r["file"], r["entry"], r["old"], r["new"]))

    if tmpl:
        print("\n== RootTemplates ==")
        for t in tmpl:
            print("   %s %-10s %-34s -> %s"
                  % (t["uid"][:8], "keep" if t["action"] == "already" else "wire",
                     t["old"], t["new"]))

    current = {r["entry"]: r for r in scan_stats()}
    print("\n== 奖励液体技能 -> 复用物品图标（不生图）==")
    for entry, icon, note in REWARD_REUSE:
        row = current.get(entry)
        old = row["old"] if row else "?"
        print("   %-20s %-30s -> %-24s %s" % (entry, old, icon, note))

    notes = []
    for r in rows:
        if r["action"] == "conflict":
            c = CONFLICTS[r["entry"]]
            notes.append("CONFLICT   %-34s %s\n           候选 %s；%s"
                         % (r["entry"], r["file"], " / ".join(c["candidates"]), c["note"]))
        elif r["action"] == "unresolved":
            c = UNRESOLVED.get(r["entry"], dict(candidates=[], note=""))
            notes.append("UNRESOLVED %-34s %s\n           候选 %s；%s"
                         % (r["entry"], r["file"], " / ".join(c["candidates"]), c["note"]))
        elif r["action"] == "runtime":
            notes.append("RUNTIME    %-34s %s\n           %s"
                         % (r["entry"], r["file"], RUNTIME_ONLY[r["entry"]]))
    if notes:
        print("\n== 待确认（不会自动接线）==")
        for n in notes:
            print("   " + n)

    print("\n== 真图到位后的执行顺序 ==")
    print("   1) python tools/icon_pipeline.py                "
          "# 图集/UV/TextureBank/path DDS")
    print("   2) python tools/wire_icons.py --apply            "
          "# 内部会改 gen_stats.py 源码并运行它")
    print("   3) python tools/build_pak.py                     # 打包")


def main(argv):
    only = None
    for i, a in enumerate(argv[1:]):
        if a == "--only":
            if i + 2 >= len(argv):
                raise SystemExit("--only needs a prefix list")
            only = argv[i + 2].split(",")
    dry = "--apply" not in argv[1:]
    only = [p.strip() for p in only] if only else None

    problems, warnings = check_tables()
    if problems:
        for p in problems:
            print("TABLE ERROR:", p)
        raise SystemExit(1)

    spec = spec_icons()
    print("t301_wire_icons  (%s)" % ("DRY RUN — 不落盘" if dry else "APPLY"))
    print("spec md: %d icons | ICONS table: %d icons"
          % (len(spec), len(table_icons())))
    for w in warnings:
        print("WARNING:", w)

    rows = plan_stats(only)
    tmpl = plan_templates(only)
    report(rows, tmpl, only, dry)

    snap = apply(rows, tmpl, only, dry)
    if dry:
        print("\nDRY RUN: stats/RootTemplates/gen_stats.py 未改动。加 --apply 执行。")
    else:
        # idempotency proof: re-plan must contain no 'wire'
        rows2 = plan_stats(only)
        left = [r["entry"] for r in rows2 if r["action"] == "wire"]
        print("idempotent: remaining wire entries = %d" % len(left))
        if left:
            raise SystemExit("not idempotent: %s" % left[:10])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
