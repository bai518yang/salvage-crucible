# 余烬熔炉 · 图标制作规格与生图提示词

> 生成时间：2026-12-03；当前构建 P2a-0.229.0（图标管线已实测通过；50 张已出图并接线）。
> 用途：把 50 个可见图标（20 永久 buff + 20 debuff + #17 动作/容器 + 5 物品 + 3 奖励技能）从原版占位替换为正式图标。
> 你负责生图，我负责转 DDS、接 stats、打包。

## 一、交付规格（重要）

| 项 | 要求 |
|---|---|
| 源文件格式 | **PNG，512×512**（我会缩到 64×64） |
| 背景 | **透明**（RGBA，不能有白底/黑底） |
| 构图 | 正方形、主体居中、四周留 ≥24px 安全边（避免 64px 下裁切） |
| 文字 | **不要任何文字/字母/数字/水印** |
| 数量 | **50 张**（第一批 42 张见第三节；第二批 8 张见第六节） |
| 命名 | 按清单的「文件名」列，例如 `SC_Icon_Buff_01.png`、`SC_Icon_Debuff_20.png`、`SC_Icon_DB17_Action.png` |
| 交付位置 | `art/icons/`（仓库内，全部 PNG 平铺放进去） |

我会统一处理：512→64 缩放、转 **DDS（BC3/DXT5，带 mipmap）**、放入 `Public/SalvageCrucible/Assets/Textures/Icons/`、改 stats 的 `Icon` 字段、打包。

> 缺图不会报错：没交的 PNG 会被跳过（该图标继续用原版占位），所以可以分批交。

## 二、统一风格提示词

**参考原版**：BG3 原版状态图标（`Status_Burning` / `Status_Bleeding` / `Status_Charmed` 这类）是
**单个朴素符号、没有装饰外框、没有圆形底、低细节、哑光 2–3 色**，透明背景，缩到 64px 仍一眼能认。

**正向（每条都加在主体描述后面）：**

```
{主体描述}, dark fantasy concept art, grim medieval occult mood, low-key chiaroscuro lighting,
desaturated muted palette with a single ember-crimson or tarnished-gold accent,
matte painterly texture, weathered worn material, heavy atmospheric shadow,
single plain symbol, no frame, no emblem ring, no medallion, no border, no circular base,
transparent background, soft edge fade, low detail, strong readable silhouette at 64px,
centered, subject occupying about 80% of the canvas, clean transparent margins,
no text, no letters, no numbers, no watermark
```

**负向：**

```
bright saturated colors, neon, pastel, cute, cartoon, anime, cel shading, glossy plastic,
chrome, metallic sheen, lens flare, glow halo, ornate gold frame, gilded border,
circular badge, medallion, emblem ring, decorative border, drop shadow box,
background scenery, multiple separate objects, text, letters, numbers, watermark,
signature, photorealistic human face, gore, blurry, cropped symbol, hard square edge
```

风格要点：
- **不要**雕花圆环、圆形底、金色边框（上一版样图的问题）；
- 主体占画面约 85%，四周至少留 40px 空白，边缘柔和淡出（可被裁切一点点也不会切到主体）；
- 2–3 个主色、哑光、少高光；暗黑奇幻但不花哨；
- 缩到 64px 时仍能凭轮廓认出是什么。

## 三、图标清单（第一批，42 张）

### 永久 buff（20）

| 文件名 | 归属 | 名称 | 画面主题 | 英文提示词（主体） |
|---|---|---|---|---|
| `SC_Icon_Buff_01.png` | #01 | 钢铁掌控 | 交叉的剑与铁手套，暗红钢光 | crossed longsword and armoured gauntlet, crimson steel |
| `SC_Icon_Buff_02.png` | #02 | 奥术掌控 | 翻开的法典上悬浮奥术符印，紫色符文 | floating arcane sigil above an open grimoire, violet runes |
| `SC_Icon_Buff_03.png` | #03 | 元素掌控 | 十角元素星，火冰雷酸多色棱光 | ten-pointed elemental star, prismatic fire ice lightning acid facets |
| `SC_Icon_Buff_04.png` | #04 | 属性血脉 | 六滴发光血珠围成圆环，琥珀色 | six glowing blood drops arranged in a circle, amber glow |
| `SC_Icon_Buff_05.png` | #05 | 命运编织 | 金色命运丝线缠绕 d20 骰子 | golden threads of fate woven around a d20 die |
| `SC_Icon_Buff_06.png` | #06 | 金刚躯体 | 层叠的花岗岩鳞甲盾 | layered granite scale shield, stone texture |
| `SC_Icon_Buff_07.png` | #07 | 龙皮血脉 | 青铜龙鳞皮革纹理 | bronze dragon scale hide, leathery texture |
| `SC_Icon_Buff_08.png` | #08 | 元素亲和 | 四颗元素球环绕（火水地风） | four elemental orbs orbiting: fire water earth air |
| `SC_Icon_Buff_09.png` | #09 | 奥术共振 | 音叉与青绿色奥术波纹 | tuning fork emitting teal arcane ripples |
| `SC_Icon_Buff_10.png` | #10 | 混沌浪潮 | 狂野魔法旋涡，紫红不稳定能量 | swirling wild magic vortex, unstable purple-crimson energy |
| `SC_Icon_Buff_11.png` | #11 | 疾风刻印 | 风之符文与飘散羽毛，青白色 | wind rune with drifting feathers, pale cyan |
| `SC_Icon_Buff_12.png` | #12 | 坚韧刻印 | 山岳符文，铁灰色岩壁 | mountain rune carved in iron-grey stone |
| `SC_Icon_Buff_13.png` | #13 | 猎人直觉 | 瞳孔与准星叠加的猎印，绿金色 | hunter's eye merged with a crosshair mark, green-gold |
| `SC_Icon_Buff_14.png` | #14 | 死亡抗拒 | 裂开的骷髅中燃起余烬，拒绝消亡 | cracked skull with ember light, refusing death |
| `SC_Icon_Buff_15.png` | #15 | 熔炉馈赠 | 溢满药水的礼匣，熔炉火光 | gift chest overflowing with potions, forge glow |
| `SC_Icon_Buff_16.png` | #16 | 学识渊博 | 发光符文环绕的翻开的书 | open book surrounded by glowing runes, blue-gold |
| `SC_Icon_Buff_17.png` | #17 | 元素斗篷 | 由四元素织成的斗篷 | cloak woven from four elements, flowing fabric |
| `SC_Icon_Buff_18.png` | #18 | 生机共鸣 | 金色竖琴与治疗波纹，绿金 | golden lyre with healing waves, green-gold |
| `SC_Icon_Buff_19.png` | #19 | 残火余温 | 将熄的余烬升起一颗火星，橙色 | dying ember with a single rising spark, orange |
| `SC_Icon_Buff_20.png` | #20 | 转运护符 | 幸运护符/金币与守护圆环，金色 | lucky talisman coin inside a protective ring, gold |

### 大失败 debuff（20）

| 文件名 | 归属 | 名称 | 画面主题 | 英文提示词（主体） |
|---|---|---|---|---|
| `SC_Icon_Debuff_01.png` | #01 | 元素咒印 | 被元素裂纹灼烧的诅咒符文 | cursed rune branded with elemental cracks |
| `SC_Icon_Debuff_02.png` | #02 | 衰竭咒印 | 断裂的力量符文/枯萎手臂 | shattered strength rune, withered arm motif |
| `SC_Icon_Debuff_03.png` | #03 | 痴愚咒印 | 碎裂的心智符印与旋涡 | cracked mind sigil with a dull spiral |
| `SC_Icon_Debuff_04.png` | #04 | 脆弱咒印 | 裂开的玻璃心脏 | cracked glass heart |
| `SC_Icon_Debuff_05.png` | #05 | 奥术紊乱 | 破碎的奥术法阵 | shattered arcane glyph circle |
| `SC_Icon_Debuff_06.png` | #06 | 元素易伤 | 带元素裂痕的破裂盾牌 | cracked shield with elemental fractures |
| `SC_Icon_Debuff_07.png` | #07 | 滑腻咒印 | 油滑液滴与打滑的脚印 | slick oil droplet and a slipping footprint |
| `SC_Icon_Debuff_08.png` | #08 | 火线暴露 | 准星与弹道线，暴露在火力下 | target crosshair with bullet trajectory lines |
| `SC_Icon_Debuff_09.png` | #09 | 灵魂燃烧 | 囚笼中燃烧的灵魂火焰 | burning soul flame inside a cage |
| `SC_Icon_Debuff_10.png` | #10 | 诅咒回响 | 一圈圈回响波纹中的骷髅 | echoing rings around a small skull |
| `SC_Icon_Debuff_11.png` | #11 | 幽灵缠身 | 缠绕的幽灵之手/怨灵 | ghostly hand and wraith silhouette |
| `SC_Icon_Debuff_12.png` | #12 | 铁锈侵蚀 | 严重锈蚀崩解的剑，橙红锈屑剥落 | heavily rusted corroding sword, flaking orange rust eating through the blade |
| `SC_Icon_Debuff_13.png` | #13 | 迟钝咒印 | 缓慢流沙的沙漏 | hourglass with slow falling sand |
| `SC_Icon_Debuff_14.png` | #14 | 迷乱咒印 | 眩晕的螺旋与重影 | dizzy spiral with afterimages |
| `SC_Icon_Debuff_15.png` | #15 | 失语咒印 | 嘴被细绳缠紧封住 | lips tightly bound shut by several turns of thin coarse cord wrapped across the mouth |
| `SC_Icon_Debuff_16.png` | #16 | 元素失控 | 火冰雷酸四元素同时爆裂失控 | four elements bursting out of control at once, fire ice lightning and acid exploding together |
| `SC_Icon_Debuff_17.png` | #17 | 狂饮暴食 | 溢出的盛宴与贪婪巨口 | overflowing feast and a voracious maw |
| `SC_Icon_Debuff_18.png` | #18 | 孤独恐惧 | 巨大黑暗中一个极小的孤独身影 | one tiny lone human silhouette standing alone in a vast empty darkness |
| `SC_Icon_Debuff_19.png` | #19 | 贪婪咒印 | 盘蛇缠绕的金币 | gold coin entwined by a serpent |
| `SC_Icon_Debuff_20.png` | #20 | 熔炉怨念 | 余烬之眼与怨念火焰 | ember eye with a grudge flame |

### #17 专属动作 / 容器（2）

| 文件名 | 归属 | 名称 | 画面主题 | 英文提示词（主体） |
|---|---|---|---|---|
| `SC_Icon_DB17_Action.png` | #17 | 献祭解除 | 断裂的锁链与余烬，解除之意 | broken chain with ember light, release |
| `SC_Icon_DB17_Sack.png` | #17 | 献祭容器 | 深红祭品袋，绳结与余烬微光 | crimson offering sack with rope knot and ember glow |

## 四、可选增强

- 每张图如果同时提供 144×144 和 380×380 版本更好（手柄 UI / tooltip），没有就只交 512×512，我缩放。
- 生成后直接丢进 `art/icons/`，文件名对不上也没关系，告诉我对应关系即可。

## 五、验收

1. 我检查：尺寸、透明通道、命名、是否有文字；
2. 转 DDS 后先打一版测试包，你在游戏里看：
   - 角色面板「重要特性」的 buff 图标；
   - 战斗中 debuff 状态图标；
   - #17 动作与献祭容器；
   - 背包里的行囊 / 灵液 / 原液，以及技能栏的献祭与奖励技能；
3. 确认没有糊/裁切/错位后，这批图标就固定下来进正式包。

## 附：当前占位

所有图标目前是 `Status_Bleeding`（debuff/被动）或原版图标（动作/容器），替换后 stats 里的 `Icon` 会改为对应 `SC_Icon_*` 名称。

> 2026-12-03 更新：图标管线已打通（1024×1024 图集 + `TextureBank` 注册 + 380/144 独立 DDS）。
> 50 张已由 Seedream 5.5 生成并接入 stats/模板（P2a-0.229.0）。

## 六、补充：物品与奖励技能图标（8 张，第二批）

> 美术资源清单里除状态/被动外，还有**物品图标**和**奖励技能图标**，上面第三节没覆盖。
> 物品：行囊、熔炉灵液（1 种）、熔炉原液（金/紫/蓝 3 色）。
> **奖励·灵液 / 金原液 / 紫原液 / 蓝原液 四个技能直接复用对应物品图标，不单独生图**（见本节末）。
> 其余技能/反应图标同样复用已有 buff 图标。

### 物品图标（5 张）

| 文件名 | 归属 | 名称 | 画面主题 | 英文提示词（主体） |
|---|---|---|---|---|
| `SC_Icon_Item_Bag.png` | 物品 | 熔炉行囊 | 燃着余烬的铁制熔炉，挎包搭在基座旁 | heavy iron crucible brazier full of glowing embers, a worn leather satchel resting at its base |
| `SC_Icon_Item_Liquid.png` | 物品 | 熔炉灵液 | 深红液体小瓶，金色瓶塞，微光 | small vial of crimson liquid with a gold stopper, faint glow |
| `SC_Icon_Item_ConcGold.png` | 物品 | 熔炉原液（金） | 同一款矮胖玻璃瓶，金色原液 | squat glass vial of concentrated golden essence, faint golden glow, brass stopper |
| `SC_Icon_Item_ConcPurple.png` | 物品 | 熔炉原液（紫） | 同一款矮胖玻璃瓶，紫色原液 | squat glass vial of concentrated violet essence, faint purple rune glow, brass stopper |
| `SC_Icon_Item_ConcBlue.png` | 物品 | 熔炉原液（蓝） | 同一款矮胖玻璃瓶，蓝色原液 | squat glass vial of concentrated azure essence, icy blue glow, brass stopper |

### 奖励技能图标（3 张）

| 文件名 | 归属 | 名称 | 画面主题 | 英文提示词（主体） |
|---|---|---|---|---|
| `SC_Icon_Spell_Sacrifice.png` | 技能 | 熔炉献祭 | 把手伸向熔炉献上物品，火光 | hand offering an item into a crucible brazier, ember light |
| `SC_Icon_Spell_RwMat.png` | 技能 | 奖励·材料 | 矿石与草药捆成一束 | bundle of ore chunks and herbs |
| `SC_Icon_Spell_RwCons.png` | 技能 | 奖励·消耗品 | 药水与卷轴叠放 | stacked potion and scroll |

### 复用（不单独生图）

| 用途 | 复用哪张 |
|---|---|
| 奖励·灵液（`SCR_Spell_RwLiq`） | `SC_Icon_Item_Liquid`（熔炉灵液） |
| 奖励·金原液（`SCR_Spell_RwGold`） | `SC_Icon_Item_ConcGold`（原液·金） |
| 奖励·紫原液（`SCR_Spell_RwPurple`） | `SC_Icon_Item_ConcPurple`（原液·紫） |
| 奖励·蓝原液（`SCR_Spell_RwBlue`） | `SC_Icon_Item_ConcBlue`（原液·蓝） |
| 共鸣演奏 / 维持 | `SC_Icon_Buff_18`（生机共鸣） |
| 命运编织反应 | `SC_Icon_Buff_05`（命运编织） |
| 混沌浪潮反制 | `SC_Icon_Buff_10`（混沌浪潮） |
| #17 献祭容器 | `SC_Icon_DB17_Sack`（已在第三节） |
| 状态 C（混沌浪潮运行时复制法术图标） | 不需要 |

## 七、总量

| 批次 | 数量 | 内容 |
|---|---|---|
| 第一批 | 42 | 20 buff + 20 debuff + #17 动作/容器 |
| 第二批 | 8 | 5 物品 + 3 奖励技能 |
| **合计** | **50** | 全部可见图标（另有 4 个奖励技能复用物品图） |

生图模型请**先做 3 张样图**（`SC_Icon_Buff_01`、`SC_Icon_Debuff_09`、`SC_Icon_Item_Bag`），确认风格后再批量。

样图验收：无外框/无圆底、透明背景、主体完整不贴边（四周 ≥40px 空白）、64px 下能认出、无文字。
