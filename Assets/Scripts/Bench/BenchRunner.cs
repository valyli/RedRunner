// EXP-0078 RedRunner Unity 版跑测时间表 + 测量（BENCH-SPEC.md 第 2、5、6 节）。只在 BenchHooks.On 时由 BenchHooks 建出来。
// 测量写法照抄 exp/realistic-scene/unity/Assets/Scripts/Bench.cs（复制改写，不引用原文件）：
//   日志 = 一行一个 JSON，写 <外部目录>/bench.log，同时 Debug.Log("BENCH|" + json)；百分位 Pct() 取 index = int(q*(n-1))；
//   帧间隔 Time.unscaledDeltaTime；主线程 / GPU 用 FrameTimingManager（Player Settings 开 Frame Timing Stats）。
// 时间表：boot（Awake）→ start（第一帧）→ menu_ready（开始界面 IsOpen 那一帧）→ 1 秒后调 Play 按钮的 onClick（和点按钮同一条代码路径）
//   → run_start → 机器人接管 → tick 每 10 秒 / t60 / 截图 5、30、90 秒 → warmup 后 segs 段 seg → done → quit。
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Reflection;
using UnityEngine;
using UnityEngine.UI;
using RedRunner.Characters;
using RedRunner.UI;

namespace RedRunner.Bench
{
    public class BenchRunner : MonoBehaviour
    {
        static StreamWriter s_Log;
        static float s_RunStartRT = -1f;

        int m_TargetFps;
        bool m_StartLogged, m_MenuReady, m_Pressed, m_Done, m_T60;
        float m_PressAt;
        float m_StartX;
        int m_StartCoins;
        RedCharacter m_Char;
        float m_NextTick = 10f;
        readonly List<float> m_ShotTimes = new List<float>();

        // 段
        int m_SegIdx;           // 下一段的序号（0 起）
        bool m_Rec, m_SegShot;
        float m_SegEnd;
        readonly List<float> m_Deltas = new List<float>();
        readonly List<float> m_Mains = new List<float>();
        readonly List<float> m_Gpus = new List<float>();
        readonly FrameTiming[] m_Ft = new FrameTiming[1];

        float Warmup => BenchHooks.F("warmup", 15f);
        float SegSecs => BenchHooks.F("seg_secs", 60f);
        int Segs => (int)BenchHooks.F("segs", 3f);

        static long EpochMs() => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        static float TRun() => s_RunStartRT < 0f ? -1f : Time.realtimeSinceStartup - s_RunStartRT;
        public static float TRunNow => TRun();

        public static void Log(J d)
        {
            d.Num("t", Time.realtimeSinceStartup).Num("t_run", TRun());
            var s = d.ToString();
            Debug.Log("BENCH|" + s);
            if (s_Log != null) { s_Log.WriteLine(s); s_Log.Flush(); }
        }

        void Awake()
        {
            Application.SetStackTraceLogType(LogType.Log, StackTraceLogType.None);
            try
            {
                Directory.CreateDirectory(BenchHooks.OutDir);
                s_Log = new StreamWriter(Path.Combine(BenchHooks.OutDir, "bench.log"), false);
            }
            catch (Exception e) { Debug.Log("BENCH_ERR|log " + e.Message); }
            Log(new J().Str("ev", "boot").Int("epoch_ms", EpochMs()));
            ApplyFps();
            if (BenchHooks.F("shots", 1f) == 1f) { m_ShotTimes.Add(5f); m_ShotTimes.Add(30f); m_ShotTimes.Add(90f); }
        }

        void ApplyFps()
        {
            // max_fps=0：max(60, 屏幕刷新率)；>0：钉死。vSyncCount=0 + targetFrameRate（第 5 节）
            float mf = BenchHooks.F("max_fps", 0f);
            m_TargetFps = mf > 0f ? (int)mf : Mathf.Max(60, Mathf.RoundToInt((float)Screen.currentResolution.refreshRateRatio.value));
            QualitySettings.vSyncCount = 0;
            Application.targetFrameRate = m_TargetFps;
        }

        J Stats()
        {
            float x = m_Char ? m_Char.transform.position.x : 0f;
            return new J().Num("dist", m_Char ? x - m_StartX : 0f).Int("coins", Coins())
                .Int("jumps", BenchHooks.Jumps).Int("falls", BenchHooks.Falls).Int("hits", BenchHooks.Hits).Int("skips", BenchHooks.Skips);
        }

        int Coins() => GameManager.Singleton != null ? GameManager.Singleton.m_Coin.Value - m_StartCoins : 0;

        void Update()
        {
            if (!m_StartLogged)
            {
                m_StartLogged = true;
                ApplyFps();
                var c = new J();
                foreach (var kv in BenchHooks.Cfg) c.Str(kv.Key, kv.Value);
                var probe = new BenchRandom((uint)(long)BenchHooks.F("seed", 78f));
                Log(new J().Str("ev", "start").Str("engine", "unity " + Application.unityVersion)
                    .Str("renderer", "builtin").Str("api", SystemInfo.graphicsDeviceType.ToString()).Str("gpu", SystemInfo.graphicsDeviceName)
                    .Str("api_version", SystemInfo.graphicsDeviceVersion)
                    .Str("size", $"({Screen.width}, {Screen.height})")
                    .Str("refresh", Screen.currentResolution.refreshRateRatio.value.ToString("F2", System.Globalization.CultureInfo.InvariantCulture))
                    .Int("target_fps", m_TargetFps).Int("vsync_count", QualitySettings.vSyncCount)
                    .Str("model", SystemInfo.deviceModel).Str("build", Debug.isDebugBuild ? "debug" : "release")
                    .Bool("frame_timing", FrameTimingManager.IsFeatureEnabled())
                    .Num("rng_check", probe.Next01())
                    .Str("out_dir", BenchHooks.OutDir).Obj("cfg", c));
            }

            FrameTimingManager.CaptureFrameTimings();

            // ---------- 菜单 → 自动按开始 ----------
            if (!m_MenuReady)
            {
                var ui = UIManager.Singleton;
                var ss = ui != null ? ui.GetUIScreen(UIScreenInfo.START_SCREEN) : null;
                if (ss != null && ss.IsOpen)
                {
                    m_MenuReady = true;
                    m_PressAt = Time.realtimeSinceStartup + 1f;
                    Log(new J().Str("ev", "menu_ready").Int("epoch_ms", EpochMs()));
                }
                return;
            }
            if (!m_Pressed)
            {
                if (Time.realtimeSinceStartup < m_PressAt) return;
                m_Pressed = true;
                PressPlay();
                return;
            }
            if (m_Done) return;

            // probe=1（BENCH-SPEC 第 9 节）：不测段、不打 tick，物理实测做完就打 done 退出
            if (BenchHooks.Probe)
            {
                if (BenchPhys.Done)
                {
                    m_Done = true;
                    Log(new J().Str("ev", "done").Merge(Stats()));
                    if (BenchHooks.F("quit", 1f) == 1f) StartCoroutine(Quit());
                }
                return;
            }

            // ---------- 开跑后 ----------
            float tr = TRun();
            float dt = Time.unscaledDeltaTime * 1000f;

            if (m_Rec)
            {
                m_Deltas.Add(dt);
                if (FrameTimingManager.GetLatestTimings(1, m_Ft) > 0)
                {
                    if (m_Ft[0].cpuMainThreadFrameTime > 0) m_Mains.Add((float)m_Ft[0].cpuMainThreadFrameTime);
                    if (m_Ft[0].gpuFrameTime > 0) m_Gpus.Add((float)m_Ft[0].gpuFrameTime);
                }
                if (tr >= m_SegEnd) EndSeg();
            }
            if (!m_Rec && m_SegIdx < Segs && tr >= Warmup + m_SegIdx * SegSecs)
            {
                m_Rec = true; m_SegShot = false;
                m_SegEnd = Warmup + (m_SegIdx + 1) * SegSecs;
                m_Deltas.Clear(); m_Mains.Clear(); m_Gpus.Clear();
            }

            while (tr >= m_NextTick)
            {
                var p = m_Char.transform.position;
                Log(new J().Str("ev", "tick").Merge(Stats()).Num("x", p.x).Num("y", p.y).Num("vx", m_Char.Rigidbody2D.linearVelocity.x));
                m_NextTick += 10f;
            }
            if (!m_T60 && tr >= 60f)
            {
                m_T60 = true;
                Log(new J().Str("ev", "t60").Merge(Stats()));
            }
            if (m_ShotTimes.Count > 0 && tr >= m_ShotTimes[0])
            {
                float st = m_ShotTimes[0];
                m_ShotTimes.RemoveAt(0);
                if (m_Rec) m_SegShot = true;
                StartCoroutine(Shot(st));
            }

            if (m_SegIdx >= Segs && !m_Rec)
            {
                m_Done = true;
                Log(new J().Str("ev", "done").Merge(Stats()));
                if (BenchHooks.F("quit", 1f) == 1f) StartCoroutine(Quit());
            }
        }

        void PressPlay()
        {
            // 和点 Play 按钮完全相同：直接触发 StartScreen.PlayButton 的 onClick（监听是 StartScreen.Start 里 SetButtonAction 挂的）
            var ss = UIManager.Singleton.GetUIScreen(UIScreenInfo.START_SCREEN);
            var f = typeof(StartScreen).GetField("PlayButton", BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public);
            var btn = f != null ? f.GetValue(ss) as Button : null;
            if (btn == null) { Log(new J().Str("ev", "error").Str("msg", "no PlayButton")); return; }
            m_Char = FindAnyObjectByType<RedCharacter>();
            m_StartCoins = GameManager.Singleton.m_Coin.Value;
            btn.onClick.Invoke();
            m_StartX = m_Char.transform.position.x;
            m_Char.gameObject.AddComponent<BenchBot>().Init(m_Char);
            s_RunStartRT = Time.realtimeSinceStartup;
            BenchHooks.Running = true;
            Log(new J().Str("ev", "run_start").Num("x", m_StartX).Num("y", m_Char.transform.position.y));
        }

        void EndSeg()
        {
            m_Rec = false;
            float secs = 0f;
            foreach (var d in m_Deltas) secs += d;
            secs /= 1000f;
            float budget = 1000f / m_TargetFps;
            int jank = 0;
            foreach (var d in m_Deltas) if (d > 2f * budget) jank++;
            int nodes = FindObjectsByType<Transform>(FindObjectsInactive.Exclude).Length;
            var j = new J().Str("ev", "seg").Str("name", "run" + (m_SegIdx + 1)).Int("frames", m_Deltas.Count).Num("secs", secs)
                .Num("fps", secs > 0f ? m_Deltas.Count / secs : 0f)
                .Num("ft_p50", Pct(m_Deltas, 0.5f)).Num("ft_p90", Pct(m_Deltas, 0.9f)).Num("ft_p99", Pct(m_Deltas, 0.99f))
                .Num("main_p50", Pct(m_Mains, 0.5f)).Num("main_p90", Pct(m_Mains, 0.9f))
                .Num("gpu_p50", Pct(m_Gpus, 0.5f)).Num("gpu_p90", Pct(m_Gpus, 0.9f)).Int("gpu_n", m_Gpus.Count)
                .Int("jank", jank).Int("nodes", nodes)
                .Num("dist", m_Char.transform.position.x - m_StartX).Int("coins", Coins())
                .Int("target_fps", m_TargetFps);
            if (m_SegShot) j.Bool("shot", true);
            Log(j);
            m_SegIdx++;
        }

        static float Pct(List<float> a, float q)
        {
            if (a.Count == 0) return -1f;
            var b = new List<float>(a);
            b.Sort();
            return b[Mathf.Clamp((int)(q * (b.Count - 1)), 0, b.Count - 1)];
        }

        IEnumerator Shot(float t)
        {
            yield return new WaitForEndOfFrame();
            var tex = ScreenCapture.CaptureScreenshotAsTexture();
            var fn = $"shot_t{Mathf.RoundToInt(t):00}.png";
            try { File.WriteAllBytes(Path.Combine(BenchHooks.OutDir, fn), tex.EncodeToPNG()); }
            catch (Exception e) { Debug.Log("BENCH_ERR|shot " + e.Message); }
            Log(new J().Str("ev", "shot").Str("file", fn).Int("w", tex.width).Int("h", tex.height));
            Destroy(tex);
        }

        IEnumerator Quit()
        {
            yield return new WaitForSecondsRealtime(1f);
            s_Log?.Close();
            s_Log = null;
            Application.Quit();
        }
    }
}
