// EXP-0078 跑测模式的总开关 + 原游戏脚本里那几处钩子调用的入口（BENCH-SPEC.md）。
// 进程起来、第一个场景加载前（RuntimeInitializeOnLoadMethod BeforeSceneLoad）读外部目录的 bench.txt：
//   Android = Application.persistentDataPath（外部 files 目录）；Linux 主机 = 环境变量 BENCH_OUT 指的目录。
// 没有这个文件、或文件里不是 bench=1，On 一直是 false，原游戏脚本里的钩子全部不生效，行为和原版一样。
// On 为 true 时建一个常驻的 BenchRunner（时间表、测量、日志），三个随机数流按 seed / seed+1 / seed+2 初始化。
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using UnityEngine;
using RedRunner.Characters;
using RedRunner.TerrainGeneration;

namespace RedRunner.Bench
{
    public static class BenchHooks
    {
        public static bool On { get; private set; }
        // g1=1：G1 功能对照场景测试（BenchG1，tools/g1/），和 bench=1 互斥；On 保持 false，游戏规则不变
        public static bool G1 { get; private set; }
        public static readonly Dictionary<string, string> Cfg = new Dictionary<string, string>();
        public static string OutDir = "";
        public static string CfgSrc = "";

        // 三个独立流（第 3 节）：地形块、背景层、箱子掉金币
        public static BenchRandom TerrainRng;
        public static BenchRandom BackgroundRng;
        public static BenchRandom ChestRng;

        // 统计（开跑后才计数）
        public static bool Running;
        public static int Jumps, Falls, Hits, Blocks, Skips;
        static readonly Dictionary<UnityEngine.Object, float> s_LastHit = new Dictionary<UnityEngine.Object, float>();

        // 机器人给 RedCharacter 的输入（第 4 节）
        // 平时固定 1.0（一直往右）；probe=1 时由 BenchProbe 按阶段改成 0 / 1（G2 物理实测，BENCH-SPEC 第 9 节）
        public static float BotHorizontal = 1f;
        static bool s_JumpDown;
        public static bool JumpPending => s_JumpDown;

        // G2 物理对齐用（BENCH-SPEC 第 9 节，默认都关）：trace=1 每个物理帧记轨迹到 trace.log；probe=1 不跑机器人，改做物理实测
        public static bool Trace, Probe;

        public static float F(string k, float def) =>
            Cfg.TryGetValue(k, out var v) && float.TryParse(v, NumberStyles.Float, CultureInfo.InvariantCulture, out var f) ? f : def;

        [RuntimeInitializeOnLoadMethod(RuntimeInitializeLoadType.BeforeSceneLoad)]
        static void Init()
        {
            On = false;
            try
            {
                OutDir = Environment.GetEnvironmentVariable("BENCH_OUT");
                if (string.IsNullOrEmpty(OutDir)) OutDir = Application.persistentDataPath;
                var p = Path.Combine(OutDir, "bench.txt");
                if (!File.Exists(p)) return;
                CfgSrc = p;
                foreach (var raw in File.ReadAllText(p).Split('\n'))
                {
                    var line = raw.Trim();
                    if (line.Length == 0 || line.StartsWith("[") || line.StartsWith(";") || line.StartsWith("#")) continue;
                    int sc = line.IndexOf(';');  // 行尾注释（规格里的示例 `bench=1 ; 1 = 跑测模式`）
                    if (sc >= 0) line = line.Substring(0, sc).Trim();
                    int i = line.IndexOf('=');
                    if (i < 0) continue;
                    Cfg[line.Substring(0, i).Trim()] = line.Substring(i + 1).Trim().Trim('"');
                }
            }
            catch (Exception e) { Debug.Log("BENCH_ERR|cfg " + e.Message); return; }
            if (F("bench", 0f) != 1f)
            {
                if (F("g1", 0f) == 1f)
                {
                    // G1 只固定宝箱金币的随机流（金币个数和弹出力度两边可比），地形照常按引擎随机数生成
                    G1 = true;
                    ChestRng = new BenchRandom((uint)(long)F("seed", 78f) + 2u);
                    var g = new GameObject("BenchG1");
                    UnityEngine.Object.DontDestroyOnLoad(g);
                    g.AddComponent<BenchG1>();
                }
                return;
            }
            On = true;
            Trace = F("trace", 0f) == 1f;
            Probe = F("probe", 0f) == 1f;
            uint seed = (uint)(long)F("seed", 78f);
            TerrainRng = new BenchRandom(seed);
            BackgroundRng = new BenchRandom(seed + 1u);
            ChestRng = new BenchRandom(seed + 2u);
            var go = new GameObject("BenchRunner");
            UnityEngine.Object.DontDestroyOnLoad(go);
            go.AddComponent<BenchRunner>();  // Awake 里打 boot
        }

        // ---------- 地形（TerrainGenerator 调用） ----------

        // 跑测：这一帧不会生成新块时不掷随机数（原版每帧都先 ChooseFrom 再判断要不要生成，消耗的随机数个数和帧率有关）
        public static bool SkipRoll(Block lastBlock, float currentX, float limitX)
        {
            return On && lastBlock != null && !(currentX + lastBlock.Width < limitX);
        }

        // 照抄 TerrainGenerator.ChooseFrom 的加权挑选，只把 Random.value 换成指定的流（双精度算）
        public static Block ChooseFrom(Block[] blocks, BenchRandom rng)
        {
            if (blocks.Length <= 0) return null;
            double total = 0;
            for (int i = 0; i < blocks.Length; i++) total += blocks[i].Probability;
            double randomPoint = rng.Next01() * total;
            for (int i = 0; i < blocks.Length; i++)
            {
                if (randomPoint < blocks[i].Probability) return blocks[i];
                randomPoint -= blocks[i].Probability;
            }
            return blocks[blocks.Length - 1];
        }

        public static void OnBlock(string name, float x)
        {
            if (!On) return;
            int i = Blocks++;
            if (i < 60) BenchRunner.Log(new J().Str("ev", "block").Int("i", i).Str("name", name).Num("x", x));
        }

        // ---------- 角色（RedCharacter 调用） ----------

        public static void RequestJump() { s_JumpDown = true; }

        public static bool ConsumeBotJump()
        {
            bool j = s_JumpDown;
            s_JumpDown = false;
            return j;
        }

        // Jump() 里真正给了向上速度
        public static void OnJump() { if (On && Running) Jumps++; }

        // ---------- 不会死（敌人 / 水 / y<0 调用；返回 true = 跑测已接管，调用方直接 return） ----------

        // 刺、锯、狼牙棒：不死，hits+1，同一个敌人 1 秒内只算一次
        public static bool Hit(UnityEngine.Object enemy)
        {
            if (!On)
            {
                if (BenchG1.Instance != null) BenchG1.Instance.OnKill(enemy);  // G1：只记一笔，照常死
                return false;
            }
            if (Running)
            {
                float now = Time.realtimeSinceStartup;
                if (!s_LastHit.TryGetValue(enemy, out var last) || now - last >= 1f)
                {
                    Hits++;
                    s_LastHit[enemy] = now;
                }
            }
            return true;
        }

        // ---------- G1 场景测试的记录钩子（平时不做事） ----------

        // AudioManager.PlaySoundOn：记一笔放了什么声音（不影响播放）
        public static void Sound(AudioSource audio, AudioClip clip)
        {
            if (BenchG1.Instance != null) BenchG1.Instance.OnSound(audio, clip);
        }

        // GameManager.Share：G1 时只记下要打开的网址、不真去开浏览器（返回 true = 已处理）
        public static bool Share(string url)
        {
            if (BenchG1.Instance == null) return false;
            BenchG1.Instance.OnShare(url);
            return true;
        }

        // 掉水里 / y<0：不死，falls+1，放回原版 RespawnCharacter 的位置（当前块左上 +1.28, +2.56），速度清零
        public static bool Fall(Character c)
        {
            if (!On) return false;
            if (Running) Falls++;
            var before = c.transform.position;
            GameManager.Singleton.RespawnCharacter(c);  // 里面调 character.Reset()：速度清零、恢复缩放
            if (c.transform.position == before)
            {
                // 找不到角色所在的块（理论上不会）：放回机器人记下的最后一个着地点
                c.transform.position = BenchBot.LastGrounded + new Vector3(0f, 2.56f, 0f);
                c.Rigidbody2D.linearVelocity = Vector2.zero;
            }
            // 很多块开头不是地面（水 / 坑），原版位置下面 5 个单位内没有 Ground 就往前找落脚点（BENCH-CHANGES 第 3 节第 7 条）
            if (!BenchBot.GroundUnder(c.transform.position, 5f) && BenchBot.SurfaceAhead(c.transform.position.x, 0f, 60f, out var p))
            {
                c.transform.position = p;
                c.Rigidbody2D.linearVelocity = Vector2.zero;
            }
            if (Running) BenchRunner.Log(new J().Str("ev", "fall").Num("x", before.x).Num("y", before.y)
                .Num("to_x", c.transform.position.x).Num("to_y", c.transform.position.y));
            return true;
        }
    }
}
