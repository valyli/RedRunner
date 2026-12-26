# RedRunner Unity 版：跑测模式改动清单（EXP-0078）

本目录 = `redrunner-unity-text`（6000.7.1f1 + Force Text）的副本，再加跑测模式。规格见 `../BENCH-SPEC.md`。

**总原则**：所有改动都由 `BenchHooks.On` 控制。`On` 只在启动时读到 `bench.txt` 且其中 `bench=1` 时为 true。不放配置文件时，每处钩子要么直接 return false，要么走原来那条分支，游戏和原版一样（菜单、手动玩、会死）。

## 1. 新增文件（不算改原脚本）

| 文件 | 作用 |
|---|---|
| `Assets/Scripts/Bench/BenchHooks.cs` | 总开关。`BeforeSceneLoad` 时读配置（`BENCH_OUT` 或 `persistentDataPath` 下的 `bench.txt`），建三个随机数流和常驻的 `BenchRunner`。原脚本里的钩子都调这里：SkipRoll / ChooseFrom / OnBlock / ConsumeBotJump / OnJump / Hit / Fall |
| `Assets/Scripts/Bench/BenchRandom.cs` | mulberry32，`uint` 运算。`Next01` / `Range` / `RangeInt` 按规格第 3 节实现 |
| `Assets/Scripts/Bench/BenchRunner.cs` | 时间表和测量：boot、start、menu_ready、自动按 Play、run_start、tick、t60、seg、截图、done、退出。写法照抄 `exp/realistic-scene/unity/Assets/Scripts/Bench.cs` |
| `Assets/Scripts/Bench/BenchBot.cs` | 机器人，规格第 4 节的跳跃规则，挂在角色上，在 FixedUpdate 里判断 |
| `Assets/Scripts/Bench/BenchPhys.cs` | 只是测试代码（12/23 阶段 7 加）：`trace=1` 每个物理帧记轨迹到 trace.log，`probe=1` 做物理实测（规格第 9 节）。由 BenchBot.FixedUpdate 开头调，配置里不写就不建对象。配套的小改动：BenchHooks 加 `Trace`/`Probe`/`F()`/`RequestJump()`/`JumpPending`，`BotHorizontal` 从常量 1.0 改成变量（平时一直是 1.0，只有 probe 会改）；BenchBot 加 8 行调用；BenchRunner 加 13 行（`TRunNow`、probe 做完打 done 退出）。原版游戏脚本没动 |
| `Assets/Scripts/Bench/J.cs` | 一行 JSON 拼接，复制自 realistic-scene |
| `Assets/Editor/Bench/BuildRedRunner.cs` | 无界面出包，`-executeMethod BuildRedRunner.Build -benchTarget linux\|android` |
| `Assets/Sounds/**`（34 个音频） | 换成 `../audio-synth/Sounds` 的合成音，同名覆盖，`.meta` 不变（GUID 和导入设置照旧） |

## 2. 改了原脚本的地方

一共 7 个文件、16 处，新增 45 行。每处旁边都有 `// 跑测：…（BENCH-CHANGES n）` 注释，n 对应下表。每个文件还各加了一行 `using RedRunner.Bench;`，不单独计数。

| n | 文件 | 位置 | 改法 | 不在跑测模式时 |
|---|---|---|---|---|
| 1 | `Characters/RedCharacter.cs` | `Update()` 里 `y < 0f` 时调 `Die()` | 改成 `if (!BenchHooks.Fall(this)) Die();` | `Fall` 返回 false，照常 `Die()` |
| 1 | `Enemies/Water.cs` | `Kill()` 开头 | `if (BenchHooks.Fall(target)) return;`（不死，falls+1，放回去，不出水花） | 照旧 |
| 2 | `Characters/RedCharacter.cs` | `Update()` 读输入 | `Move` 改读 `BenchHooks.BotHorizontal`（=1.0），`Jump` 键改读 `BenchHooks.ConsumeBotJump()`；Guard / Roll 加 `!BenchHooks.On &&` 条件 | 照常读 CrossPlatformInput |
| 3 | `Characters/RedCharacter.cs` | `Jump()` 着地分支里给了向上速度之后 | `BenchHooks.OnJump();`（jumps+1） | 空函数，`On` 为 false 不计数 |
| 4 | `Characters/RedCharacter.cs` | `Die(bool)` 开头 | `if (BenchHooks.On) return;` 兜底，防止漏网的死亡调用 | 照旧 |
| 5 | `TerrainGeneration/TerrainGenerator.cs` | `Generate()` 主地形的 `if` | 加条件 `&& !BenchHooks.SkipRoll(...)` | `SkipRoll` 在 `On` 为 false 时返回 false |
| 5 | `TerrainGeneration/TerrainGenerator.cs` | 三处 `ChooseFrom(Start/Middle/EndBlocks)` | 多传一个 `BenchHooks.TerrainRng` | 流对象是 null，走原版 `Random.value` |
| 5 | `TerrainGeneration/TerrainGenerator.cs` | `ChooseFrom(Block[])` 的签名 | 加可选参数 `BenchRandom benchRng = null`，不为 null 时转给 `BenchHooks.ChooseFrom` | 默认 null，照旧 |
| 6 | `TerrainGeneration/TerrainGenerator.cs` | 背景层 `Random.Range(0,2)` 决定这帧生不生 | `generate = BenchHooks.On \|\| Random.Range(0,2)==1`，再加 `SkipRoll`；`ChooseFrom` 传 `BackgroundRng` | 照旧每帧掷一次 |
| 6 | `TerrainGeneration/TerrainGenerator.cs` | `CreateBackgroundBlock` 里的宽度 `Random.Range(min,max)` | 跑测模式下用 `BackgroundRng.Range` | 照旧 |
| 7 | `TerrainGeneration/TerrainGenerator.cs` | `CreateBlock()` 末尾 | `BenchHooks.OnBlock(blockPrefab.name, position.x);`（前 60 个块打 block 事件） | 空函数 |
| 8 | `Collectables/Chest.cs` | `OnChestOpened` 的 3 处 `Random.Range`（金币个数、x 力、y 力） | 跑测模式下用 `ChestRng`（金币个数用 `RangeInt`，力用 `Range`）。阶段 9 起条件从 `BenchHooks.On` 改成 `BenchHooks.ChestRng != null`，G1 场景测试也用这个流 | 流对象是 null，照旧 |
| 9 | `Enemies/Spike.cs` | `Kill()` 开头 | `if (BenchHooks.Hit(this)) return;`（不死、不挂 FixedJoint2D、不放血；同一个敌人 1 秒内只记一次 hits） | 照旧 |
| 9 | `Enemies/Saw.cs` | `Kill()` 开头 | 同上 | 照旧 |
| 9 | `Enemies/Mace.cs` | `Kill()` 开头 | 同上（狼牙棒照常继续动） | 照旧 |
| 10 | `Enemies/Mace.cs` | `OnCollisionEnter2D` 里把角色 `scale.y` 压扁 | 外面包一层 `if (!BenchHooks.On)`。跑测模式下角色不死、不重生，压扁了会一直保持扁的 | 照旧 |

## 3. 规格没写死、这里自己定的做法（Godot 版要照着做）

1. **只在要生成块的那一帧掷随机数**（第 5、6 条的 `SkipRoll`）。原版 `Generate()` 每帧都先 `ChooseFrom` 再判断要不要生成，消耗的随机数个数和帧率有关，同一个种子在不同帧率下会得到不同的块序列。跑测模式下改成：`lastBlock != null && !(currentX + lastBlock.Width < 角色x + 生成范围)` 的帧直接跳过，不掷随机数。第一个块（lastBlock 为 null）照常生成。主地形生成范围 100，背景生成范围 200。
2. 背景层在跑测模式下每帧都试（规格第 3 节），宽度用背景流，背景层按序号 0..n-1 依次消耗同一个背景流。
3. `block` 事件的 `i` 从 0 开始，`x` = 块的起点（`CreateBlock` 的 position.x），`name` = 预制体名（例如 `Start`、`Middle 3`，以原版资源名为准）。
4. 配置文件里 `;` 后面的部分当行尾注释去掉（规格示例 `bench=1 ; 1 = 跑测模式`）；`[` 开头的行跳过。
5. `menu_ready` 取 `UIManager.GetUIScreen(START_SCREEN).IsOpen` 第一次为 true 的那一帧。自动开始是直接调用 `StartScreen.PlayButton.onClick.Invoke()`，和点按钮走同一个监听。
6. 机器人的「脚下」= 角色 `Collider2D.bounds` 底边中点，「身体中心」= 脚下往上 0.5。坑射线只认 Ground 层的非触发器碰撞体。挡路射线认所有层，包括触发器（水是触发器）；跳过角色自己的子物体。命中 Ground 层非触发器，或物体（含父物体）上有 `Enemy` 组件，就算挡路。
7. 落水 / `y<0` 时调原版 `GameManager.RespawnCharacter`（当前块位置 +1.28, +2.56，`character.Reset()` 让速度清零）。如果找不到角色所在的块（位置没变），就放回机器人记下的最后一个着地点再往上 2.56。
   **补充（规格之外）**：很多块的开头不是地面。按 Ground 碰撞体统计，16 个 Middle 里有 13 个在 x=1.28 处没有地面，有的开头就是水。所以放回之后，如果正下方 5 个单位内没有 Ground，就调用 `SurfaceAhead(x, 0..60)` 往前找落脚点。每次落水另打一个 `{"ev":"fall","x","y","to_x","to_y"}` 事件。
8. **卡住跳过（规格之外，Godot 版要照做）**：机器人只会往右，过不了要左右来回跳着爬的竖井。Middle_6 / 9 / 11 / 14 / 15 的地面最高处在 27～47，都有这种结构。第一次 93 秒长跑里，机器人在 Middle_6 的竖井底（x=204）卡了 63 秒，dist 一直停在 196.9。
    规则：每个物理帧记录「最远 x」。连续 3 秒最远 x 没有再前进 1 个单位，就从 x+2 到 x+40，每隔 1 个单位从 y=80 往下打一条 100 长的射线（只认 Ground 层非触发器）。第一个打到的点，往上 1.0 就是新位置，把角色瞬移过去、速度清零，`skips += 1`，打一个 `{"ev":"skip","from_x","to_x","to_y"}` 事件。
    tick / t60 / done 都多一个字段 `skips`。
9. `coins` = 开跑后 `GameManager.m_Coin` 的增量（原版 m_Coin 是存档里的累计值）。
10. 跑测模式下不出水花，也不压扁角色（第 2 节表里的 n=1、n=10），这些只是视觉效果，对玩法没影响。

## 4. 出包设置（`BuildRedRunner.cs`）

- 只打 `Assets/Scenes/Play.unity`。原工程 EditorBuildSettings 里登记的是不存在的 `Gooose.unity`，不动它。
- 不改：渲染管线（内置管线 + PostProcessing v2）、图形 API（Android 只有 OpenGLES3，Linux 用默认）、画质档（Fantastic）、贴图压缩、屏幕方向。
- Android 改了这几项：包名 `com.aiqa.enginecmp.redrunner.unity`；IL2CPP；只打 ARM64；release；Frame Timing Stats 打开；最低 API 不改，用升级后的 26。6000.7 支持的最低档就是 26，设得更低会被拒绝（"Minimum supported Android API level is 26"）。
- Linux64 只给打包机无界面核对用：Mono，窗口 2340x1080。

## 5. G1 场景测试钩子（阶段 9，配置 `g1=1`）

`bench.txt` 里 `g1=1`、并且不是 `bench=1` 时，`BenchHooks.G1` 为 true，同时建一个常驻的 `BenchG1`（`Assets/Scripts/Bench/BenchG1.cs`），按 `g1_scene=` 跑一个场景测试。
这时 `On` 仍是 false，上面第 2 节所有"跑测模式下不死 / 读机器人输入"的分支都不生效，游戏规则和原版一样。
只多建一个箱子流 `ChestRng = seed+2`，让金币个数和弹出力度两边可比。
没有 `bench.txt`、或没写 `g1=1` 时，下面这些钩子都不做事。

| 文件 | 位置 | G1 时 | 平时 |
|---|---|---|---|
| `AudioManager.cs` | `PlaySoundOn` 末尾 | `BenchHooks.Sound(audio, clip)` 记一笔音源名 + 片段名（照常播放） | 空函数 |
| `GameManager.cs` | `Share` | 先拼好网址再调 `BenchHooks.Share(u)`；G1 时只记网址、不开浏览器 | 返回 false，照常 `Application.OpenURL` |
| `BenchHooks.cs` | `Hit` | `On` 为 false 时多记一笔被谁杀（`kill` 事件），照常返回 false 让敌人杀人 | 照旧返回 false |
| `Chest.cs` | 见第 2 节第 8 条 | 用 `ChestRng` | 照旧 |

Godot 版对应：`scripts/bench/bench.gd`（`G1`、`Sound`、`Share`、`Hit`）、`scripts/bench/g1_scenes.gd`。
