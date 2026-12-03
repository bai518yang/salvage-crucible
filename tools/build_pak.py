"""Build the SalvageCrucible pak (stable file name — overwrite in place).

    python tools/build_pak.py

Source tree:  Mods/ + Public/ at the repository root (paths.OUT, packed as-is)
Output:       dist/SalvageCrucible.pak
              dist/SalvageCrucible_安装说明.txt

Validation: XML/JSON parse, Lua 5.4 syntax (lua_parse), stats file line format.
The .pak is read back entry by entry and compared with the source bytes.
"""
import hashlib
import json
import os
import re
import sys
import xml.etree.ElementTree as ET

BASE = os.path.dirname(os.path.abspath(__file__))
if BASE not in sys.path:
    sys.path.insert(0, BASE)

import paths                                     # noqa: E402
from pack_lspk import build_pak                  # noqa: E402
from lspk import PakFile                         # noqa: E402
from lua_parse import check as lua_check         # noqa: E402

SRC = paths.OUT
#: only these top-level trees go into the .pak
TREES = ('Mods', 'Public')
DIST = paths.DIST
OUT = os.path.join(DIST, 'SalvageCrucible.pak')
README = os.path.join(DIST, 'SalvageCrucible_安装说明.txt')

README_TEXT = """余烬熔炉（Salvage Crucible）P2a-1.0.0 — 正式版 安装/使用说明

【依赖（必读）】
- 必需：BG3 Script Extender（BG3SE）v33 或更新（游戏需 Patch 8）。本 mod 的逻辑全部由 SE 脚本驱动，
  没有 SE 时技能/献祭/抽卡都不会工作。
- 可选：Mod Configuration Menu（MCM）。只在「余烬熔炉 → 消耗品子池」里用；未装 MCM 时开关默认关、不报错。
- 可选内容 mod（不是依赖）：Mystra / 5E EXPANSION 只有在装了对应 mod 且 MCM 开关打开时，其消耗品才会进池。
- 不依赖任何其它 mod；不需要额外的前置补丁。

【安装】关游戏 → 把 SalvageCrucible.pak 放进 Mods 目录 → 启动器启用 → 读档等 5-10 秒。
  Mods 目录：%LOCALAPPDATA%\\Larian Studios\\Baldur's Gate 3\\Mods

【本版内容】
- 20 项永久增益（金色 3 / 紫色 7 / 蓝色 10）+ 灵液临时增益。
- 19 条大失败 debuff + #20 熔炉怨念；致命升级（3 抽全大失败 → 战斗类 debuff 延长到 10 回合）。
- 熔炉行囊 / 献祭 / 估值 / 3 抽 / 奖励技能 / 原液升级 / 长休刷新 全链路。
- 物品保护（橙框、不可卖/被偷/投掷、行囊回收绑定）。
- 多人模式：每个玩家自建角色各一个行囊 + 独立次数与奖励。
- 50 张自定义图标（图集 + tooltip + 手柄 UI 三套尺寸）。

【使用】
1. 把物品放进「熔炉行囊」，使用「熔炉献祭」转换（营地内、战斗外，每长休 2 次）。
2. 用奖励技能领取灵液 / 原液 / 材料 / 消耗品。
3. 使用原液提升永久增益（同档随机 +1 级），灵液给临时增益。
4. 长休补充献祭次数、刷新效果。

【日志】%LOCALAPPDATA%/Larian Studios/Baldur's Gate 3/Script Extender/SalvageCrucible/p1_log.txt
"""

_STATS_LINE = re.compile(
    r'^(new entry "[^"]+"|type "[^"]+"|using "[^"]+"|data "[^"]+" "[^"]*")$')


def collect_files():
    """Every file of the two shipping trees, keyed by its in-pak virtual path."""
    files = {}
    for tree in TREES:
        base = os.path.join(SRC, tree)
        if not os.path.isdir(base):
            raise SystemExit('missing source tree: %s' % paths.rel(base))
        for root, _dirs, names in os.walk(base):
            for name in sorted(names):
                full = os.path.join(root, name)
                rel = os.path.relpath(full, SRC).replace(os.sep, '/')
                with open(full, 'rb') as fh:
                    files[rel] = fh.read()
    return files


def validate_stats(path, text):
    """stats 文件格式极严格：不能有注释行。"""
    problems = []
    for i, line in enumerate(text.splitlines(), 1):
        s = line.strip()
        if not s:
            continue
        if s.startswith("--") or s.startswith("//") or s.startswith("#"):
            problems.append('%s:%d: comment lines are not allowed in stats files' % (path, i))
        elif not _STATS_LINE.match(s):
            problems.append('%s:%d: unexpected line %r' % (path, i, s[:60]))
    return problems


def validate_sources(files):
    problems = []
    for path in sorted(files):
        data = files[path]
        low = path.lower()
        try:
            if low.endswith('.xml') or low.endswith('.lsx'):
                ET.fromstring(data)
            elif low.endswith('.json'):
                json.loads(data.decode('utf-8'))
            elif low.endswith('.lua'):
                problems.extend('%s: %s' % (path, i)
                                for i in lua_check(path, data.decode('utf-8')))
            if '/Stats/Generated/' in path:
                problems.extend(validate_stats(path, data.decode('utf-8')))
        except Exception as exc:  # noqa: BLE001
            problems.append('%s: %s' % (path, exc))
    if problems:
        raise SystemExit('source validation failed:\n  ' + '\n  '.join(problems))
    print('source validation OK (%d files)' % len(files))


def verify_pak(files):
    with PakFile(OUT) as pak:
        print('pak: version=%d flags=%d priority=%d parts=%d entries=%d' % (
            pak.version, pak.flags, pak.priority, pak.num_parts, len(pak.files)))
        names = set()
        for entry in pak.files:
            names.add(entry['name'])
            raw = pak.read_entry(entry)
            expected = files.get(entry['name'])
            if expected is None:
                raise SystemExit('unexpected entry in pak: %s' % entry['name'])
            if raw != expected:
                raise SystemExit('roundtrip mismatch: %s' % entry['name'])
        missing = set(files) - names
        if missing:
            raise SystemExit('missing entries: %s' % sorted(missing))
    print('pak roundtrip OK')


def main():
    files = collect_files()
    print('collected %d files from %s/' % (len(files), paths.rel(SRC)))
    for name in sorted(files):
        print('  %-95s %6d bytes' % (name, len(files[name])))
    validate_sources(files)
    os.makedirs(DIST, exist_ok=True)
    build_pak(files, OUT, priority=0)
    print('built: %s (%d bytes)' % (paths.rel(OUT), os.path.getsize(OUT)))
    print('entries in pak: %d' % len(files))
    verify_pak(files)
    with open(OUT, 'rb') as fh:
        data = fh.read()
    print('sha256: %s' % hashlib.sha256(data).hexdigest())
    with open(README, 'w', encoding='utf-8') as fh:
        fh.write(README_TEXT)
    print('wrote: %s' % paths.rel(README))


if __name__ == '__main__':
    main()
