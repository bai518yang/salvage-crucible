# 构建与维护（BUILDING）

本仓库是一个可直接构建的 BG3 mod 工程：`Mods/` + `Public/` 是发货树，`tools/` 是生成与打包工具。
所有路径都从仓库根推导（`tools/paths.py`），**没有**任何机器相关的绝对路径，换一台机器 / 换一个目录都能直接构建。

---

## 1. 目录结构

```
salvage-crucible/
├─ Mods/SalvageCrucible/            发行树：meta.lsx / MCM_blueprint.json / ScriptExtender/ / Localization/
├─ Public/SalvageCrucible/          发行树：Stats / RootTemplates / GUI / Assets/Textures/Icons /
│                                           Content/UI/[PAK]_UI / ActionResourceDefinitions
├─ Public/Game/GUI/Assets/          发行树：Tooltips/Icons（380×380）与 ControllerUIIcons/skills_png（144×144）
├─ tools/
│  ├─ paths.py                      唯一的路径入口（ROOT / OUT / DIST / DATA / ART / WORK）
│  ├─ build_pak.py                  入口：校验源码 + 打包 + 回读
│  ├─ gen_stats.py                  Stats（SC_Perm/Aura/Hunter/Resonance/Chaos）+ Perms.lua + Localization
│  ├─ icon_pipeline.py              图集 SC_Icons.dds + Icons_Skills.lsx + TextureBank + 100 张路径 DDS
│  ├─ wire_icons.py                 把 SC_Icon_* 接到 stats / RootTemplates（默认 dry-run）
│  ├─ gen_spell_dice.py             一次性：从原版 pak 生成 SpellDice.lua + SC_ArcaneHit.txt
│  ├─ gen_gluttony_tpl.py           一次性：重建 #17 祭品袋 RootTemplate
│  ├─ gen_alchemy_pool.py           一次性（幂等）：从 bg3loc/_tmp_items.tsv 重建 Pools.lua 的 alchemy 段
│  ├─ item_protection.py            一次性：给 6 个 RootTemplate 写物品保护字段
│  ├─ tpl_icon.py                   读写单个 RootTemplate 的 Icon（lsf ↔ lsj）
│  ├─ dds.py                        PNG → BC3/DXT5 DDS 编码器
│  ├─ dds_header.py                 DDS 头校验（可选工具）
│  ├─ lspk.py / pack_lspk.py        LSPK v18 读写
│  ├─ lua_parse.py                  Lua 5.4 语法检查（打包前校验，不执行）
│  └─ data/
│     ├─ loca_base.tsv              手工维护的本地化基础表（gen_stats.py 读）
│     └─ texturebank_template.lsf   TextureBank 的字段模板（取自原版 Shared [PAK]_UI）
├─ art/icons/                       50 张 512×512 源 PNG（只读素材）
├─ docs/                            design_v3.2.md / tech_notes.md / icon_spec.md / BUILDING.md
├─ .gitignore / .gitattributes
└─ dist/                            构建产物（不入库：pak + 安装说明）
```

`dist/` 与 `dist/.work/`（临时中转）都是生成物，已在 `.gitignore` 里。

---

## 2. 依赖

| 依赖 | 是否必需 | 说明 |
|---|---|---|
| Python 3.8+ | 必需 | 只用标准库 |
| Pillow | 必需 | `icon_pipeline.py` 缩放 PNG；`dds.py` 用于回读校验 |
| LSLib（`bg3loc.exe`） | 可选 | 只有 `.lsf` 相关步骤需要：TextureBank 的 `_merged.lsf`、RootTemplate 图标、`item_protection.py` |
| 游戏本体 | 可选 | 只有一次性生成器需要（`gen_spell_dice.py`），以及图集头的原版参照断言 |
| BG3 Script Extender | 运行期依赖 | 不是构建依赖，但 mod 装进游戏必须有 BG3SE |

安装 Pillow：

```
python -m pip install Pillow
```

**LSLib 不随仓库分发**（第三方二进制）。`tools/paths.py` 按以下顺序查找：

1. `--lsllib <文件或目录>`
2. 环境变量 `SC_BG3LOC`
3. `tools/bin/bg3loc.exe`（自己放，`bin/` 已被忽略）

找不到时：`icon_pipeline.py` 会明确提示并**跳过** `.lsf` 生成，其余产物照常产出，`build_pak.py` 不受影响
（打包用的是仓库里已提交的 `_merged.lsf`）。

---

## 3. 三条命令（在仓库根执行）

```
python tools/gen_stats.py          # 1) Stats + Localization + Perms.lua
python tools/icon_pipeline.py      # 2) 图集 + TextureBank + 100 张路径 DDS
python tools/build_pak.py          # 3) dist/SalvageCrucible.pak（含回读校验）
```

产物：`dist/SalvageCrucible.pak`（191 个条目）与 `dist/SalvageCrucible_安装说明.txt`。

`build_pak.py` 只打包 `Mods/` 与 `Public/` 两棵树，并在写盘后逐条目回读、与源文件逐字节比对；
任何 XML/JSON 解析失败、Lua 语法错误、stats 行格式错误都会让构建失败。

可选开关：

```
python tools/icon_pipeline.py --dry-run      # 只打印计划
python tools/icon_pipeline.py --prune        # 删除没有源 PNG 的旧路径 DDS
python tools/icon_pipeline.py --icons-dir <PNG 目录>
python tools/icon_pipeline.py --write-lsf    # 强制重写 _merged.lsf（见 §6）
```

---

## 4. 各工具职责

- **gen_stats.py** — 生成 `SC_Perm.txt / SC_Aura.txt / SC_Hunter.txt / SC_Resonance.txt / SC_Chaos.txt`、
  `ScriptExtender/Lua/Shared/Data/Perms.lua`，以及两份 `Localization/*/english.xml`（`tools/data/loca_base.tsv` + 本次生成的条目）。
  文件里带 `# >>> t301 icon table ... >>>` 标记的段是 `wire_icons.py` 写入的图标映射表，**不要手改**，
  否则下次 `wire_icons.py --apply` 会覆盖。
- **icon_pipeline.py** — 1024×1024 图集（16×16 格、64px/格、BC3/DXT5、完整 mip 链）、
  `Icons_Skills.lsx`（UV + 图集 UUID）、`_merged.lsx` / `_merged.lsf`（TextureBank，把 UUID 绑定到 DDS）、
  50 张 380×380 tooltip + 50 张 144×144 手柄图标。跑完自带 277 条断言校验（DDS 头、UV 公式、TextureBank 字段、Pillow 回读）。
- **build_pak.py** — 校验 → 打包（LSPK v18）→ 回读 → 打印 SHA256。
- **wire_icons.py** — 默认 dry-run；`--apply` 把图标名写进 stats 与 RootTemplates，改动只允许落在 `data "Icon"` 行。
- **gen_alchemy_pool.py** — 可重复跑：读 `bg3loc/_tmp_items.tsv`（`--items` / `$SC_ITEMS_TSV` 可覆盖），按 stat 排序重建 `Pools.lua` 的 `alchemy` 段；`--check` 只校验不写盘（两处 marker 注释之间是生成区，不要手改）。

一次性生成器（`gen_spell_dice.py` / `gen_gluttony_tpl.py` / `item_protection.py`）产出已经提交在仓库里，
平时重建**不需要**运行；它们需要原版游戏数据或 LSLib，且只在对应内容要改时才用。

---

## 5. 换图标（同一张图，改画面）

1. 用同名 PNG 覆盖 `art/icons/SC_Icon_XXX.png`（512×512、RGBA、透明背景）。
2. `python tools/icon_pipeline.py`
3. `python tools/build_pak.py`

文件名不变就不需要改任何代码：`icon_pipeline.py` 的 `ICONS` 表按文件名索引，UV 单元格按表内顺序分配。

## 6. 加新图标（新增一张）

1. 把 `SC_Icon_NewName.png` 放进 `art/icons/`（512×512 RGBA）。
2. 在 `tools/icon_pipeline.py` 的 `ICONS` 表末尾加一行 `("SC_Icon_NewName", "SC_Icon_NewName.png")`。
   表最多 256 项（16×16）。
3. 在 `tools/wire_icons.py` 里给它找归属：具体条目加进 `EXPLICIT`，成批的加一条 `RULES` 规则。
4. 依次执行：

```
python tools/icon_pipeline.py          # 新图标进图集 + 生成两套路径 DDS
python tools/wire_icons.py             # 先看 dry-run 计划（是否有 UNRESOLVED）
python tools/wire_icons.py --apply     # 真正接线（会重跑 gen_stats.py）
python tools/build_pak.py
```

`wire_icons.py` 只改 `data "Icon"` 行，并会验证"非 Icon 行一个字节都没变"，重复运行是幂等的。

> 新增图标后 `icon_pipeline.py --write-lsf` 通常不需要：TextureBank 的 UUID 与图集文件名没变，
> 只有 DDS 内容变了。

---

## 7. 环境变量

| 变量 | 作用 |
|---|---|
| `SC_BG3LOC` | `bg3loc.exe` 或其所在目录（LSLib） |
| `SC_GAME_DATA_DIR` | BG3 的 `Data` 目录（含 `Shared.pak` / `Icons.pak`），只有一次性生成器与原版参照断言用 |
| `SC_REF_ICONS_DIR` | 可选：第三方图标参照目录（`Tooltips/Icons` + `ControllerUIIcons/skills_png`），用于 DDS 头"与参照逐字节一致"的断言 |
| `SC_SHARED_LSJ` | 可选：`gen_gluttony_tpl.py` 输入的原版 RootTemplate LSJ dump |

环境变量只影响可选校验与一次性生成器；三条主命令在**不设置任何环境变量**时也能跑通（LSLib 缺失时跳过 `.lsf`）。

---

## 8. 可重复性与字节一致性

- `gen_stats.py` 完全确定性：同样的输入，输出与仓库里提交的 Stats / Localization 逐字节一致。
- `icon_pipeline.py` 的 DDS 输出确定性：图集、UV 列表、100 张路径 DDS 都能逐字节复现。
- **`_merged.lsf` 例外**：LSLib 的 `lsj2lsf` 不可复现——同一份输入连续跑三次会得到三个不同的 SHA256
  （JSON 语义完全一致，二进制布局不同）。因此：
  - 仓库里提交的 `_merged.lsf` 是**权威副本**，默认不会被覆盖；
  - 流水线会把它读回来（`lsf2lsj`）并与将要生成的 TextureBank 做 JSON 比较，一致就保留原文件；
  - 只有 `--write-lsf` 才会重写，且重写后按语义（而非哈希）校验。
- 由此，`python tools/icon_pipeline.py` 之后 `Public/` + `Mods/` 下 191 个文件与发布版本逐字节相同，
  `build_pak.py` 产出的 `SalvageCrucible.pak` 也与发布包同哈希。
- 工具改名了，但生成器写进**文件内容**的历史阶段名（`t291_gen_perms.py` 生成声明、`# >>> t301 icon table ... >>>`
  标记）保持原样：它们是发布文件字节的一部分，也是 `wire_icons.py` 的匹配锚点，改动会破坏一致性。

自查命令（PowerShell）：

```powershell
Get-ChildItem dist\SalvageCrucible.pak | Get-FileHash -Algorithm SHA256
```

---

## 9. 常见问题

**`ModuleNotFoundError: No module named 'PIL'`**
装 Pillow：`python -m pip install Pillow`。注意 Windows 商店版的 `python` 是个占位器，用 `py` 或真实解释器路径。

**`no source png found in art/icons`**
`art/icons/` 必须有 `SC_Icon_*.png`；或 `--icons-dir <目录>` 指定别处。

**`SKIPPED: LSLib (bg3loc.exe) not found`**
正常。`.lsx` 与所有 DDS 已生成，`build_pak.py` 直接用仓库里的 `_merged.lsf`。
要重建 `.lsf` 时设置 `SC_BG3LOC` 或放到 `tools/bin/`。

**`_merged.lsf is out of date with the TextureBank ...`**
图集 UUID / 文件名 / 字段真的变了，需要 `--write-lsf` 重写（并接受二进制不可复现）。

**`source validation failed: ... unexpected line`**
stats 文件不允许注释行，只允许 `new entry "..."` / `type "..."` / `using "..."` / `data "..." "..."`。

**改了 stats 又直接打包**
如果改的是 `gen_stats.py` 生成的 5 个文件之一，先改 `gen_stats.py` 再跑它；手改 `SC_Perm.txt` 会在下次生成时被覆盖。
