# 余烬熔炉 · Salvage Crucible

**Salvage Crucible** 是一个《博德之门 3》玩法 mod：把物品丢进「熔炉行囊」，用「熔炉献祭」按价值换成 **3 次抽取**，
换取材料、消耗品、灵液与三档原液；原液开出 **20 项永久增益**，而大失败会招来 **19 条诅咒**——
三次抽取全部失败，还会触发**致命升级**。

> A BG3 loot-salvage and gamble mod: sacrifice gear into a crucible, roll three draws,
> and live with whatever blessings — or curses — come out.

![图标总览 / icon overview](docs/images/icons-overview.png)

## 特性

- **献祭 → 抽取**：行囊放入物品 → 献祭（营地内、战斗外，每长休 2 次）→ 按价值估值 → 3 次抽取 → 奖励技能领取。
- **20 项永久增益**（金色 3 / 紫色 7 / 蓝色 10）：原液三档对应三个池，同档随机 +1 级；长休刷新。
- **灵液临时增益**：附赠动作使用，随机获得 1 项临时效果。
- **19 条大失败诅咒** + 「熔炉怨念」层数：A 显示在角色面板「重要特性」，A\* 在战斗中挂在头像下；
  隐藏载体用原生 `DealDamage` 结算，战斗记录能看到伤害类型。
- **致命升级**（设计 §6.5）：一次转换 3 抽全大失败时，把战斗类诅咒的 A\* 延长到 10 回合（60 秒），长休清除。
- **物品保护**：行囊 / 原液橙框（`StoryItem`），不可出售、不可被偷、不可投掷；行囊丢地上或丢进营地箱会自动回到主人背包。
- **多人模式**：每个玩家自建角色各自一个行囊 + 独立献祭次数与奖励；同伴 / 雇佣兵不发。
- **可选 MCM 面板**：「余烬熔炉 → 消耗品子池」两个开关，把 Mystra / 5E EXPANSION 的消耗品并入抽取池。
- **50 张自定义图标**：1024² 图集（64px 图标）+ 380×380 tooltip + 144×144 手柄 UI，三套尺寸齐全。
- 全部数值与流程由设计稿 `docs/design_v3.2.md` 定义（冻结稿）。

## 依赖（重要）

| 依赖 | 是否必需 | 说明 |
|---|---|---|
| **BG3 Script Extender（BG3SE）** v33+ | **必需** | 全部逻辑在 Lua 里跑。没有 SE，技能不会出现、献祭/抽卡都不工作。**本仓库不打包 SE**，请自行安装（PC）。 |
| 游戏本体 **Patch 8** | 必需 | 以 Patch 8 为目标版本。 |
| **Mod Configuration Menu（MCM）** | 可选 | 只在「消耗品子池」两个开关上用。未安装时开关默认关，加载不报错。 |
| Mystra / 5E EXPANSION | 可选**内容** mod，不是依赖 | 装了且 MCM 开关打开，其消耗品才会进池；没装则自动跳过。 |

- **PC only**：依赖 BG3SE，**不可能**支持 PS5 / Xbox；请勿在主机上订阅。
- 官方 mod.io 管线不支持 SE 脚本 mod，所以本 mod 需要在游戏外手工安装（见下）。

## 安装

1. 安装 [BG3 Script Extender](https://github.com/Norbyte/bg3se)（放进游戏 `bin` 目录，启动一次确认日志生成）。
2. 把发布页的 `SalvageCrucible.pak` 放进
   `%LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\Mods\`。
3. 用 BG3 Mod Manager 或官方 Mod 管理器启用该 mod（同一个 pak 只能存在一份）。
4. 读档进入游戏，等 5–10 秒：角色会拿到「熔炉行囊」和「熔炉献祭」技能。
5. 日志：`%LOCALAPPDATA%\Larian Studios\Baldur's Gate 3\Script Extender\SalvageCrucible\p1_log.txt`

## 从源码构建

```
python tools/gen_stats.py          # Stats + Localization + Perms.lua
python tools/icon_pipeline.py      # 图集 + TextureBank + 100 张路径 DDS
python tools/build_pak.py          # dist/SalvageCrucible.pak（含回读校验）
```

只依赖 Python 3.8+ 与 Pillow；LSLib 仅 `.lsf` 相关步骤需要（缺失会自动跳过，仓库里已提交权威 `_merged.lsf`）。
详细说明、可重复性、换/加图标的流程见 **[docs/BUILDING.md](docs/BUILDING.md)**。

## 仓库结构

```
Mods/SalvageCrucible/    mod 清单、MCM 面板、Lua 脚本、本地化
Public/SalvageCrucible/  Stats / RootTemplates / GUI / 图集 / TextureBank / 动作资源
Public/Game/GUI/Assets/  380×380 tooltip 图标 + 144×144 手柄图标
tools/                   生成与打包脚本（无绝对路径，可直接重建）
art/icons/               50 张源 PNG（512+，RGBA 透明底）
docs/                    设计稿、技术备忘、图标规格、构建说明
```

## 文档

| 文档 | 内容 |
|---|---|
| [docs/design_v3.2.md](docs/design_v3.2.md) | 玩法设计稿（冻结，唯一权威） |
| [docs/tech_notes.md](docs/tech_notes.md) | BG3 技术结论与踩坑（事件、状态、图标管线等） |
| [docs/icon_spec.md](docs/icon_spec.md) | 50 张图标的规格与生图提示词 |
| [docs/BUILDING.md](docs/BUILDING.md) | 构建、可重复性、换图标 / 加图标 |

## 已知限制

- 需要 BG3SE（PC）；主机不可用。
- 以 Patch 8 为目标；游戏大版本更新后可能需要适配。
- 中途从存档移除 mod 会留下无效增益/状态，建议开新档或回退到安装前存档。
- 「熔炉怨念」的层数与大失败率相关；多人模式下每次转换由操作者结算。

## 致谢

- **Norbyte** — [BG3 Script Extender](https://github.com/Norbyte/bg3se) 与 [LSLib](https://github.com/Norbyte/lslib)，没有它们这个 mod 不存在。
- **Larian Studios** — 《博德之门 3》与官方 mod 工具链。
- 图标由作者使用 AI 生图（Seedream）+ 手工筛选 / 后处理完成。

## License

代码、图标与文档以 **MIT** 发布，见 [LICENSE](LICENSE)。游戏本体与相关商标归 Larian Studios；
本仓库不包含任何《博德之门 3》原始素材，也不再分发 BG3SE / LSLib 二进制。
