# 技术备忘（2026-12-03，P2a-0.222.0）

> 记录实现层"已验证 / 已证伪 / 未解"的结论，避免后续 agent 重复试错。
> 玩法规则以设计稿为准；进度与状态看 `salvage_crucible_new_conversation_prompt.md`。

## 一、stats Boost 条件的可用性

- Boost 条件上下文**很窄**。全量扫描 `Shared.pak` + `Gustav.pak` 的全部 stats：原版 Boost 里出现过的 `context` 字段只有 `Source` / `Target` / `CheckedAbility` / `CheckedSkill` / `AttackWeapon`；**没有任何** Boost 条件用过 `HasActionResource` / `context.HitDescription` / `FirstAttack`。
- `HasUseCosts('ActionPoint', true)`：**在伤害 Boost 里可用**（0.43 实测：#3 元素掌控靠它排除附赠动作）；**近战武器稳定**（第 1 下 true / 额外攻击 false），**远程不可靠**（受弹道结算时间影响，实测四组合出现 0/1/2 次，矩阵见 `gold_buffs_worklog.md`）。
- `IsAttackType(AttackType.<X>)`、`IsReactionAttack(context.Source)`、`AttackingWithRangedWeapon(context.Source)`、`IsMeleeUnarmedAttack()`、`IsRangedUnarmedAttack()`、`SpellId('...')` 都有**原版 Boost 先例**，可放心用。
- **`hit.AttackFlags` 不能判"每动作第一击"**：实测每一击（近战、远程、额外攻击）都是 `AttackFlags(FirstAttack,LastAttack)`。`ConditionResult(context.HitDescription.FirstAttack)` 因此也拿不到"动作内第一击"的语义。
- 一次探针可以并行测多条候选：不同伤害类型当指示灯；但**不要把标记挂在运行时 AddPassive 的测试被动上**（见第五节）。

## 二、事件字段与时机（BG3SE）

| 事件 | 可用字段 | 注意 |
|---|---|---|
| `BeforeDealDamage` | 只有 `Hit` / `Attack` | 这个时机 `hit.SpellId` 是**空串**；但 `hit.DamageList` 有**完整伤害分项**（要读伤害构成必须用它） |
| `DealDamage` | `SpellId`（SpellIdWithPrototype 对象）、`Caster`、`Target`、`StoryActionId`、`Hit` | `hit.SpellId` 有真名；`Hit.DamageList` 为空（伤害还没算） |
| `DealtDamage` | 同上 + `Result` | `Hit` 字段基本读不到有效值 |
| `ExecuteFunctor` | `Functors` + `ContextData`（`Hit`/`Attack` 等） | 可用来观察 functor 执行时的上下文，未深入使用 |

- `e.Caster` 是 **EntityHandle**（不是 EntityRef）：取 GUID 用 `ref:GetComponent("Uuid").EntityUuid`（回退 `ref.Uuid.EntityUuid`）。
- `e.SpellId` 是 `SpellIdWithPrototype` 对象，法术名在 `e.Hit.SpellId`（FixedString）或 `e.SpellId.Prototype`。

## 三、骰池与 `Reroll` 实测对照

| 骰池（StatsRollType） | `Reroll(池,20,false)` 是否生效 | 用在哪 |
|---|---|---|
| `MeleeWeaponDamage` | ✅ | 近战武器基础 + `CharacterWeaponDamage` 额外骰 |
| `Damage` | ✅ | 远程武器（会重掷该次伤害**所有**骰）；徒手额外骰 |
| `RangedWeaponDamage` | ❌（骰池名存在但 Reroll 不认） | — |
| `MeleeUnarmedDamage` | ❌（实测无效） | 徒手基础骰无法取高 |
| `RangedUnarmedDamage` | ✅ | 投掷取高 |

- `CharacterWeaponDamage(骰,类型)`：进**武器伤害池**，会被武器池的 Reroll 带走，暴击翻倍。
- `CharacterUnarmedDamage(骰,类型)`：进**徒手伤害池**；`CharacterWeaponDamage` **对徒手不生效**（原版武僧用的是 `IF(IsMeleeUnarmedAttack()):CharacterUnarmedDamage(...)`）。
- `Reroll(X, N, false)`：N 是触发阈值（20 = 全部骰），false = 取高。

## 四、徒手与投掷的引擎机制

- **徒手**：`Target_UnarmedAttack` → `SpellRoll Attack(AttackType.MeleeUnarmedAttack)`，`SpellSuccess "DealDamage(UnarmedDamage, Bludgeoning)"`，`UseCosts ActionPoint:1`。
  - 额外攻击用 `Target_ExtraAttack_Unarmed`（`UseCosts` 为空）。
  - 武僧疾风 `Target_FlurryOfBlows`（附赠 + 气）的攻击类型同样是 `MeleeUnarmedAttack`，`Cast2` 两下。
- **投掷**：原版**没有"投掷武器"专用攻击法术**。普通投掷走 `Throw_Throw`（`SpellType=Throw`、`SpellRoll Attack(AttackType.RangedUnarmedAttack)`），`SpellSuccess` 按重量级给固定 Bludgeoning（**不是武器伤害**）；附赠投掷 `Throw_FrenziedThrow` **没有 SpellRoll**，需 `SpellId` 兜底。
- 所以投掷的"额外骰"本质是叠加在固定投掷伤害上的，取高也只能作用于 `RangedUnarmedDamage` 池。

## 五、自定义行动资源（教训）

- 可用的样本只有 `SCR_HunterPoint`（`UUID=5c1a0000-0000-4000-8000-000000000010`、`ReplenishType=Rest`、面板可见、句柄 `ff6/ff7`）。**不要改它的 UUID/属性/句柄。**
- `SCR_IronCharge` 两次尝试（0.84 单节点、0.91 第二节点）都**没注册进 ECS**，原因未定位（`ReplenishType=Turn` 是合法值，不是枚举问题）。**资源路线已放弃。**
- 修改 `ActionResourceDefinitions.lsx` 前必须 `read` + 备份；**永远不要整体覆盖**（0.84 事故导致猎人点失效，0.90 才逐字恢复）。

## 六、探针方法学的教训（重要）

- 0.91–0.96 的"伤害指示灯"探针**全部失效**：用 `Osi.AddPassive` 运行时挂上去的隐藏测试被动，+2.5 秒复查 `HasPassive` 仍为 false，伤害指示灯从不出现；原因未定位（同一时期 #4/#6 的隐藏被动是正常的）。
- **以后做 stats 条件验证**：把标记直接写进真实被动（如临时给 `SCR_PB_01` 加一条 `IF(条件):CharacterWeaponDamage(1d6, 某类型)`），用不同伤害类型/数值当指示灯；测完立刻删除。
- 一次只改一个变量；不要把"运行时挂被动"和"条件是否可用"混在一起判断。

## 七、未解问题（留给后续）

1. 运行时 `Osi.AddPassive` 挂隐藏被动的生效条件（为什么探针被动不生效，而正式被动正常）。
2. `SCR_IronCharge` 为什么注册不进 ECS（已放弃，但若将来需要自定义资源可再查"单文件单节点"最小实验）。
3. 投掷取高是否连带重掷基础投掷伤害（用户已接受，不再验证）。
4. 弓类远程的 `Reroll(Damage)` 会重掷该次伤害的所有骰（含 rider），属已知行为。


## 八、猎人直觉重做（#13，0.109–0.119，2026-11-30）

**最终实现**（构建 0.120.0，用户已验收）
- 每个队伍槽位一套猎印状态（8 槽 × 4 级）：
  - 可见 `SCR_HUNT_S<slot>_<level>`：状态名统一「猎印」，tooltip 只有 `LV X，<角色名>，非法术攻击额外造成 X 点伤害`；
  - 隐藏 `SCR_AIM_S<slot>_<level>`：只用于脚本判断层数，`DisablePortraitIndicator`。
- `Server/Hunter.lua` 监听 `DealDamage`：
  - 只认非法术攻击：`Hit.SpellAttackType` 含 `WeaponAttack`/`UnarmedAttack` 且不含 `SpellAttack`；兜底 `HitWith=Weapon`、`Throwing` 非空、`Throw_FrenziedThrow`；
  - 按 `StoryActionId + 目标` 去重；
  - 只对角色生效（测试期 `SC.TEST_HUNTER_ITEMS=true` 可临时允许物品，0.119 已改回 false）；
  - 找到攻击者自己的槽位，层数 `min(当前+1, buff 等级)`；换层时移除旧可见/隐藏状态、挂新状态；
  - 附加伤害：`Osi.ApplyDamage(target, 新层数, 伤害类型, caster)`（当次新层也计入）。
- 猎印上限 = 猎人直觉 buff 等级 X（1–4）；不同角色槽位独立，A 的层数只给 A 加伤。

**踩坑（重要，别再试）**
1. **带 `HasStatus(..., context.Target, context.Source)` 条件判定的 PassiveData Boost 会卡启动**：`IF(IsAttack() and HasDamageEffectFlag(DamageFlags.Hit) and HasStatus('SCR_AIM_Sx_y', context.Target, context.Source)):DamageBonus(n)` 在本环境会导致**主界面之前卡死**（AppHang，无 Lua 日志）。0.111/0.112/0.115 三次复现；加 StackId、IsAttack、DamageFlags、换 DamageBonus(1d1) 都无效。**注意：这不能说明 Boost 本身有问题**——#1 钢铁掌控、#3 元素掌控、#9 元素亲和的无条件 `CharacterWeaponDamage`/`DamageBonus` 附加伤害一直正常；只是这种“按目标状态 + 来源”的条件写法在本环境不可用，根因未定位，猎印暂用脚本伤害代替。
2. **脚本伤害没有来源标签**：`Osi.ApplyDamage` 和“伤害载体状态 + OnApplyFunctors DealDamage”两种方式，战斗记录都只显示「伤害掷骰: N = N」，不显示来源。奥术掌控（#2）的载体状态同样不显示来源 → 引擎限制，用户 2026-11-30 接受。
3. **自定义伤害技能不可用**：0.113/0.114 用 `SpellData` + `SpellProperties "DealDamage(...)"` + `Osi.UseSpell`，可以进游戏但**不产生伤害**（Target 技能无 SpellRoll 时 SpellSuccess 不执行；改 SpellProperties 仍无效）。已放弃。
4. **攻击类型判定数据**：灼热射线 `SpellAttackType=RangedSpellAttack`、`HitWith=None`、`SpellId=Projectile_ScorchingRay`；魔法飞弹 `SpellAttackType=None`。所以不能用 `HitWith` 判非法术攻击，要用 `SpellAttackType` 白名单。
5. **`Osi.GetDisplayName` 返回 `ResStr_...` 句柄**：旧版 tooltip 显示“由 ResStr_998233509 施加”，需要角色 `DisplayName.NameKey.Handle.Handle` 再 `SC.Text` 翻译；最终版按设计不再显示赋予者。
6. 测试开关 `SC.TEST_HUNTER_ITEMS`（临时允许猎印叠物品）0.119 已设 false，按 C 系列收尾时删除常量与判断分支。

**验证记录**
- 单角色：剑/远程/徒手/投掷可叠；火焰箭/魔法飞弹/灼热射线不再叠；层数 1→4、上限=buff 等级；附加伤害随层数。
- 双角色：两个槽位独立叠层、互不加成；用户 2026-11-30 确认“基本符合预期”。
- 战斗记录来源标签：确认无法实现，用户接受。


## 九、生机共鸣 #18 原生豁免（0.163.0，2026-12-01）

- **可用路线**：脚本 `DealDamage` → `Osi.ApplyStatus(target,"SCR_RESONANCE_SAVE_<属性>",1)`；状态带 `TooltipSave`/`SavingThrow`/`OnApplyRoll "not SavingThrow(Ability.X, 15)"`。引擎会掷骰并写战斗记录（`塔夫mage 成功/失败通过针对以下来源的豁免检定：生机共鸣（智力）`）。
- 属性选择：`Ext.Entity.Get(guid).Stats`：
  - `Abilities`/`AbilityModifiers` 索引 **2..7** = 力量/敏捷/体质/智力/感知/魅力；
  - `ProficiencyBonus` 可读；
  - 扫描 `Ext.Stats.GetStats("PassiveData")` 的 `Boosts`，找 `ProficiencyBonus(SavingThrow,X)`，判断豁免熟练；
  - 选“调整值+熟练”最高项，写隐藏标记 `SCR_RES_ABILITY_<CODE>`，随存档保留；升级 `RefreshAll` 重算。
- **失败不停止（未解决）**：`OnApplySuccess` 里 `RemoveStatus(SELF,SCR_RESONANCE_OWNER/PERFORM)` 无效；用结果状态通知脚本可停止，但会让豁免来源变空白/多日志。
- **两个句号**：`DisplayName`/`Description` 无句号；引擎模板自己补，stats 无法去掉。
- **已排除**：
  - 被动 `StatsFunctorContext OnDamaged` + `ApplyStatus` 路线：`AddPassive` 返回 true 但 `HasPassive=0`；
  - `Osi.UseSpell` + 6 条 `Target_SCR_Save_<Ability>`：`ok=true` 但不产生战斗记录；
  - HP 差值：`DealDamage`/`DealtDamage` 的 `Hit` 无伤害字段，已删除。

## 十、大失败 debuff 批次 1+2（0.192.0 追记；原文保留）

### 10.1 A / A\* 显示机制（最终定稿）

- **本体 A = 角色界面「重要特性」被动**：
  - #2–#5：`SCR_PB_DB_0X`，`PassiveData` + `Properties "Highlighted"`，没有 Boosts，只做可见记录；
  - #1：10 个元素变体被动 `SCR_PB_DB_01_<ELEMENT>`；
  - #13–#15：全天被动，减属性检定的 `Boosts` 直接写在被动上；
  - `Osi.AddPassive` 挂；长休 `SC.Debuffs.Clear` 里**显式 `Osi.RemovePassive`**（被动不会随长休自动清除）；
  - `SyncPassives` 每 2 秒按 `state.debuffs.ids` 检查，缺被动补挂、无记录则移除。
- **A\* = 战斗状态**：
  - #2–#5：`SCR_DB_0X_C`；#1：10 个元素变体 `SCR_DB_01_C_<ELEMENT>`；
  - 每场战斗开始挂、脱战 `RemoveStatus`，战斗内 2 秒轮询兜底；A\* 到期不消 A；
  - **状态时长单位是秒**：`Osi.ApplyStatus` 第 3 参是秒，BG3 一回合 = 6 秒；5 回合 = `30`，传 `5` 只有 1 回合。
- **旧隐藏 A 兼容层已删除**：已实现条目不再保留 `SCR_DB_0X` 隐藏状态，也不做旧档迁移；`SC_Debuffs.txt` 只留未实现 #17–#19 的占位，使用干净存档。
- **显示分离不可行**：
  - `DisablePortraitIndicator`：隐藏头像、血条下、检视/角色面板，**两处一起消失**；
  - `ExcludeFromPortraitRendering`：只影响头像特效渲染，**不隐藏角色面板状态列表**；
  - 因此“A 只在角色面板、A\* 只在战斗头像”无法用原生 flag 实现。最终验收方案是 A 放「重要特性」被动、A\* 放战斗状态；A\* 仍会出现在角色面板「状态」列表（已接受）。
- **描述**：
  - A\* 必须有 `DisplayName`，否则掷骰明细来源显示内部 id；
  - A 和 A\* 都需要正式 `Description`；9 条 debuff 已使用 `h...0200`–`h...0208`，不再用占位 `h...0038`。

### 10.2 RawAbility 属性检定（批次 2 关键结论）

- #13–#15 的效果是**纯属性检定**，不是属性对应技能检定：
  - `#13: RollBonus(RawAbility,-2,Strength);RollBonus(RawAbility,-2,Dexterity)`
  - `#14: RollBonus(RawAbility,-2,Intelligence);RollBonus(RawAbility,-2,Wisdom)`
  - `#15: RollBonus(RawAbility,-2,Charisma)`
- **三参写法可用**：原版 `ARM_Elegant_*` / `ARM_Balance_*` / `ARM_BodyAid_*` 使用 `RollBonus(RawAbility,N,<Ability>)`；用户已用临时测试技能验收。
- **已弃用**：`IF(context.CheckedAbility == Ability.X):RollBonus(SkillCheck/RawAbility,-2)`；原版无相等比较先例，实测无效果。
- **角色面板不显示**：`RollBonus(RawAbility)` 是 situational bonus，角色卡「力量检定」只显示基础属性调整值；不能据此判断生效。
- **测试入口**：临时 `Shout_SCR_TestAbility` + `SCR_TEST_ABILITY` → `Osi.RequestActiveRoll(cg,cg,"RawAbility",ability, DC_Legacy_10_…,0,"SCR_TestRawRoll")`；`RollResult` 事件记录结果。测试技能只用于测试，发布前删。

### 10.3 批次 1+2 实现结论

- #1：10 元素 A 被动 + 10 元素 A\*；A\* `AC(-1)` + `TickType StartTurn` + `TickFunctors DealDamage(1,<元素>,Magical)`。
- #2–#5：A\* `StatusData` + A 可见 `PassiveData`；效果在 A\* Boosts。
- #12：全天类，无 A\*/被动；独立 `SC_Debuff_12.txt`，`WeaponDamage(-2);ActionResource(Movement,-3,0)`。
- #13–#15：全天被动，`RollBonus(RawAbility,-2,<Ability>)`；无 A\*。
- 长休实测：被动与 A\* 均被清除；读档后由 `HasPassive`/状态恢复。
- 测试开关见 `salvage_crucible_testknobs.md`（1 抽、100% 失败、`test_target.txt` 定向、给献祭者本人、跳过转运护符、测试属性检定技能）。


## 十一、debuff 批次 3（0.192.0，2026-12-02 验收）

### 11.1 A\* 事件化（无轮询）
- `EnteredCombat` / `LeftCombat` 是唯一挂/摘路径；探针确认中途加入会触发 `EnteredCombat`。
- 战斗中读档不触发 `EnteredCombat`；A\* 随存档保留（500ms 快照 active=1），因此不补挂；存档里已到期就不恢复。
- 旧轮询导致 A\* 到期后被 2 秒轮询重挂，已删除；`SyncAll` 仅为被动同步兼容别名。

### 11.2 #6 元素易伤
- A\* `Passives` + `OnDamaged + DealDamage(SELF,2,<E>,Magical)` 实测打到了攻击者（攻击者是影心时，影心掉血）。
- 改为脚本 `DealDamage` 事件 + 原生载体 `SCR_DB_06_HIT_<E>`（`OnApplyFunctors DealDamage(2,<E>,Magical)`）；脚本对 `e.Target` 挂载体，保证目标正确且走引擎伤害管线。
- 去重 `StoryActionId|target`；载体 1 秒内连续命中的重跑需实测。

### 11.3 #11 幽灵缠身
- A\* `TickFunctors` 挂隐藏标记，脚本收 `StatusApplied`；15% 给 `BLINDED_DARKNESS` 6 秒（`using "BLINDED"`）。
- `DevilsSight` 原生 `StatusImmunity(BLINDED_DARKNESS)` + Lua 预检；A\* 到期后不触发。

### 11.4 #16 元素失控
- `CastedSpell` 第 4 参实测是**法术学派**（Evocation/Necromancy），不是伤害类型。
- 从 `Ext.Stats.Get(spell)` 的 `TooltipDamageList`/`SpellSuccess`/`SpellFail`/`SpellProperties` 推导伤害类型；多类型取第一条。
- 用 13 个原生载体 `SCR_DB_16_HIT_<TYPE>`（`DealDamage(1d4,<Type>,Magical)`）替代 `Osi.ApplyDamage`，解决“无属性/无 1d4”显示。
- 卷轴/物品法术回退父条目；无伤害类型跳过。

### 11.5 测试辅助
- 影心 HP/好感每 2 秒兜底 + `COUNTERSPELL_SCROLL` 反制；主控「测试·洗点」；均为临时件，发布前删。


## 十二、0.193.0 新版设计更新（2026-12-02 验收）

- #5 奥术紊乱：法术攻击 -2、法术豁免 DC -1；施法后 AC -1 到自身下回合；专注 -1。
  - AC 用隐藏状态 `SCR_DB_05_AC`（`Boosts AC(-1)`，无 Description/Icon，DisplayName 复用「奥术紊乱」）。
  - 专注 -1 用 `IF(IsConcentrating(context.Source)):RollBonus(SavingThrow,-1,Constitution)`；这是近似口径，实际会减专注期间所有体质豁免。`RollBonus(Concentration,-1)` 不是合法 RollType。
- #12：`ActionResource(Movement,-1.5,0)` 有原版先例。
- #16：13 个 `SCR_DB_16_HIT_<TYPE>` 改为 `DealDamage(1d6,<Type>,Magical)`。


## 十三、debuff 批次 4（0.197.2，2026-12-02 验收）

- #7 滑腻：没有角色行走事件；200ms 门控 `Osi.GetPosition` 累计；脚本 d20（原生 `Ability.None` 不掷骰）；战斗记录靠 0.2 秒 PASS/FAIL 状态；跳跃/传送不重置累计。
- #8 火线暴露：`UsingSpellOnTarget` 命中/挥空都触发，`SpellRoll` 值区分武器/徒手/法术/推撞；`CastedSpell` 后应用；B 变体 `_0.._10` 用 `CharacterWeaponDamage(-N)`；只移除其他变体避免帧末误删新状态。
- #9 灵魂燃烧：BURN 每次触发刷新 2 回合，不累加；1D10 由 `EndTurn` tick；3D8 走心灵载体；ACT/BON 用 ActionResource。
- #10 诅咒回响：来源过滤关键为 `caststate.srcIsItem`（已学卷轴也会是 1）与 `book source` 白名单；反应法术没有 `CastedSpell`，天然不触发。

## 十四、debuff 批次 5（0.213.0，2026-12-03 验收）

- **#17 容器**：RootTemplate 克隆原版 `CONT_GEN_CampSupplySack`（`efcb70b7-…`）并把 `Stats` 指向自有 stats，即可保留自有名字；容器**创建当帧** `InventoryOwner` 为 nil，约 2 秒后才有（`2s/9s` 探针 `invs=1 readBag=0`）。`ContainerContentFilterCondition "IsSupply()"` 在自建克隆上不生效。
- **拆堆**：`Osi.SetStackAmount(uuid, n)` 可用（3→1、`GetStackAmount` 读回一致）；但 `Osi.ToInventory` 从嵌套容器移回背包不可靠（3 种签名都返回 true，物品却既不在容器也不在背包）。`Osi.MoveAllItemsTo(container, character)` 可用；最终顺序是“容器内先删选中堆 → MoveAllItemsTo 搬剩余”。
- **Yes/No 框**：`OpenMessageBoxYesNo(character, text)` 2 参、`MessageBoxYesNoClosed(character, message, result)` 3 参（`result==1` 为是）；可用文本比对忽略过期框。
- **#19 金币**：`Pickup` 是 Proc/Call（不可监听）；`TemplateAddedTo` 不因捡金币触发；`GoldChanged(character, delta)` 存在但未稳定触发；`GetGold`/`PartyGetGold`/`UserGetGold`/`GetGoldInMagicPockets` 全部读 0。可靠方案 = 扫队伍背包金币物品（`SC.IsGoldStack` + `GetStackAmount`）求和做增量轮询。
- **#18 回合制**：`TurnStarted` 在手动非战斗回合制也会触发；`IsInForceTurnBasedMode` 可用（1 参/0 参需静默探测），`EnteredForceTurnBased`/`LeftForceTurnBased` 可兜底。
- **战斗记录来源**：原生载体 `OnApplyFunctors DealDamage` 的伤害行没有来源，即使给载体加 `DisplayName` 也不会显示（#18/#19 用户已接受；#6/#9/#16 相同）。
- **消息框 vs 日志**：`OpenMessageBoxYesNo` 的文本比对依赖 `MessageBoxYesNoClosed` 回传的 message 原串；不要对文本做二次格式化后再比对。

## 十五、致命升级与发布清理（0.215.0，2026-12-03）

- **致命升级**：`SC.Fatal.Resolve` 在 `OnSacrifice` 的 `failed >= C.DRAW.COUNT` 处调用；四优先级选择；anchor = 本次成功施加者随机一位、全未施加回退献祭者；已致命幂等。
- **持久化**：`SCR_FATAL_DB_01..11` 隐藏状态（`SC_Fatal.txt`），`SetFatal` 用 `Osi.ApplyStatus(...,-1)`；`IsFatal` 走 `SC.Persist.Has`；长休 `Clear` 清；读档保留。
- **A\* 时长**：`applyAStar(guid, cid, why, seconds)`；`ApplyCombat` 按 `IsFatal` 选 60 秒（10 回合）或 30 秒；不新增状态变体，`GetStatusTurns` 直接反映。
- **发布清理**：`TEST_*`、`test_target`、`TestAssist`、`SC_Test*`、`SC_Debuffs.txt`、属性检定/洗点技能与 loca 行全部移除；正式参数恢复为 3 抽 / 5% 大失败 / **随机队伍成员**。
- **回归注意**：清理后 `SC_Debuffs.txt` 占位状态不再定义，旧测试档若残留这些状态可能出现“未知状态”提示；按干净存档/新档设计。
- **0.216.0 补修**：#11 描述仍指向占位 `0038`（已改 `023b`）；#20 `SCR_DB_20` 状态定义随旧 `SC_Debuffs.txt` 丢失，已在 `SC_Debuff_20.txt` 重建（描述 `023c`）。

## 十六、MCM 子池开关（0.219–0.221）

- MCM 支持**声明式**面板：`Mods/<mod>/MCM_blueprint.json`（与 meta.lsx 同级），Tabs → Sections → Settings；布尔 `Type:"checkbox"`；无需客户端 Lua。
- 读值：MCM 把 `MCM.Get/Set` 注入每个 mod 的全局环境；server 可直接 `MCM.Get(id)`，非 client-only。降级链 `MCM.Get` → `Mods[表名].MCM.Get` → `Mods.BG3MCM.Get(id, uuid)`。
- 默认值来自 blueprint `Default:false`；设置存 `Mods/BG3MCM/Profiles/<profile>/<mod>/settings.json`（按 profile，不随存档）；客户端改开关经 net command 同步到主机。
- `meta.lsx` 的 MCM 依赖可删（可选依赖），未装 MCM 时 blueprint 不被读取、读值降级为 nil → 当 false。
- 源 mod 存在性用 `Ext.Mod.IsModLoaded(uuid)` 判定；未装则即使开关 on 也排除条目（`missing-mod`）。

## 十七、物品保护与 StoryItem（0.219–0.220）

- **橙框 = `StoryItem` 实例标志**：模板 `StoryItem=true` 在实例化时复制成 `eoc::item_template::IsStoryItem` 组件；老实例不更新，需 `Osi.SetStoryItem(item,1)`。容器是否显示橙框无原版先例。
- `Osi.IsStoryItem` 原版用法是 **2 参**（item, 0/1）；1 参 pcall 会失败被吞 → 任何 story 检查必须 2 参，且对自带 StoryItem 的模板做白名单。
- StoryItem 行为（官方文档）：不能卖给 NPC、NPC 不收购/不消耗、不可标杂物、商人死亡不被清；**不阻止**队友转移/存仓库。
- 其它字段：`CanBePickpocketed=false`（防扒窃）、`CanBeImprovisedWeapon=false`（防投掷/当临时武器）、stats `Flags "ThrownImmunity"`（防投掷）；`Unstorable` 原版 0 用例，不建议。
- 事件：`DroppedBy`(2)（item, mover）、`UserCampChestChanged`(2)（userId, chest，第 2 参可直接用）。

## 十八、多人模式（0.222.0）

- **架构**：BG3 永远 client/server；Osiris 与行为脚本只在服务器（主机）执行；每个 peer 有自己的客户端 Lua state，彼此隔离（`Docs/API.md` L119–123）。客户端装 mod 只保证内容/UI 存在，**不能**创建物品或挂状态。
- **avatar 判定**：`Osi.DB_Avatars:Get(nil)` ∪ `Ext.Entity.GetAllEntitiesWithComponent("Avatar")`（`eoc::tag::AvatarComponent`）；过滤 `SC.EntityExists` + `Osi.IsCharacter`；空则回退 host（等价单机）。origin 同伴/雇佣兵没有 AVATAR tag。
- **事件**（arity 已核）：`UserAvatarCreated(USERID, AVATAR, DAISY)=3`（原版注释“New player joins an ongoing session”）、`UserConnected(USERID, name, profile)=3`、`CharacterReservedUserIDChanged(CHAR, old, new)=3`、`CharacterJoinedParty(CHAR)=1`、`UserCharacterLongRested(CHAR, isFullRest)=2`、`LevelGameplayStarted=2`、`SessionLoaded`（SE 事件）。
- **发放**：逐 avatar 调现成 `SC.Crucible.SetupChar`，`state.chars[id].granted` 幂等；会话内 `synced` 去重；单机 avatar 只有 host。
- **多袋归位**：`ItemGuard` 需要 bag uuid → owner 记录（`SC.Multiplayer.BagOwner/SetBag`），不能按“第一个被标记的队员”取；补发的新袋要同步 state。
- **日志**：`mp:` 只在主机；客户端 F9 窗口看不到。

## 十六、自定义图标管线（P2a-1.0.0，2026-12-03）

### 16.1 缺图占位的真正原因：缺 TextureBank 注册
只放「图集 DDS + `GUI/<Atlas>.lsx`（IconUVList + TextureAtlasInfo）」**不会生效**，一律显示缺图占位（褐色方块+加号）。
原版 `Shared.pak` 的 `Public/Shared/Content/UI/[PAK]_UI/_merged.lsf` 里，`Icons_Skills.dds` / `Icons_Items.dds`
都在 **TextureBank** 里有 `Resource` 注册（`ID` = 图集 UUID、`SourceFile` = `Public/<Mod>/Assets/Textures/Icons/<Atlas>.dds`）。
5eSpells（`Public/5eSpells/Content/UI/[PAK]_UI/_merged.lsx`+`.lsf`）就是照这个做的，本 mod 补上后一次通过。

字段（照 5eSpells 逐字对齐）：`ID` / `Localized False` / `Name <Atlas>` / `SRGB True` / `SourceFile` /
`Streaming True` / `Template Icons_Items` / `Type 0` / `_OriginalFileVersion_ 144115188075855873`。

### 16.2 图集规格（与 vanilla 一致）
- 1024×1024 BC3/DXT5 + **全 mip 链**，`flags 0xA1007`、`caps 0x401008`、`pitch` = 顶层 mip 字节数（与 vanilla 512 图集逐字段相同）。
- `IconUV`：`U1=(col*64+0.5)/size`、`U2=(col*64+63.5)/size`、V 同理（vanilla 实测 1018 条 UV 全是这个规律）。
- `TextureAtlasTextureSize` 必须等于 DDS 实际尺寸；`TextureAtlasPath` `type="string"`、正斜杠、相对 Mod 的 Public 根。

### 16.3 三套图标各自走的路
| 用途 | 来源 |
|---|---|
| 64px（技能栏/状态/重要特性） | 图集 + TextureBank |
| 380×380 tooltip | `Public/Game/GUI/Assets/Tooltips/Icons/<Icon>.DDS`（路径直读，registry 不需要） |
| 144×144 手柄 UI | `Public/Game/GUI/Assets/ControllerUIIcons/skills_png/<Icon>.DDS` |

path 型小图用 **legacy DXT5 header**（`mips=1`、`mipcount=1`、`flags 0xA1007`、`caps 0x1000`），
与 EasyCheat 的 mod 内图标逐字节一致；vanilla 用的是 DX10/BC7，但 BC3 也被接受。

### 16.4 出图与接线
- `t310_seedream.py`（Seedream 5.5，原生 RGBA、`background=transparent`）出 50 张 512+ PNG，缺图跳过。
- `t299_icon_pipeline.py` 生成图集/TextureBank/path DDS；`t301_wire_icons.py` 改 stats Icon + RootTemplate，
  并把映射写进 `t291_gen_perms.py`（`icon_for()`），避免重新生成 stats 时退回占位图。
- 参考图会**抄内容**（不是只锁风格）；三色同款瓶要用「以一张为参考图 + 只改液体颜色」。

### 16.5 校验清单（本次实际执行）
1. `t297_dds_header.py`：图集 header 与 vanilla 逐字段一致；
2. path DDS 128 字节 header 与 EasyCheat 参照逐字节相等；
3. 图集 UUID == TextureBank `ID` == lsx `UUID`；
4. Pillow 能解码全部 DDS；
5. pak 回读（`t285`）；游戏内四处验收（角色面板/战斗 debuff/背包/技能栏）。

## 十七、`Osi.OpenMessageBox` 长文本会让客户端崩溃（2026-12-05 实测）

| 项 | 结论 |
|---|---|
| 现象 | 献祭后弹出「大失败汇总」长文本，玩家**点「确定」的瞬间**客户端闪退 |
| 崩溃 | `0xC0000005` 访问违例；三次不同构建都落在 `bg3_dx11.exe + 0x38255CF`（非法读地址每次不同） |
| 触发 | 文本约 200 字（含换行、`·`、`％`、`×` 等字符） |
| 已排除 | API 选择（`OpenMessageBox` 与 `OpenMessageBoxYesNo` 都崩）；ASCII `%`；弹框时机（同步/600ms 延迟都崩）；无框时完全不崩 |
| 安全 | 10 字单行不崩；约 60 字 / 5 行不崩（正式格式） |
| 未测 | 60–200 字之间的精确阈值（成本高，没必要） |
| 规则 | 消息框文本 ≤ ~60 字 / 6 行；超出的内容写日志，或拆成多段 |

**旁证**：本 mod 历史上所有 `SC.Alert` 弹框、以及 ConfigurablePartyLimit 的弹框，都是短句或本地化句柄，
长期使用从未崩过；只有这次把整段汇总（含名字、次数、概率、致命说明）塞进一个框才复现。

**另外**：`SC.Fatal.Resolve` 现在返回 `text, member, debuffId` 三个值——判定逻辑一字未改，只是让调用方能取到被升级的 debuff 名。

## 十八、奖励子池与概率的离线校验（1.0.5 / 1.0.6）

- **`tools/check_tables.py`**：把设计稿 §4.2 / §4.3 的期望值写成断言，从 `Consts.P0/P1/TIER_Q/RARITY_P`
  复算「6 档条件概率 / 真实每抽（×0.95）/ 稀有度真实每抽 / 数量表」，并打印池子条目数
  （supplies 9 / alchemy 84 / consumables 195→164）。改任何概率常数后**先跑它**再进游戏。
- **`tools/gen_alchemy_pool.py`**：从物品索引 dump（`--items` 或 `SC_ITEMS_TSV`）生成炼金材料池，幂等，
  `--check` 只校验是否最新。仓库里已提交生成结果，平时不需要跑。
- **改 cap 要配迁移**：被动是挂在角色身上的实体，只改常量不会收回旧层。1.0.6 在上限 10→5 时，
  由 `IronStacks` 启动 3 秒后清理 `SCR_PB_12_6..10`。以后任何「降上限」都必须做同类迁移，否则旧层会与新层叠加。
- **生成器增删等级会让 loca 句柄整体顺移**（`H.next()` 递增），导致 stats/localization 大面积 diff；
  这是正常的，`stat id` 不变、不影响存档，review 时看 id 而不是行号。

## 十九、角色等级 / 熟练加值取不到，怎么绕过（2026-12-08 实测）

### 19.1 全部失败的读取方式

| 方式 | 结果 |
|---|---|
| `Osi.GetLevel(guid)` | nil |
| `Ext.Entity.Get(guid).Stats.Level` | nil |
| `Osi.GetProficiencyBonus` | 函数不存在 |
| 被动 Boosts `SpellSaveDC(Level)` / `SpellSaveDC(ProficiencyBonus)` | 不生效（tooltip 无加成） |
| `ActionResource(R, ProficiencyBonus, 0)` / `(R, Level, 0)` / `(R, Owner.ProficiencyBonus, 0)` / `(R, Owner.Level, 0)` | 资源值 = 0（只有常量生效，如 `ActionResource(R, 2, 0)`） |

### 19.2 可用的替代通道

- **`CharacterLevelGreaterThan(n)` 在被动 Boosts 里可用**（证据：5eSpells mod 的 `elementalaffinity.Boosts` 用了 `IF(... and CharacterLevelGreaterThan(4)):CharacterWeaponDamage(...)`）。
- 因此把「等级条件」做成**布尔标记资源**，脚本读 0/1：
  `IF(CharacterLevelGreaterThan(8)):ActionResource(SCR_ArcPB, 1, 0)` → 脚本 `Osi.GetActionResourceValuePersonal(guid,"SCR_ArcPB",0)`。
- **`Level` 在 `DamageBonus(...)` 里可用**（元素掌控 `DamageBonus(1+Level/8, X)` 实测 4 级 = 1 点，取整正确）。

### 19.3 分工规律

| 变量 | 能用的位置 |
|---|---|
| `Level` | `DamageBonus(...)` 等数值表达式；**不能**用于 `SpellSaveDC(...)`、`ActionResource(...)` |
| `ProficiencyBonus` | `DamageBonus(...)`、`RollBonus(...)`（原版先例）；`SpellSaveDC` / `ActionResource` 里不行 |
| `CharacterLevelGreaterThan(n)` | 被动 `Boosts` 的 IF 条件（推荐用它把等级判断交给引擎） |

### 19.4 暴击翻倍

`OnDamage` functor 的 `DealDamage` 会**被引擎按暴击自动翻倍**：写 `1d6` 暴击就是 `2d6`；自己再写 `IF(Critical):2d6` 会变成 4d6（踩过）。
