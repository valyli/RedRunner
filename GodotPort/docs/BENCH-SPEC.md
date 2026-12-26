# EXP-0078 RedRunner 两个版本共用的跑测模式规格

Unity 原版和 Godot 迁移版都按这一份实现，字段名、时间表、判定一字不差，`tools/` 下的分析脚本两边直接通用。
**跑测模式默认关**：不放配置文件时游戏和原版一样（菜单、手动玩、会死）。只有读到配置且 `bench=1` 才进跑测。

## 1. 包和配置

| | Unity | Godot |
|---|---|---|
| 包名 | `com.aiqa.enginecmp.redrunner.unity` | `com.aiqa.enginecmp.redrunner.godot` |
| 配置文件 | 外部 files 目录 `bench.txt`（`Application.persistentDataPath`；Linux 上环境变量 `BENCH_OUT` 指的目录） | 外部 files 目录 `bench/bench.cfg`（Android 用 AndroidRuntime 拿 `getExternalFilesDir(null)` + `/bench/`，照 `exp/realistic-scene/godot/main.gd` 的 `_init_out_dir`；桌面上用 `BENCH_OUT` 环境变量，否则 `user://`） |
| 输出 | 同一目录 `bench.log`（一行一个 JSON）+ `shot_*.png` | 同上 |
| logcat | `Debug.Log("BENCH|" + json)`（tag Unity） | `print("BENCH|" + json)`（tag godot） |

配置是 `key=value` 文本，`[bench]` 开头一行，`;` 开头是注释。两边都要认的键：

```
[bench]
bench=1            ; 1 = 跑测模式
seed=78            ; 地形种子
warmup=15.0        ; 开跑后丢掉的秒数
seg_secs=60.0      ; 每段测量多少秒
segs=3             ; 测几段
max_fps=0          ; 0 = 跟屏幕刷新率（至少 60）；>0 = 钉死
shots=1            ; 1 = 在固定时刻截图（t_run = 5, 30, 90 秒）
quit=1             ; 跑完退出进程
```

## 2. 时间表

1. 进程起来，第一帧：打 `{"ev":"boot","epoch_ms":<墙钟毫秒>}`。
2. 开始界面真正显示出来那一帧（原版 `GameManager.Load()` 等 3 秒后 `OpenScreen(START_SCREEN)`，两边都保留这 3 秒）：打 `{"ev":"menu_ready","epoch_ms":…}`。冷启动 = 这个时间减去测试机在 `am start` 前记的时间。
3. 跑测模式：菜单出来 1 秒后自动「按」开始，走和点 Play 按钮完全相同的代码路径。打 `{"ev":"run_start"}`，之后的 `t_run` 从这里算。
4. 机器人接管（第 4 节），开始 `warmup` 秒后依次测 `segs` 段，每段打一个 `seg` 事件（第 5 节）。
5. `t_run = 60` 秒那一帧打一次 `{"ev":"t60", "dist":…, "coins":…, "jumps":…, "falls":…, "hits":…}`（G2 玩法对齐）。每 10 秒打一次 `tick`（字段同 t60 + `x`、`y`、`vx`）。
6. 测完打 `{"ev":"done", …同 t60 字段（全程累计）}`，`quit=1` 就退出。

每个事件都带 `"t"`（引擎启动后的秒数）和 `"t_run"`（开跑后的秒数，开跑前为 -1）。

## 3. 确定性：地形种子

原版用 `Random.Range` / `Random.value`，而且背景层每帧都掷一次 `Random.Range(0,2)`，序列和帧率有关。跑测模式下：

- 两边各写一个**一模一样的** 32 位整数伪随机数：mulberry32（JS 里常见那个；C# 用 `uint`，GDScript 用 `& 0xFFFFFFFF` 截断，要逐位一致）。`next01()` 返回 `[0,1)` 的浮点数，`range(a,b)` = `a + (b-a)*next01()`，整数 `range(a,b)` = `a + floor((b-a)*next01())`。
- 三个独立流：**地形块**（`seed`）、**背景层**（`seed+1`）、**箱子掉金币**（`seed+2`）。
- 地形块的 `ChooseFrom` 只用地形块流，所以同一个种子下两边生成的块序列一样（这一条要能核对：每生成一个主地形块打 `{"ev":"block","i":序号,"name":预制体名,"x":起点}`，只打前 60 个）。
- 背景层：跑测模式下去掉「每帧掷一次决定这帧生不生」，改成每帧都试（背景只影响画面，不影响玩法）；宽度用背景流。
- 音效随机挑、`UIImageRandom` 仍用引擎自带随机（不影响玩法）。
- 用自写随机数后，生成块的总数、种类分布和原版统计上一样（权重、首中尾计数逻辑照抄）。

## 4. 机器人 + 不会死

**输入**：跑测模式下 RedCharacter 不读虚拟摇杆 / 键盘，改读机器人给的 `horizontal`（固定 1.0 = 一直往右）和 `jump_down`（这一帧按下跳）。走原来的 `Move()` / `Jump()`，速度、平滑、跳跃力都用原版参数。

**跳的规则**（每个物理帧判断一次，只在着地时）：
- 前方有坑：从角色脚下往前 `1.2` 个单位的点往下射线 `3` 个单位，打不到 Ground 层 → 跳。
- 前方有挡路：从角色身体中心（脚下往上 `0.5`）往前射线 `1.0` 个单位，打到 Ground 层或敌人（Spike / Saw / Mace / Water 的碰撞体）→ 跳。
- 卡住：横向速度 < `0.5` 持续 `0.3` 秒 → 跳。
- 两次跳之间至少 `0.25` 秒。
（数字是 Unity 单位；Godot 版换算成像素时按原版 100 像素 = 1 单位，射线长度一样换算。）

**不会死**：
- 刺、锯、狼牙棒、眼睛这类「碰到就死」的：不死，`hits += 1`，同一个敌人 1 秒内只算一次；不放血粒子、不进死亡流程。
- 掉水里或 `y < 0`：不死，`falls += 1`，按原版 `RespawnCharacter` 的位置（当前块左上 +1.28, +2.56）放回去，速度清零。
- 原版 `Die()` 里的其余逻辑跑测时都跳过；非跑测模式照旧。

**统计**：`dist` = 角色 x − 开跑时的 x（原版分数就是 x，单位用 Unity 单位；Godot 除以 100），`coins` = 本局捡到的金币（含箱子掉的），`jumps` = 实际起跳次数（`Jump()` 里真正给了向上速度的才算）。

## 5. seg 事件（性能）

```
{"ev":"seg","name":"run1","frames":N,"secs":60,"fps":N/secs,
 "ft_p50":…,"ft_p90":…,"ft_p99":…,          // 帧间隔（毫秒），每帧记一次 delta
 "main_p50":…,"main_p90":…,                 // 主线程每帧时间（毫秒）
 "gpu_p50":…,"gpu_p90":…,"gpu_n":…,         // 拿得到就填，拿不到 -1
 "jank":帧间隔 > 2×目标帧间隔 的帧数,
 "nodes":场景里活着的对象数, "dist":…, "coins":…}
```

- Unity：帧间隔用 `Time.unscaledDeltaTime`；主线程用 `FrameTimingManager` 的 `cpuMainThreadFrameTime`（Player Settings 打开 Frame Timing Stats）；GPU 用 `gpuFrameTime`。照抄 `exp/realistic-scene/unity/Assets/Scripts/Bench.cs` 的 `Segment()` / `Pct()` 写法。
- Godot：帧间隔用 `_process` 的 delta；主线程 = `Performance.TIME_PROCESS + Performance.TIME_PHYSICS_PROCESS`（秒 → 毫秒）再加 `RenderingServer.get_frame_setup_time_cpu()`；GPU 用 `viewport_get_measured_render_time_gpu`（要先 `viewport_set_measure_render_time(true)`）。照抄 `exp/realistic-scene/godot/main.gd`。
- 百分位：排好序取 `index = int(q*(n-1))`，两边一样。
- `start` 事件写引擎版本、渲染器、分辨率、刷新率、目标帧率、机型、包是 debug 还是 release。

帧率：`max_fps=0` 时两边都把目标帧率设成 `max(60, 屏幕刷新率)`；Unity `vSyncCount=0` + `targetFrameRate`，Godot `vsync` 开 + `max_fps=0`（和以前几个实验一样）。

## 6. 截图

`shots=1` 时在 `t_run = 5 / 30 / 90` 秒截游戏画面存 `shot_t05.png` 等（只用于对照画面、不计入性能段——截图那一帧所在的段照常测，事件里加 `"shot":true` 标记）。

## 7. 内存、包体、启动（测试机侧，不用游戏做）

- PSS：测试机在开跑后 120 秒左右 `dumpsys meminfo <包名>` 取 TOTAL PSS。
- 包体：APK 文件大小；两边都是 release、arm64-v8a 单架构。
- 冷启动：`menu_ready.epoch_ms − 测试机 am start 前的毫秒时间`，每次运行前 `am force-stop`。

## 8. 补充规则（12/23 Unity 版实现时定下，Godot 版必须照做）

正文在 `redrunner-unity-bench/BENCH-CHANGES.md` 第 3 节，这里是要点：

1. **只在要生成块的那一帧掷地形随机数**：`lastBlock != null` 且 `currentX + lastBlock.Width >= 角色x + 100` 的帧直接跳过，不掷（否则块序列随帧率变）。背景层（范围 200）每帧都试，按层序号 0..n-1 依次用同一个背景流。
2. `block` 事件 `i` 从 0 开始，`x` = 块起点，`name` = 原版预制体名（如 `Start`、`Middle 3`）。
3. 配置里 `;` 后面当行尾注释，`[` 开头的行跳过。
4. `menu_ready` = 开始界面第一次 IsOpen 的那一帧；自动开始 = 调 Play 按钮同一个监听。
5. 「脚下」= 角色碰撞体包围盒底边中点，「身体中心」= 脚下 +0.5。坑射线只认 Ground 层非触发器；挡路射线认所有层含触发器（水是触发器），跳过角色自身；命中 Ground 非触发器或带 Enemy 组件的物体（含父物体）算挡路。
6. **落水 / y<0**：按原版 RespawnCharacter 放回（当前块 +1.28, +2.56，速度清零）；找不到所在块就放回最后着地点 +2.56。放回后若正下方 5 单位内没有 Ground，往前 0～60 单位找落脚点（同第 7 条的找法）。每次打 `{"ev":"fall","x","y","to_x","to_y"}`。
7. **卡住跳过**：每个物理帧记「最远 x」；连续 3 秒最远 x 没再前进 1 单位 → 从 x+2 到 x+40 每隔 1 单位从 y=80 往下打 100 长射线（Ground 非触发器），第一个命中点往上 1.0 为新位置，瞬移、速度清零，`skips += 1`，打 `{"ev":"skip","from_x","to_x","to_y"}`。tick / t60 / done 都加 `skips` 字段。（Middle 6/9/11/14/15 有只往右过不去的竖井。）
8. `coins` = 开跑后金币增量（不是存档累计值）。
9. 跑测模式下不出水花、不压扁角色（纯视觉）。

Unity Linux 参考值（seed=78，第 3 次）：60 秒 dist 257.4、coins 9、jumps 19、falls 1、hits 0、skips 8。

## 9. G2 物理对齐用的 trace / probe（12/23 阶段 7 加，两边一样，默认都关）

只在配置里写了才开，不写时代码不建对象、不跑，不影响性能和玩法。Unity 在 `Assets/Scripts/Bench/BenchPhys.cs`（BenchBot.FixedUpdate 开头调），Godot 在 `scripts/bench/bench.gd` 的「trace / probe」一节（`_physics_process` 开头调）。

```
trace=1            ; 每个物理帧往 bench.log 同目录写 trace.log
trace_secs=25      ; 只记开跑后前多少秒
probe=1            ; 不跑机器人规则，改做三项物理实测，打一个 probe 事件后 done 退出
probe_x=28.6       ; probe 起点（Unity 单位）：Start 块 GrassMid 平地左端
probe_y=3.5
```

**trace.log**：一行一个物理帧，在这一帧的机器人判断和物理步之前记（Unity = FixedUpdate 开头，Godot = `_physics_process` 开头）：

```
{"ev":"tr","f":物理帧序号（开跑后第一个物理帧 = 0）,"ft":f×固定步长,"t_run":真实时间,"uf":开跑后的渲染帧数,
 "x","y":刚体物理位置（Unity Rigidbody2D.position；Godot 物理服务器里的位置，都不是插值后的画面位置）,
 "vx","vy":刚体速度,"g":GroundCheck.IsGrounded（上一渲染帧算的）,
 "under":脚下碰撞体所在物体名（包围盒底边中点上方 0.05 往下 0.3 的射线，只认 Ground 层非触发器，没打到是 "-"）,
 "rs":m_CurrentRunSpeed,"sv":m_CurrentSmoothVelocity（RedCharacter 每渲染帧 SmoothDamp 的状态）,"jr":有没有还没执行的跳}
```

两边按 `f` 对齐比较：`tools/trace_cmp.py <A>/trace.log <B>/trace.log [阈值]`。

对齐方法：两边各自先去掉开头 vx = 0 的帧（开跑后第一个物理帧时 `RedCharacter.Update` 可能还没设上速度，哪一帧先到取决于渲染帧和物理帧的相位，Godot 实测常多 1 帧），从第一次 vx > 0 的帧起按序号一一对应，脚本会打「开头去掉 vx=0 的帧：A n 帧，B m 帧」。之后打每 50 帧（1 秒）一行的 Δx / Δvx，和第一个 |Δx| 或 |Δy| 超过阈值（默认 0.05）的帧前后 ±8 帧的明细（x、y、vx、vy、g、under、rs、sv、jr、uf）。`uf` 不参与对齐，只用来看两边渲染帧和物理帧的相位是不是一样。

**probe**：按物理步数做，不看时间：
1. 把角色放到 (`probe_x`, `probe_y`)、速度清零（开跑处到这里有坑和坡，3 秒跑不完平地），`horizontal=0` 等着地且 |vx|、|vy| < 0.01 连续 25 步；
2. `horizontal=1` 跑 150 步（3 秒），这一步的 vx = `run_speed`，跑过的距离 = `run_x`；
3. `horizontal=0` 停稳 25 步，请求一次跳（走原版 `Jump()`），逐步记 y：`jump_h` = 最高点 − 起跳点 y；`air_t` = 从 vy 第一次 > 0 到落回起跳高度（在两步之间按上一步速度插值）的时间；
4. 停稳 25 步，放到起跳点上方 6 个单位、速度清零，自由下落 25 步（0.5 秒），`g = −vy / 0.5`（已含角色的 gravityScale）。

```
{"ev":"probe","run_speed","jump_h","air_t","g","run_x","fixed_dt","fps":probe 期间的渲染帧率,"gravity_scale"}
```

理论值（gravityScale 1.5 × 9.81 = 14.715，起跳速度 12）：连续积分 jump_h = 4.893、air_t = 1.631；两边都是 50 Hz 半隐式欧拉积分，离散值 jump_h = 4.773、air_t = 1.611。`run_speed` 没有物理上的理论值：它是原版 RedCharacter 每渲染帧读物理 |vx| 做 SmoothDamp（4.5 → 9，平滑时间 5 秒）的结果，和帧率有关。

**哪些按渲染帧、哪些按物理帧**（阶段 7 核对；两边实现一致，第 4 节没写的在这里补上）：

| 项 | 在哪一帧 | 说明 |
|---|---|---|
| 机器人跳的规则（坑 / 挡路 / 卡住 / 最小间隔）、卡住跳过 | 物理帧（FixedUpdate / `_physics_process`） | 和第 4 节一致 |
| 机器人的跳真正执行 | 渲染帧 | 机器人只是「按下」，原版 `RedCharacter.Update` 里 `GetButtonDown("Jump")` 那一句改读 `ConsumeBotJump()`，所以起跳在下一个渲染帧、还要那一帧 `IsGrounded` 为真 |
| `GroundCheck.IsGrounded` | 渲染帧 | 原版 `GroundCheck.Update` 里打射线；机器人在物理帧读的是上一渲染帧的结果 |
| 跑速 SmoothDamp、`Move()` 设 vx | 渲染帧 | 原版 `RedCharacter.Update`，用 `Time.deltaTime`；读的是物理 |vx|，所以落地、撞墙丢的速度会一直影响后面的加速 |
| y < 0 掉落放回 | 渲染帧 | 原版 `RedCharacter.Update` |
| tick / t60 / seg、dist | 渲染帧 | `t_run` 按真实时间；dist 用 `transform.position`（Unity 开了插值，和物理位置最多差一步） |

所以 G2 两边要在同样的稳定帧率下比（本机：Unity Linux `-batchmode -nographics`、Godot `--headless`，都钉 `max_fps=60`；真机两边都 60 fps）。

**开跑相位 `start_phase`**（阶段 7 加，只有 Godot 有这个键，默认 1 = 开；写 `start_phase=0` 关掉）：

```
start_phase=1      ; Godot：等本帧物理步之后的累计比例在 [1/6, 1/3) 再按 Play
```

原因：两边开跑前都是 `timeScale = 0`（Godot `Engine.time_scale = 0`），按下 Play 后恢复成 1。
- Unity 在 timeScale = 0 时固定步长的累计时间是冻住的，恢复后的「这一帧走几个物理步」序列每次都一样。Unity 实测 7 次（t1～t3、L1、p1～p3）开跑第一个物理帧都是 vx = 0 的帧 0 个、vy = −0.294、sv ≈ 0.012。
- Godot 在 time_scale = 0 时物理帧还在按真实时间走，按下那一刻的累计比例每次不同，开跑后前几帧的物理步序列也就不同。实测这会让第一帧的 SmoothDamp 状态 `sv` 是 0 或 0.010，几秒后起跳差一帧、撞上斜坡拐角，结果整局分岔。

所以 Godot 每个渲染帧读 `Engine.get_physics_interpolation_fraction()`，等它落在 [1/6, 1/3) 才按 Play。60 fps 渲染、50 Hz 物理时，每帧这个比例变化 +5/6（取模 1），每 6 帧必有一帧落在这个区间，最多晚 0.1 秒。按下后的帧序列和 Unity 实测一致：下一帧走 1 个物理步、再下一帧不走、再下一帧走。

这是测试工具（按 Play 的时机），不是机器人规则，也不改游戏逻辑。Unity 不用改代码，它的冻结累计时间就是基准。真机上帧率不是正好 60 时，这个区间不一定能复现 Unity 的序列，真机 G2 以三次的平均值为准。

**诊断用：Godot `--fixed-fps 60`**（`GODOT_ARGS="--fixed-fps 60" tools/headless_batch.sh ...`）：每帧 delta 固定 1/60，用来区分「帧时间抖动」和「引擎差异」，不出 G2 结果。原因是它不再限帧（本机约 600 fps），游戏时间比真实时间快，按真实时间算的 t60 没有意义，只能用 trace 按物理帧序号比。阶段 7 实测：三次逐位相同；和 Unity batchmode 对比，前 30 秒（f1500）x 相差 0.002、跳跃数一样。
