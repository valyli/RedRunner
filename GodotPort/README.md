# RedRunner：Unity → Godot 4.8 迁移（AI 完成）

> English summary: this branch adds a Godot 4.8 port of RedRunner, produced by an AI agent from the Unity
> project in this repo (no hand-written code), plus the converter and the tools used to compare the two
> engines on Android phones. The Unity project at the repo root is kept and only gained an opt-in bench mode.

## 目录

| 位置 | 是什么 |
|---|---|
| 仓库根目录 | Unity 原版工程（升级到 6000.7.1f1、改成文本序列化，加了默认关闭的跑测模式；音效换成合成替身） |
| `Godot/` | 迁移后的 Godot 4.8 工程（GDScript、2D、100 像素 = 1 Unity 单位） |
| `GodotPort/u2g/` | Unity 文本 YAML → Godot 转换工具（场景、预制体、动画、状态机、物理 / 标签设置、资源） |
| `GodotPort/tools/` | 包体对齐、内存、GPU 分析、两边结果比对用的脚本（按实验时的目录写的路径，用前要改） |
| `GodotPort/docs/` | 跑测规格 `BENCH-SPEC.md`、67 项功能对照表 `FEATURES.md`、Unity 侧改动清单 `BENCH-CHANGES.md` |

提交历史就是迁移过程：

1. Unity 升级 + 文本序列化（转换工具要读 YAML）
2. Unity 加跑测模式（种子固定的规则机器人，两边地形和跳跃一致）
3. Godot 第一版：转换工具 + AI 逐行移植 C# 脚本 + Unity 兼容层 `Godot/scripts/u/`
4. Godot 优化版：包体、内存、手机 GPU / CPU 优化（每项都能单独关掉做对照）

想看第一版和优化版差在哪：`git diff <第 3 个提交> <第 4 个提交> -- Godot/`。

## 打开和运行

1. 用 Godot 4.8 打开 `Godot/project.godot`，第一次打开会导入资源（会补 uid，属正常）。
2. 直接运行是正常游戏（菜单、手动玩、会死）。跑测模式只在找到 `bench/bench.cfg` 且 `bench=1` 时打开，见 `docs/BENCH-SPEC.md`。
3. 重新转换（可选）：`python3 GodotPort/u2g/convert.py`，默认读仓库根目录的 Unity 工程、写进 `Godot/`；也可以用环境变量 `U2G_UNITY` / `U2G_GODOT` 指到别处。

## 出安卓包

- **渲染器**：工程默认是 Mobile（Vulkan）。手机对比用的是 **Compatibility（OpenGL ES 3）**，在中低端机上更快：把 `project.godot` 里 `[rendering]` 的两行 `rendering_method` 改成 `"gl_compatibility"`。
- **引擎**：官方 4.8 模板就能跑。粒子贴合轮廓（`CPUParticles2D.fill_polygon`）要用打了补丁的引擎，补丁在 <https://github.com/valyli/godot/tree/4.8-mobile-patches>；原版引擎没有这个属性会自动跳过。同一分支还带两个兼容渲染器补丁（一帧各画布层共用一块数据缓冲、粒子数据轮换上传），`project.godot` 里已经打开（`gl_compatibility/exp0078_*`），原版引擎不认会忽略。动画器（`scripts/u/u_animator.gd`）每帧的核心在那个分支里另写成了 C++ 模块（`UAnimatorCore`），引擎里有这个类就自动用，没有就走原来的 GDScript，项目设置 `u/anim_native=false` 可以强制走 GDScript。说明和实测见那个分支的 `MOBILE_PATCHES.md`「2D 游戏补丁」。
- **按游戏裁剪的模板**（可选，`.so` 63 → 31.5 MB）：

  ```bash
  scons platform=android target=template_release arch=arm64 generate_apk=yes production=yes \
    modules_enabled_by_default=no module_gdscript_enabled=yes module_godot_physics_2d_enabled=yes \
    module_freetype_enabled=yes module_text_server_fb_enabled=yes module_ogg_enabled=yes \
    module_vorbis_enabled=yes module_mp3_enabled=yes module_webp_enabled=yes \
    disable_3d=yes disable_physics_3d=yes disable_navigation_2d=yes disable_navigation_3d=yes disable_xr=yes \
    rendering_device=no vulkan=no swappy=no
  ```

  只写 `vulkan=no` 会留下没有驱动的 RenderingDevice，4.8 安卓编不过，所以要连 `rendering_device=no` 一起写；`production=yes` 下没有 Vulkan 也要写 `swappy=no`。

## 对比结果（截至 2026-12-27，四台安卓手机）

| 项目 | 结果 |
|---|---|
| 功能一致 | 67 项里 64 项实测一致（95.5%），其余 3 项有小差异，写在 `FEATURES.md` |
| 帧率 | 四台和 Unity 持平；最弱那台（Mali-G57）59.7 对 59.8 帧（−0.2%） |
| 内存（PSS） | Unity 的 0.80～1.05 倍；默认打开直接画到屏幕后（要引擎补丁），四台是 0.60～1.00 倍 |
| 包体 | Unity 的 0.69 倍 |
| 冷启动 | Unity（关掉启动画面后）的 0.86～0.98 倍 |
| CPU | 整个进程：打开兼容渲染器补丁、动画器和粒子碰撞写成 C++、直接画到屏幕、图片换精简着色器后，四台都比 Unity 少（Mali-G57 76.9% 对 81.7%，Mali-G68 83.1% 对 97.7%，Snapdragon 8 Elite 24.1% 对 40.0%，Adreno 710 46.4% 对 79.7%）；渲染主线程比 Unity：Mali-G57 +8.4%（两次 +7.9%、+8.9%），Mali-G68 −6%，Snapdragon 8 Elite −2%，Adreno 710 −19% |
| 图形内存 | 打开两个补丁后 Mali-G57 137 MiB 对 Unity 221 MiB、Snapdragon 8 Elite 121 对 186 MiB；再开直接画到屏幕后 120 对 223、97 对 186 MiB |

## 许可

RedRunner 原作者 Bayat Games，按 MIT 许可开源（见 `LICENSE`，素材另有署名要求的以原仓库说明为准）。迁移代码沿用 MIT。
原版音效许可不明，所以这个分支两边都换成了 `GodotPort/tools/synth_audio.py` 合成的替身音（文件名、时长和原版对应）。
