# RedRunner Unity → Godot 4.8 功能对照表（EXP-0078）

状态：✅ 等效　⚠️ 有差异（写明差异）　❌ 没做（写明原因）
Godot 工程：`redrunner-godot/`（GDScript、2D、默认 Mobile 渲染器，100 像素 = 1 Unity 单位）。
"验证"一列：跑测 = 跑测模式日志（`runs/godot-host-3`、`runs/godot-headless-1`）；巡检 = 界面巡检截图（`runs/godot-host-ui`，真鼠标点按钮）；
自测 = 无界面自测脚本；对照 = 逐行对照 C# 移植、没有单独跑到。
自动检查 G1-diff #n = G1 场景测试（阶段 9）：Unity 6 和 Godot 跑同一套场景脚本（`redrunner-unity-bench/Assets/Scripts/Bench/BenchG1.cs` / `redrunner-godot/scripts/bench/g1_scenes.gd`），各写一份 `runs/g1/{unity,godot}/<场景>/g1.log`，`tools/g1/g1_diff.py` 逐项比对，结果在 `runs/g1/G1-diff.md` 第 #n 节；对照图 = `runs/g1/side-by-side/<名>.png`（左 Unity、右 Godot）。Godot 两种都跑：编辑器 `runs/g1/godot/`（比对 `runs/g1/G1-diff.md`），release 模板 + etc2_astc 导出包（和安卓包同一模板）`runs/g1/godot-rel/`（比对 `runs/g1/rel-check/G1-diff.md`）。
**阶段 9 实测找到 5 处只读代码判 ✅ 时漏掉的移植 bug**（#13、#23～#25、#28、#41、#43、#45、#47 原来都是 ✅/对照，修复前实测不一致；第 5 处只在 release 模板 / 安卓包里出现），都已修，见 runs/godot-port-log.md 阶段 9。
**证据类型**（阶段 9 起每项都要有实测证据；67 项里只读代码 0 项；#67 读配置 + 真机实测）：
- 自动检查：跑测 = `runs/godot-host-3/bench.log`、`runs/godot-headless-1/bench.log`（和 Unity 跑测同一套指标，见 BENCH-SPEC）；G1-diff #n = `runs/g1/G1-diff.md`；自测 = `redrunner-godot/scripts/u/test_rng.gd`、`test_ps_collide.gd`；转换统计 = `tools/u2g/` 转换输出。
- 截图：巡检 = `runs/g1/side-by-side/ui_tour_{start,ingame,pause,death,end,restart}.png`（左 Unity 6、右 Godot 4.8，同一页面顺序；Godot 原图 `runs/godot-host-ui/`）；G1 对照图 = `runs/g1/side-by-side/g1_*.png`。
- 读配置 + 真机：#67（manifest 方向值对照 + p3 竖屏真机）。

## 统计

共 67 项：✅ 64 项（95.5%），⚠️ 3 项，❌ 0 项。（检查点时 63/67 = 94.0%；12/24 p3 把 #67 屏幕方向改成和原版一致并真机确认。）

| ⚠️ 项 | 差异 |
|---|---|
| 6 动画 1D 混合树 | 取离参数最近的子动画（0.1 秒过渡），不按权重混两条动画；只在待机↔跑步加速的约半秒里看得出。动画事件（脚步声、烟尘）按 Unity 规则补发：权重 > 0 的子动画都发、过渡期间旧状态也发（阶段 9 修，G1-diff #13） |
| 63 跑步 / 跳跃烟尘 | Velocity over Lifetime 模块没转：跑步烟少了慢慢上飘（0→1 米/秒），跳跃烟少了 ±1.5 米/秒的随机横向速度 |
| 64 粒子发射细节 | 爆发数量 [最小,最大] 取平均固定值；圆形发射的方向和出生位置不相关；狼牙棒的 3D 圆锥按 2D 扇形 |

## 对照表

| # | 功能 | Unity 位置 | Godot 做法 | 状态 | 验证 |
|---|---|---|---|---|---|
| **角色** ||||||
| 1 | 左右移动（加速度、最大速度、空中可控） | `Characters/RedCharacter.cs` Move | `RedCharacter.gd` Move；刚体速度经 `U.vel / U.set_vel`（从物理服务器直接状态读，绕开 4.8 缓存不同步） | ✅ | 跑测 |
| 2 | 跳跃（只能在地面、冲量跳） | RedCharacter.Jump | 同名函数；`U.add_impulse` | ✅ | 跑测（jumps） |
| 3 | 翻滚 Roll（Shift / S） | RedCharacter.Roll | 同名函数 + 动画触发器 | ✅ | 自动检查 G1-diff #3（场景 basic）：两边都翻 2 次（0.5 秒那次被 0.8 秒冷却挡掉）、每次约 0.4 秒、最大速度 8、位移 6.4 / 6.72 |
| 4 | 地面检测 | `Utilities/GroundCheck.cs` | `GroundCheck.gd`，射线 `U.raycast`（Unity 单位、y 向上） | ✅ | 跑测 |
| 5 | 动画状态机（参数、触发器、转换条件、退出时间、过渡时长、任意状态） | `Animations/**/*.controller` | `tools/u2g/anim_conv.py` 转成 JSON + AnimationPlayer 动画库，运行时 `scripts/u/u_animator.gd` 解释 | ✅ | 跑测 + 巡检 |
| 6 | 1D 混合树（Move / Jump / Fall / Fighting） | RedRunner.controller | 取最近的子动画，带子动画的时间缩放 | ⚠️ 见上 | 巡检 |
| 7 | 动画事件（脚步声、跑步烟尘） | 动画片段里的 AnimationEvent | 转成 AnimationPlayer 方法轨道，调到组件同名方法 | ✅ | 跑测 + 自动检查 G1-diff #13 / #41 / #47：脚步声、烟尘、窗口 Opened/Closed、金币图标粒子都是动画事件。**原来判 ✅（跑测），阶段 9 实测发现三处丢事件 / 少事件**（交叉淡入开头的键丢了、混合树只发最近子动画、过渡期间旧状态不发），都已修（u_animator.gd） |
| 8 | 角色左右翻转 | localScale.x 取反 | `U.set_local_scale` | ✅ | 巡检 |
| 9 | 死亡后变成布娃娃（骨骼 + 铰链关节）；尖刺扎住角色（运行时建固定关节） | `Skeleton/Skeleton.cs`、`Spike.cs` + HingeJoint2D / FixedJoint2D | HingeJoint2D 转 PinJoint2D，FixedJoint2D 由脚本运行时建，`Skeleton.gd` SetActive 时切换刚体模拟（物理回调里延迟切换） | ✅ | 巡检 |
| 10 | 死亡闭眼、流血粒子 | RedCharacter.Die(blood) | 同名函数，实例化血粒子预制体 | ✅ | 巡检 + 自测 |
| 11 | 掉水里死亡 + 水花 | `Enemies/Water.cs` | `Water.gd` Kill | ✅ | 巡检（ui_death.png） |
| 12 | 重生 / 重来 | GameManager.RespawnCharacter / Reset | 同名函数；`U.ev("OnReset")` 代替 C# 静态事件 | ✅ | 跑测（fall 后回 147.2，和 Unity 一样）+ 巡检 |
| 13 | 脚步声（20 个随机）、起跳声、落地声 | AudioManager.PlayFootstepSound 等 | 同名函数；声音用 `audio-synth/Sounds` 替身 | ✅ | 自动检查 G1-diff #13（场景 basic）：整局各阶段脚步声两边相同（往左跑 1 秒 6 个、翻滚 2 个、站着 0 个），按 Footstep_1、2… 依次放；起跳 Jump、落地 Grounded_1/2。**修复前实测不一致**：往左跑 Unity 6 个 / Godot 3 个（速度 4.5～7 时混合树两个子动画都发事件），翻滚 Unity 2 个 / Godot 0 个（Move→Roll 过渡里旧混合树按速度 8 还在发事件）；改了 u_animator.gd，补发时速度 |v| < 0.01 当 0（Godot 站着时有 1e-6～3e-4 的残余速度；第一次按权重 < 1e-5 挡，开箱、等狼牙棒站着那几秒多放了 12 / 7 个脚步声；改按权重 < 0.001 挡又挡掉了速度 4.5004 时 Unity 照发的那一个）。比对加了各场景脚步声个数（8 个场景两边都相差 ≤1） |
| **地形** ||||||
| 14 | 按距离生成地形块（Start / Middle_1～14 / End，概率表） | `TerrainGeneration/TerrainGenerator.cs`、`DefaultTerrainGenerator.cs`、`Generation Settings.asset` | `TerrainGenerator.gd`；设置资源转 `.tres` | ✅ | 跑测（块序列和 Unity 逐个一致） |
| 15 | 背景块生成（远景山、云） | BackgroundBlock / 背景层设置 | 同上，走 BackgroundRng | ✅ | 巡检 |
| 16 | 走过的块销毁 | TerrainGenerator.Update | 同名逻辑，`U.destroy` | ✅ | 跑测（nodes 稳定在 ~904） |
| 17 | 种子随机（跑测模式三条 mulberry32 流） | `Bench/BenchHooks.cs` | `scripts/u/mulberry32.gd`，和 C# / Python 前 10 个数逐位一致 | ✅ | 自测 |
| 18 | 平铺 / 九宫格精灵（619 个） | SpriteRenderer DrawMode Tiled/Sliced | NinePatchRect / 平铺纹理区域 | ✅ | 巡检 |
| 19 | 碰撞盒自动跟随平铺尺寸（Auto Tiling，249 个） | BoxCollider2D m_AutoTiling | 转换时按 精灵尺寸 − 原始尺寸 加到盒子上、按 pivot 挪中心 | ✅ | 跑测（不再穿地） |
| 20 | 层碰撞矩阵、物理材质（零摩擦 / 草地 0.4） | ProjectSettings/Physics2DSettings | collision_layer = 1<<层、mask = 矩阵行；PhysicsMaterial | ✅ | 跑测 |
| 21 | 透视相机的视差（背景 z=60/100） | 透视相机 + 物体 z 深度 | CanvasLayer.follow_viewport_scale 按透视比例 k=9/(tan30°·(z+10))；平面层平移比例和透视一致 | ✅ | 巡检 |
| 22 | 排序层（13 个）+ 层内顺序 | SortingLayer / sortingOrder | z_index = 层序 × 步长 + 顺序 | ✅ | 巡检 |
| **敌人** ||||||
| 23 | 尖刺 Spike（碰到即死、音效） | `Enemies/Spike.cs` | `Spike.gd`；静态体碰撞由 U 层补发 OnCollisionEnter2D | ✅ | 自动检查 G1-diff #23（场景 spike） + 对照图 g1_spike_death：Spike.Kill 杀死、放 Spike、死后约 1.5 秒开结束界面。**修复前实测碰不死**（U 层没登记主场景角色的接触回调），改了 u.gd |
| 24 | 锯片 Saw（旋转、碰到即死） | `Enemies/Saw.cs` | `Saw.gd` | ✅ | 自动检查 G1-diff #24（场景 saw） + 对照图 g1_saw_death：Saw.Kill 杀死、每帧转 6 度；原版锯子杀人不放死亡音效，两边一样。**修复前实测碰不死**（同 #23） |
| 25 | 狼牙棒 Mace（路径往复、砸地震屏、笑脸动画、音效、烟尘） | `Enemies/Mace.cs` | `Mace.gd` + PathFollower + CameraControl.Shake | ✅ | 自动检查 G1-diff #25（场景 mace） + 对照图 g1_mace_death：砸地放 Mace Slam 2、Mace.Kill 杀死、切 Smile、角色压扁到 0.8。**修复前实测碰不死、砸地没声音**（同 #23；多边形碰撞体的运动学接触没报），改了 u.gd |
| 26 | 眼睛 Eye（瞳孔跟着角色） | `Enemies/Eye.cs` | `Eye.gd` | ✅ | 巡检 |
| 27 | 路径移动 PathFollower / PathDefinition | `Utilities/PathFollower.cs` 等 | 同名脚本，路径点转子节点 | ✅ | 自动检查 G1-diff #27（场景 mace）：狼牙棒 4 秒内 y 3.15～10.24 两边一样，逐 0.25 秒采样最大差 0.22 |
| 28 | 敌人通用（Kill 接口） | `Enemies/Enemy.cs` | `Enemy.gd` 基类 | ✅ | 自动检查 G1-diff #28（场景 spike / saw / mace / water）：三种敌人各由自己的 Kill 杀死，掉水走 Water.Kill、放水花；死亡位置两边差 ≤0.65。**修复前实测三种敌人都碰不死**（同 #23） |
| **收集物** ||||||
| 29 | 金币（触发拾取、计数、音效、星星粒子） | `Collectables/Coin.cs` | `Coin.gd`；Area2D 触发由 U 层转 OnTriggerEnter2D | ✅ | 跑测（coins） |
| 30 | 金币碰撞盒圆角（edgeRadius，75 个） | BoxCollider2D m_EdgeRadius | 转换时生成凸多边形（四角各 8 段圆弧），形状和 Box2D 一样 | ✅ | 转换统计 |
| 31 | 带刚体的金币（宝箱弹出） | `Collectables/CoinRigidbody2D.cs` | `CoinRigidbody2D.gd` | ✅ | 自动检查 G1-diff #31（场景 chest） + 对照图 g1_chest_coins：弹出 5 个（同一随机流），质量 / 重力倍数一样，0.1 秒后速度两边最大差 0.04 |
| 32 | 宝箱（打开动画、弹出金币、音效） | `Collectables/Chest.cs` | `Chest.gd` | ✅ | 自动检查 G1-diff #32（场景 chest） + 对照图 g1_chest_coins：箱子打开（Open=true）、放 Chest 音效 |
| 33 | 对象池 | `ObjectPool/ObjectPool.cs` | `ObjectPool.gd` | ✅ | 自动检查 G1-diff #33（场景 chest）：池 20 个、弹出 5 个后剩 15；Unity 那局自然接到 1 个、t4 回池（16）；Godot 那局落点没碰到角色，加了只在 Godot 跑的补测（把角色放到剩下的金币上），捡到后同样回池 |
| **相机** ||||||
| 34 | 相机跟随（平滑、限定范围） | `Utilities/CameraController.cs` | `CameraController.gd` + `u_camera.gd`（正交尺寸 → 缩放） | ✅ | 巡检 |
| 35 | 相机震动 | `CameraControl.cs` Shake | `CameraControl.gd` | ✅ | 自动检查 G1-diff #35（场景 basic）：Start 里自己关掉、Shake(3,30,300) 抖 33 / 32 帧（目标点随机）、偏移在 ±3+|base| 内、抖完回原位并关掉 |
| **界面** ||||||
| 36 | 开始界面（开始、信息、帮助、退出、分享） | `UI/UIScreen/StartScreen.cs` | `StartScreen.gd`；Canvas 转 Control 树 | ✅ | 巡检（ui_start.png） |
| 37 | 游戏中界面（距离、最高分、暂停按钮） | InGameScreen.cs | `InGameScreen.gd` | ✅ | 巡检（ui_ingame.png） |
| 38 | 暂停 / 继续（timeScale 0 / 1） | PauseScreen.cs + GameManager.StopGame/ResumeGame | `U.time_scale` = Engine.time_scale | ✅ | 巡检（暂停时 0.0、继续后 1.0） |
| 39 | 结束界面（重来、回主页、退出）、死亡 3 秒后打开 | EndScreen.cs + GameManager 协程 | `EndScreen.gd`；协程 → await + 代数检查 | ✅ | 巡检（ui_end.png、ui_restart.png） |
| 40 | 加载界面 | LoadingScreen.cs | `LoadingScreen.gd` | ✅ | 巡检 |
| 41 | 弹窗（信息 / 帮助，开关动画） | `UI/UIWindow.cs` | `UIWindow.gd`，动画事件回调 Opened / Closed | ✅ | 自动检查 G1-diff #41（场景 ui）+ 对照图 g1_ui_info / g1_ui_help：信息、帮助窗都是点开→点关闭关上。**修复前实测关不掉**（交叉淡入吞掉了 Open 动画 0.0167 秒的 Opened 事件），改了 u_animator.gd。release 模板（和安卓包一样）也跑了一遍：**修复前 release 实测不一致**（导出时场景重新打包，不带 @export 的 m_OnClick 持久回调丢了），UIButton.gd 加 @export_storage 后编辑器、release 两种都一致 |
| 42 | 按钮（按下缩放动画、点击音效、Selectable 状态） | `UI/UIButton.cs` | `UIButton.gd`，Control 的 gui_input | ✅ | 巡检（真鼠标点击） |
| 43 | 按钮 UnityEvent 持久调用（9 个） | Button.onClick 序列化调用 | 转换成 [目标节点, 方法] 列表，点击时调用 | ✅ | 自动检查 G1-diff #41 / #45（场景 ui）：场景里写的持久回调（打开信息 / 帮助窗、关窗、分享面板、3 个分享按钮）点了都按原版调用。**修复前 release 实测全部不响应**：导出时场景重新打包，只留带存储标记的属性，m_OnClick 等 7 个 Selectable 字段没有 @export，丢了（编辑器里跑看不出来；安卓包也受影响）；UIButton.gd 加 @export_storage |
| 44 | 声音开关按钮 + 存档 | `UI/UISoundButton.cs` | `UISoundButton.gd` | ✅ | 自动检查 G1-diff #44（场景 ui / exit / exit_check）+ 对照图 g1_ui_sound_0 / g1_ui_sound_1：点一次关（音量 0、静音图标）、再点开；原版声音开关只读不存（没有 Save），重开回到开，两边一样 |
| 45 | 分享按钮（Twitter / G+ / Facebook） | `UI/UIShareButtons.cs` + GameManager.Share | `OS.shell_open(网址)`（照要求只打开网址） | ✅ | 自动检查 G1-diff #45（场景 ui）+ 对照图 g1_ui_share：3 个按钮拼出的网址两边逐字相同；分享面板点一下 Open、再点 Close（G1 时只记网址、不开浏览器）。release 模板（和安卓包一样）也跑了一遍：**修复前 release 实测不一致**（导出时场景重新打包，不带 @export 的 m_OnClick 持久回调丢了），UIButton.gd 加 @export_storage 后编辑器、release 两种都一致 |
| 46 | 分数 / 最高分 / 金币文字（"m" 单位、数字变化） | UIScoreText / UIHighScoreText / UICoinText | 同名脚本，Label | ✅ | 巡检 |
| 47 | 金币图标动画 + 界面粒子 | UICoinImage.cs | `UICoinImage.gd` | ✅ | 自动检查 G1-diff #47（场景 ui / chest）：原版场景里 UICoinImage 组件是关着的，捡金币不播 Collect，两边一样。Collect 动画 0 秒的 PlayParticleSystem 也在交叉淡入吞事件那个 bug 里，一起修了（原版场景看不到）。release 模板实测：**修复前 release 里这个组件是开着的**（场景写的 enabled = false 导出后丢了，UICoinText 同样），u_behaviour.gd 的 enabled 加 @export_storage 后两种都一致 |
| 48 | 随机图片 | UIImageRandom.cs | `UIImageRandom.gd` | ✅ | 自动检查 G1-diff #48（9 个场景各启动一次）：候选 4 个的颜色 / 透明度 / 花纹两边一样，每次挑到的都在候选里 |
| 49 | Canvas Scaler（按参考分辨率缩放界面） | CanvasScaler | `scripts/u/ui/canvas_scaler.gd` | ✅ | 巡检（2340×1080） |
| 50 | 锚点 / RectTransform 布局、Content Size Fitter | RectTransform | `u_rect.gd`、`content_size_fitter.gd` | ✅ | 巡检 |
| 51 | Canvas Group（透明度、可交互、挡射线） | CanvasGroup | `canvas_group.gd` | ✅ | 巡检 |
| 52 | 文字阴影 Shadow（21 个）、Baloo 字体 | Shadow 组件、TTF | 阴影转偏移的副本节点；字体直接导入 | ✅ | 巡检 |
| 53 | 背景模糊材质（暂停 / 结束界面） | UI Blur 材质 | `scripts/u/ui/ui_blur.gdshader` | ✅ | 巡检（ui_pause.png、ui_end.png） |
| 54 | 自定义鼠标光标 | UIManager.Update | `Input.set_custom_mouse_cursor`（读源 PNG） | ✅ | 巡检 |
| **声音** ||||||
| 55 | 背景音乐循环 | AudioManager.PlayMusic | AudioStreamPlayer 循环 | ✅ | 自动检查 G1-diff #55（场景 basic）：原版场景和 Audio Manager 预制体里 m_MusicClip 都是空的，PlayMusic 不出声；两边片段空、循环、不在放、音量 0.06 都一样 |
| 56 | 音效（金币、宝箱、水花、狼牙棒、尖刺、点击） | AudioManager.Play*Sound | 同名函数；替身声音 | ✅ | 自动检查 G1-diff #56（8 个场景）：AudioManager 每个音效槽两边是同一个片段；放过的音效种类两边相同；点按钮放 Click |
| 57 | 2D / 3D 音源（按 spatialBlend 和距离衰减） | AudioSource | 2D → AudioStreamPlayer，3D → AudioStreamPlayer2D（84 个） | ✅ | 转换统计 |
| 58 | 全局静音 | AudioListener.volume | `U.set_listener_volume`（Master 总线） | ✅ | 自动检查 G1-diff #58（场景 ui）：关声音 = 全局音量 0，开 = 1 |
| **系统** ||||||
| 59 | 存档（金币、最高分、上次分数、声音开关） | SaveGameFree | `U.save_*`（ConfigFile 存 user://） | ✅ | 巡检（最高分跨局保留） |
| 60 | 退出 / 安卓返回键 / 退出时存档 | GameManager.ExitGame / OnApplicationQuit | NOTIFICATION_WM_CLOSE_REQUEST / GO_BACK_REQUEST | ✅ | 自动检查 G1-diff #60（场景 ui / exit / exit_check）：暂停界面的退出按钮原版没接回调（点了无反应）、开始界面的退出会退出；退出时存金币、上局分数、最高分，重开读到一样；Esc 第一次暂停、第二次继续；安卓返回键（GO_BACK 通知，quit_on_go_back=False）也是第一次暂停、第二次继续、不退出，和 Unity（返回键 = Esc）一样 |
| 61 | 键盘输入（Horizontal 轴、Jump、Roll；原版没有触屏按钮） | CrossPlatformInput + InputManager.asset | `U.get_axis / get_button_down`，键位照 InputManager | ✅（和原版一样没有触屏） | 巡检 |
| 62 | 生命周期 + 协程（Awake/Start/Update/LateUpdate/FixedUpdate/OnEnable/OnDisable/OnDestroy、StartCoroutine、timeScale / unscaledDeltaTime） | MonoBehaviour | `scripts/u/u_behaviour.gd` + `u.gd`；固定步长 50 Hz、最多 17 步/帧（Unity 最大时间步 0.333 秒） | ✅ | 跑测 |
| 67 | 屏幕方向 | ProjectSettings defaultScreenOrientation 4（自动旋转，横竖四个方向都允许） | project.godot `window/handheld/orientation=6`（sensor，12/24 p3 起；原来是 4 横屏两向） | ✅ | 读配置：两边 APK manifest 都是 screenOrientation=0xd（fullUser，跟系统旋转锁走；旧 Godot 包 0xb userLandscape）；真机 p3 四台：同样设备状态下两版都跑成竖屏 1080×2340（第 2～10 次），p2 里同样状态 Unity 竖屏、旧 Godot 横屏 |
| **粒子** ||||||
| 63 | 跑步 / 跳跃烟尘 | RedRunner.prefab 粒子 | CPUParticles2D | ⚠️ 见上 | 巡检 |
| 64 | 粒子发射细节（爆发数量、圆形 / 圆锥形状） | 98 个 ParticleSystem | `tools/u2g/particles.py` → CPUParticles2D | ⚠️ 见上 | 转换统计 |
| 65 | 粒子碰撞（金币 / 宝箱星星碰角色，水花、血碰地面；82 个） | ParticleSystem Collision 模块（World, 2D） | `scripts/u/u_ps_collide.gd` 脚本模拟：物理射线、层掩码照 collidesWith、法向 × bounce、整体 × (1−dampen)；两种渲染器都能用 | ✅ | 自测（`test_ps_collide.gd`：粒子停在地面上、有反弹）+ 巡检 |
| **跑测 / 打包** ||||||
| 66 | BENCH-SPEC 跑测模式（配置、日志、截图、机器人、跳关、掉坑处理） | `Assets/Scripts/Bench/` | `scripts/bench/bench.gd`（自动加载 Bench） | ✅ | 跑测 |

原版里没被任何场景 / 预制体用到的脚本没移植：VolumeControl、UILastScoreText、BackgroundLayer、UtilsUI（不算功能项）。
动画 kick（右脚绕 Y 轴翻转）不在任何状态机里，只转了 z 角，不影响游戏。

## Compatibility 渲染器说明

- `build/redrunner-godot-compat.apk`（包名 `com.aiqa.enginecmp.redrunner.godot.compat`）把 `rendering_method` 和 `rendering_method.mobile` 都改成 `gl_compatibility`（OpenGL ES 3），其它完全一样。
- 本工程只用 2D：精灵、九宫格、CPUParticles2D、一个 canvas_item 模糊着色器，Compatibility 都支持；带碰撞的粒子是脚本自己画的，不依赖 GPU 粒子 / SDF，两种渲染器结果一样。
- 本机 Compatibility 跑测：已排队（`runs/godot-host-compat-1`），14:00～15:10 本机 3 个重活槽一直被别的 session 的门禁占着（进程 0% CPU 挂了 80 分钟以上），没轮到，所以没有本机 Compatibility 实测数据；Compatibility 包已出、aapt 检查通过。
- 本机 lavapipe 只能跑 Vulkan（Mobile）；Compatibility 在本机靠 xvfb 的 llvmpipe OpenGL 跑（`METHOD=gl_compatibility tools/host_run.sh ...`）。
