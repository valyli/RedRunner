// EXP-0078 阶段 9：G1 功能对照的场景测试。bench.txt 里 g1=1（且不是 bench=1）时由 BenchHooks.Init 建一个常驻的 BenchG1。
// BenchHooks.On 保持 false：游戏规则不变（敌人照常杀人、掉水照常死、存档照常写）。g1_scene=<名> 选场景，每个场景单独起一次进程。
// 和 Godot 版 redrunner-godot/scripts/bench/g1_scenes.gd 一一对应（步骤、等待时间、日志字段都一样），比对脚本 tools/g1/g1_diff.py。
// 输出：<BENCH_OUT>/g1.log（一行一个 JSON，数字保留 3 位小数），截图 g1_<场景>_<名>.png，同时 Debug.Log("G1|" + json)。
// 输入：角色走 CrossPlatformInputManager 的虚拟按钮 / 轴（切到 Touch 模式，Roll / Jump / Horizontal）；
//       Esc（UIManager 读 Input.GetButtonDown("Cancel")，是老输入系统）用 X11 XTest 发真键盘事件。
// 点按钮：ExecuteEvents 发 按下 → 抬起 → 点击（和真点一样走 UIButton.OnPointerDown 放点击音效、Button.OnPointerClick 跑回调）。
// 场景 ui_tour：照 Godot 的 scripts/bench/ui_tour.gd 走一遍界面（同样的页面顺序和截图名 ui_*.png）。
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Runtime.InteropServices;
using UnityEngine;
using UnityEngine.EventSystems;
using UnityEngine.UI;
using UnityStandardAssets.CrossPlatformInput;
using RedRunner.Characters;
using RedRunner.Collectables;
using RedRunner.Enemies;
using RedRunner.TerrainGeneration;
using RedRunner.UI;
using RedRunner.Utilities;

namespace RedRunner.Bench
{
    public class BenchG1 : MonoBehaviour
    {
        public static BenchG1 Instance;
        const float X0 = 1000f, Y0 = 20f;

        string m_Scene = "basic";
        StreamWriter m_Log;
        float m_T0;
        int m_F0;
        string m_Phase = "";
        readonly Dictionary<string, bool> m_Scr = new Dictionary<string, bool>();
        readonly Dictionary<string, bool> m_Win = new Dictionary<string, bool>();
        UIWindow[] m_Windows;
        bool m_Dead;
        RedCharacter m_Ch;
        bool m_Quitting;
        readonly List<string> m_TourLines = new List<string>();

        // 和 Godot U._poll_input 一样的方向键：目标 ±1，每秒变 3，反向先归零（Unity 默认 sensitivity 3、gravity 3、snap）
        bool m_Left, m_Right;
        float m_AxisH;

        const BindingFlags BF = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;

        void Awake()
        {
            Instance = this;
            Application.SetStackTraceLogType(LogType.Log, StackTraceLogType.None);
            m_Scene = BenchHooks.Cfg.TryGetValue("g1_scene", out var s) ? s : "basic";
            try
            {
                Directory.CreateDirectory(BenchHooks.OutDir);
                m_Log = new StreamWriter(Path.Combine(BenchHooks.OutDir, "g1.log"), false);
            }
            catch (Exception e) { Debug.Log("G1_ERR|log " + e.Message); }
            m_T0 = Time.realtimeSinceStartup;
            m_F0 = Time.frameCount;
            QualitySettings.vSyncCount = 0;
            Application.targetFrameRate = 60;
            // 每帧固定 1/60 秒游戏时间、和渲染快慢无关（Godot 侧用 --fixed-fps 60）；ui_tour 照原样按真实时间
            if (m_Scene != "ui_tour") Time.captureFramerate = 60;
            CrossPlatformInputManager.SwitchActiveInputMethod(CrossPlatformInputManager.ActiveInputMethod.Touch);
            Application.quitting += () => L(new J().Str("ev", "quitting"));
            L(new J().Str("ev", "boot").Str("engine", "unity").Str("scene", m_Scene).Str("ver", Application.unityVersion)
                .Num("fixed_step", Time.captureFramerate > 0 ? 1.0 / Time.captureFramerate : 0.0));
        }

        void Start() { StartCoroutine(Run()); }

        void OnApplicationQuit()
        {
            // quitting 回调在这之后；日志在 OnDestroy 里关
        }

        void OnDestroy()
        {
            if (m_Log != null) { m_Log.Flush(); m_Log.Close(); m_Log = null; }
        }

        // ---------------- 钩子（BenchHooks 转过来） ----------------

        public void OnSound(AudioSource audio, AudioClip clip)
        {
            L(new J().Str("ev", "sound").Str("src", audio != null ? audio.gameObject.name : "?").Str("clip", Clip(clip)));
        }

        public void OnKill(UnityEngine.Object enemy)
        {
            var c = enemy as Component;
            var p = c != null ? c.transform.position : Vector3.zero;
            L(new J().Str("ev", "kill").Str("by", enemy != null ? enemy.GetType().Name : "?").Num("ex", p.x - X0).Num("ey", p.y - Y0));
        }

        public void OnShare(string url) { L(new J().Str("ev", "share").Str("url", url)); }

        // ---------------- 每帧：界面 / 弹窗 / 死亡状态变化 + 方向键 ----------------

        void Update()
        {
            float target = (m_Right ? 1f : 0f) - (m_Left ? 1f : 0f);
            float dt = Time.captureFramerate > 0 ? 1f / Time.captureFramerate : (Time.timeScale == 0f ? Time.unscaledDeltaTime : Time.deltaTime);
            if (target != 0f && Mathf.Sign(target) != Mathf.Sign(m_AxisH) && m_AxisH != 0f) m_AxisH = 0f;
            m_AxisH = Mathf.MoveTowards(m_AxisH, target, 3f * dt);
            CrossPlatformInputManager.SetAxis("Horizontal", m_AxisH);

            var um = UIManager.Singleton;
            if (um == null) return;
            foreach (var s in um.UISCREENS)
            {
                if (s == null) continue;
                var k = s.ScreenInfo.ToString();
                m_Scr.TryGetValue(k, out var was);
                if (was != s.IsOpen)
                {
                    m_Scr[k] = s.IsOpen;
                    L(new J().Str("ev", "screen").Str("name", k).Bool("open", s.IsOpen));
                }
            }
            if (m_Windows == null) m_Windows = FindObjectsByType<UIWindow>(FindObjectsInactive.Include, FindObjectsSortMode.None);
            foreach (var w in m_Windows)
            {
                if (w == null) continue;
                bool open = Fld<bool>(w, "m_Open");
                m_Win.TryGetValue(w.gameObject.name, out var was);
                if (was != open)
                {
                    m_Win[w.gameObject.name] = open;
                    L(new J().Str("ev", "window").Str("name", w.gameObject.name).Bool("open", open));
                }
            }
            if (m_Ch != null && m_Ch.IsDead.Value != m_Dead)
            {
                m_Dead = m_Ch.IsDead.Value;
                var p = m_Ch.transform.position;
                L(new J().Str("ev", "dead").Bool("v", m_Dead).Num("x", p.x - X0).Num("y", p.y - Y0).Num("scale_y", m_Ch.transform.localScale.y));
            }
        }

        // ---------------- 工具 ----------------

        void L(J d)
        {
            d.Num("t", Now);
            if (m_Phase != "") d.Str("phase", m_Phase);
            var s = d.ToString();
            Debug.Log("G1|" + s);
            if (m_Log != null) { m_Log.WriteLine(s); m_Log.Flush(); }
        }

        static T Fld<T>(object o, string name)
        {
            for (var t = o.GetType(); t != null; t = t.BaseType)
            {
                var f = t.GetField(name, BF | BindingFlags.DeclaredOnly);
                if (f != null) return (T)f.GetValue(o);
                var p = t.GetProperty(name, BF | BindingFlags.DeclaredOnly);
                if (p != null) return (T)p.GetValue(o);
            }
            throw new MissingFieldException(o.GetType().Name, name);
        }

        static string Clip(AudioClip c) => c == null ? "null" : c.name;
        static string Names(AudioClip[] a) => a == null ? "" : string.Join(",", a.Select(Clip));
        static string Hex(Color c) => string.Format("{0:x2}{1:x2}{2:x2}", Mathf.RoundToInt(c.r * 255f), Mathf.RoundToInt(c.g * 255f), Mathf.RoundToInt(c.b * 255f));
        static string N(double v) => Math.Round(v, 3).ToString(System.Globalization.CultureInfo.InvariantCulture);

        // 游戏时钟：固定步长时 = 帧数 × 1/60（暂停时照样走），否则 = 真实时间；Rt 只用来记按真实时间走的等待（WaitForSecondsRealtime 不受 captureFramerate 影响）
        float Now => Time.captureFramerate > 0 ? (Time.frameCount - m_F0) / (float)Time.captureFramerate : Time.realtimeSinceStartup - m_T0;
        float Rt => Time.realtimeSinceStartup - m_T0;
        IEnumerator Wait(float sec) { float e = Now + sec; while (Now < e) yield return null; }

        static UIScreen Screen_(UIScreenInfo info) => UIManager.Singleton != null ? UIManager.Singleton.GetUIScreen(info) : null;
        static bool Open(UIScreenInfo info) { var s = Screen_(info); return s != null && s.IsOpen; }

        IEnumerator WaitOpen(UIScreenInfo info, float limit, Action<bool> done = null)
        {
            float t = 0f;
            while (!Open(info))
            {
                yield return Wait(0.05f);
                t += 0.05f;
                if (t > limit) { done?.Invoke(false); yield break; }
            }
            done?.Invoke(true);
        }

        IEnumerator Shot(string name, string fileName = null)
        {
            yield return new WaitForEndOfFrame();
            var tex = ScreenCapture.CaptureScreenshotAsTexture();
            var fn = fileName ?? string.Format("g1_{0}_{1}.png", m_Scene, name);
            try { File.WriteAllBytes(Path.Combine(BenchHooks.OutDir, fn), tex.EncodeToPNG()); }
            catch (Exception e) { L(new J().Str("ev", "error").Str("msg", "shot " + e.Message)); }
            L(new J().Str("ev", "shot").Str("file", fn).Int("w", tex.width).Int("h", tex.height));
            Destroy(tex);
        }

        static bool Under(Transform t, string under)
        {
            for (var p = t; p != null; p = p.parent) if (p.name == under) return true;
            return false;
        }

        static Button Btn(string goName, string under)
        {
            foreach (var b in FindObjectsByType<Button>(FindObjectsInactive.Include, FindObjectsSortMode.None))
                if (b.gameObject.name == goName && Under(b.transform, under)) return b;
            return null;
        }

        bool Click(string goName, string under)
        {
            var b = Btn(goName, under);
            bool ok = b != null && b.IsActive() && b.IsInteractable();
            L(new J().Str("ev", "click").Str("name", goName).Bool("ok", ok));
            if (ok) Press(b);
            return ok;
        }

        static void Press(Button b)
        {
            var ev = new PointerEventData(EventSystem.current) { button = PointerEventData.InputButton.Left };
            ExecuteEvents.Execute(b.gameObject, ev, ExecuteEvents.pointerDownHandler);
            ExecuteEvents.Execute(b.gameObject, ev, ExecuteEvents.pointerUpHandler);
            ExecuteEvents.Execute(b.gameObject, ev, ExecuteEvents.pointerClickHandler);
        }

        IEnumerator TapBtn(string n)
        {
            CrossPlatformInputManager.SetButtonDown(n);
            yield return Wait(0.1f);
            CrossPlatformInputManager.SetButtonUp(n);
        }

        IEnumerator Hold(bool right, float sec)
        {
            if (right) m_Right = true; else m_Left = true;
            yield return Wait(sec);
            if (right) m_Right = false; else m_Left = false;
        }

        IEnumerator Quit()
        {
            if (m_Quitting) yield break;
            m_Quitting = true;
            L(new J().Str("ev", "end"));
            yield return Wait(0.5f);
            Application.Quit();
        }

        static string State(Animator a, params string[] names)
        {
            if (a == null) return "none";
            var st = a.GetCurrentAnimatorStateInfo(0);
            foreach (var n in names) if (st.IsName(n)) return n;
            return "?";
        }
        static readonly string[] k_States = { "Open", "Close", "Default", "Collect", "Smile", "Empty State", "Opened", "Closed" };

        // ---------------- X11 XTest：给 Esc 发真键盘事件 ----------------

        [DllImport("libX11.so.6")] static extern IntPtr XOpenDisplay(IntPtr name);
        [DllImport("libX11.so.6")] static extern byte XKeysymToKeycode(IntPtr d, UIntPtr keysym);
        [DllImport("libX11.so.6")] static extern int XFlush(IntPtr d);
        [DllImport("libXtst.so.6")] static extern int XTestFakeKeyEvent(IntPtr d, uint keycode, int isPress, UIntPtr delay);
        [DllImport("libXtst.so.6")] static extern int XTestFakeMotionEvent(IntPtr d, int screen, int x, int y, UIntPtr delay);
        static IntPtr s_Dpy = IntPtr.Zero;

        IEnumerator Escape(Action<string> done)
        {
            string method = "xtest";
            uint kc = 0;
            try
            {
                if (s_Dpy == IntPtr.Zero) s_Dpy = XOpenDisplay(IntPtr.Zero);
                if (s_Dpy == IntPtr.Zero) throw new Exception("XOpenDisplay null");
                // Xvfb 没有窗口管理器，键盘焦点跟着鼠标（PointerRoot）：先把鼠标挪到游戏窗口中间
                XTestFakeMotionEvent(s_Dpy, -1, UnityEngine.Screen.width / 2, UnityEngine.Screen.height / 2, UIntPtr.Zero);
                kc = XKeysymToKeycode(s_Dpy, (UIntPtr)0xff1b);
                XTestFakeKeyEvent(s_Dpy, kc, 1, UIntPtr.Zero);
                XFlush(s_Dpy);
            }
            catch (Exception e) { method = "skipped:" + e.GetType().Name + ":" + e.Message; }
            yield return Wait(0.1f);
            if (method == "xtest")
            {
                try { XTestFakeKeyEvent(s_Dpy, kc, 0, UIntPtr.Zero); XFlush(s_Dpy); }
                catch (Exception e) { method = "xtest_up_failed:" + e.Message; }
            }
            done(method);
        }

        // ---------------- 共同开头 ----------------

        IEnumerator Prelude(Action<bool> done)
        {
            yield return Wait(0.3f);
            var r = FindAnyObjectByType<UIImageRandom>(FindObjectsInactive.Include);
            if (r != null)
            {
                var items = Fld<UIImageRandom.RandomImageItem[]>(r, "m_RandomItems");
                var ci = Fld<Image>(r, "m_ColorImage");
                var pi = Fld<Image>(r, "m_PatternImage");
                var list = new List<string>();
                int idx = -1;
                for (int i = 0; i < items.Length; i++)
                {
                    var c = items[i].color;
                    list.Add(string.Format("{0}:{1}:{2}", items[i].sprite != null ? items[i].sprite.name : "null", Hex(c), N(c.a)));
                    if (idx < 0 && items[i].sprite == pi.sprite && Hex(c) == Hex(ci.color) && Mathf.Approximately(pi.color.a, c.a)) idx = i;
                }
                L(new J().Str("ev", "rand_image").Int("n", items.Length).Int("index", idx)
                    .Str("sprite", pi.sprite != null ? pi.sprite.name : "null").Str("color", Hex(ci.color))
                    .Num("pattern_a", pi.color.a).Str("items", string.Join(";", list)));
            }
            yield return Wait(0.7f);
            var am = AudioManager.Singleton;
            var ms = Fld<AudioSource>(am, "m_MusicAudioSource");
            L(new J().Str("ev", "music").Str("clip", Clip(Fld<AudioClip>(am, "m_MusicClip"))).Bool("loop", ms.loop).Bool("playing", ms.isPlaying)
                .Num("volume", ms.volume));
            L(new J().Str("ev", "audio_sets").Str("footstep", Names(Fld<AudioClip[]>(am, "m_FootstepSounds")))
                .Str("grounded", Names(Fld<AudioClip[]>(am, "m_GroundedSounds"))).Str("jump", Clip(Fld<AudioClip>(am, "m_JumpSound")))
                .Str("coin", Clip(Fld<AudioClip>(am, "m_CoinSound"))).Str("chest", Clip(Fld<AudioClip>(am, "m_ChestSound")))
                .Str("water", Clip(Fld<AudioClip>(am, "m_WaterSplashSound"))).Str("spike", Clip(Fld<AudioClip>(am, "m_SpikeSound")))
                .Str("mace", Clip(Fld<AudioClip>(am, "m_MaceSlamSound"))).Str("click", Clip(Fld<AudioClip>(am, "m_ButtonClickSound")))
                .Str("music", Clip(Fld<AudioClip>(am, "m_MusicClip"))));
            bool ok = false;
            yield return WaitOpen(UIScreenInfo.START_SCREEN, 30f, v => ok = v);
            if (!ok)
            {
                L(new J().Str("ev", "error").Str("msg", "start screen not open"));
                done(false);
                yield break;
            }
            yield return Wait(1f);
            m_Ch = FindAnyObjectByType<RedCharacter>();
            var p = m_Ch.transform.position;
            L(new J().Str("ev", "ready").Num("x", p.x).Num("y", p.y));
            done(true);
        }

        IEnumerator Play()
        {
            Click("Play Button", "Start Screen");
            yield return WaitOpen(UIScreenInfo.IN_GAME_SCREEN, 3f);
            yield return Wait(1f);
        }

        IEnumerator Run()
        {
            if (m_Scene == "ui_tour") { yield return Tour(); yield break; }
            bool ok = false;
            yield return Prelude(v => ok = v);
            if (ok)
            {
                switch (m_Scene)
                {
                    case "basic": yield return Basic(); break;
                    case "spike": yield return Enemy_("Middle", typeof(Spike)); break;
                    case "saw": yield return Enemy_("Middle_4", typeof(Saw)); break;
                    case "water": yield return Enemy_("Middle_13", typeof(Water)); break;
                    case "mace": yield return MaceScene(); break;
                    case "chest": yield return ChestScene(); break;
                    case "ui": yield return Ui(); break;
                    case "exit": yield return Exit(); break;
                    case "exit_check": ExitCheck(); break;
                    default: L(new J().Str("ev", "error").Str("msg", "unknown scene " + m_Scene)); break;
                }
            }
            yield return Quit();
        }

        // ---------------- basic ----------------

        IEnumerator Basic()
        {
            yield return Play();
            m_Phase = "run_left";
            yield return Hold(false, 1.0f);
            yield return Wait(0.8f);
            m_Phase = "face_right";
            yield return Hold(true, 0.1f);
            yield return Wait(0.6f);
            m_Phase = "roll";
            var rb = m_Ch.Rigidbody2D;
            var anim = Fld<Animator>(m_Ch, "m_Animator");
            var p0 = m_Ch.transform.position;
            L(new J().Str("ev", "roll_begin").Num("x", p0.x).Num("scale_x", m_Ch.transform.localScale.x));
            float t0 = Now;
            float[] presses = { 0f, 0.5f, 1.0f };
            int pi = 0;
            bool was = false, animRoll = false, down = false;
            float downAt = -1f, st = 0f, vmax = 0f;
            var starts = new List<string>();
            var durs = new List<string>();
            while (Now - t0 < 1.9f)
            {
                float tt = Now - t0;
                if (pi < presses.Length && tt >= presses[pi])
                {
                    CrossPlatformInputManager.SetButtonDown("Roll");
                    down = true;
                    downAt = tt;
                    L(new J().Str("ev", "roll_press").Int("i", pi).Num("at", tt));
                    pi++;
                }
                if (down && tt - downAt >= 0.1f) { CrossPlatformInputManager.SetButtonUp("Roll"); down = false; }
                yield return null;
                bool r = m_Ch.IsRolling;
                var v = rb.linearVelocity;
                if (r)
                {
                    vmax = Mathf.Max(vmax, Mathf.Abs(v.x));
                    var s = anim.GetCurrentAnimatorStateInfo(0);
                    if (s.IsName("Roll") || s.IsName("Roll in Jump")) animRoll = true;
                }
                if (r && !was) { st = Now - t0; starts.Add(N(st)); }
                if (was && !r) durs.Add(N(Now - t0 - st));
                was = r;
            }
            if (down) CrossPlatformInputManager.SetButtonUp("Roll");
            var p1 = m_Ch.transform.position;
            L(new J().Str("ev", "roll").Str("starts", string.Join(",", starts)).Str("durs", string.Join(",", durs)).Num("vx_max", vmax)
                .Bool("anim_roll", animRoll).Num("dx", p1.x - p0.x));
            yield return Wait(0.5f);
            m_Phase = "jump";
            float y0 = m_Ch.transform.position.y, ymax = y0;
            CrossPlatformInputManager.SetButtonDown("Jump");
            float tj = Now;
            bool released = false;
            while (Now - tj < 2.2f)   // 起跳到落地约 1.6 秒，留够落地声
            {
                yield return null;
                if (!released && Now - tj >= 0.1f) { CrossPlatformInputManager.SetButtonUp("Jump"); released = true; }
                ymax = Mathf.Max(ymax, m_Ch.transform.position.y);
            }
            L(new J().Str("ev", "jump").Num("height", ymax - y0).Bool("grounded", m_Ch.GroundCheck.IsGrounded));
            m_Phase = "shake";
            yield return ShakeTest();
            m_Phase = "";
        }

        IEnumerator ShakeTest()
        {
            var main = new GameObject("G1 Camera Axis");
            var sh = new GameObject("Shake Axis");
            sh.transform.SetParent(main.transform, false);
            sh.transform.localPosition = new Vector3(0.5f, 0.25f, 0f);
            var cc = main.AddComponent<CameraControl>();
            cc.MainAxis = main.transform;
            cc.ShakeAxis = sh.transform;
            yield return null;
            yield return null;
            yield return null;
            Vector2 b = sh.transform.localPosition;
            L(new J().Str("ev", "shake_ready").Bool("enabled", cc.enabled).Num("base_x", b.x).Num("base_y", b.y));
            float t0 = Now;
            cc.Shake(3f, 30, 300f);
            float maxoff = 0f;
            int frames = 0, moved = 0;
            Vector2 last = b;
            while (cc.IsShaking && Now - t0 < 5f)
            {
                yield return null;
                frames++;
                Vector2 lp = sh.transform.localPosition;
                var off = lp - b;
                maxoff = Mathf.Max(maxoff, Mathf.Max(Mathf.Abs(off.x), Mathf.Abs(off.y)));
                if (Vector2.Distance(lp, last) > 1e-4f) moved++;
                last = lp;
            }
            Vector2 e = sh.transform.localPosition;
            L(new J().Str("ev", "shake").Num("secs", Now - t0).Int("frames", frames).Int("moved_frames", moved).Num("max_off", maxoff)
                .Num("end_dx", e.x - b.x).Num("end_dy", e.y - b.y).Bool("shaking", cc.IsShaking).Bool("enabled", cc.enabled)
                .Int("count_left", Fld<int>(cc, "_shakeCount")));
            Destroy(main);
        }

        // ---------------- 地形块场景 ----------------

        GameObject Block(string name)
        {
            var tg = TerrainGenerator.Singleton;
            tg.enabled = false;
            foreach (var b in tg.Settings.MiddleBlocks.Concat(tg.Settings.StartBlocks))
            {
                if (b != null && b.name == name)
                {
                    var go = Instantiate(b.gameObject, new Vector3(X0, Y0, 0f), Quaternion.identity);
                    L(new J().Str("ev", "block").Str("name", name).Num("x", X0).Num("y", Y0));
                    return go;
                }
            }
            L(new J().Str("ev", "error").Str("msg", "no block " + name));
            return null;
        }

        static List<Component> Targets(GameObject root, Type cls)
        {
            var a = root.GetComponentsInChildren(cls, true).ToList();
            a.Sort((p, q) =>
            {
                var pp = p.transform.position; var qq = q.transform.position;
                int c = pp.x.CompareTo(qq.x);
                return c != 0 ? c : pp.y.CompareTo(qq.y);
            });
            return a;
        }

        static RaycastHit2D? Ray(Vector2 o, Vector2 dir, float dist, int mask, bool triggers)
        {
            var f = new ContactFilter2D();
            f.SetLayerMask(mask);
            f.useTriggers = triggers;
            var hits = new List<RaycastHit2D>();
            if (Physics2D.Raycast(o, dir, f, hits, dist) > 0) return hits[0];
            return null;
        }

        // 从目标上方往下打射线（triggers = 是否算触发器；尖刺 / 锯片上方有一排金币触发器，要不算触发器才打得到）：先在目标正中 x 打一条，第一下打到的就是目标就用它；
        // 否则在目标位置 ±4 内每 0.125 找"第一下打到的就是目标"的 x，取中间那个
        static bool Aim(Transform target, out Vector2 aim, bool triggers = true)
        {
            var c = target.position;
            var h0 = Ray(new Vector2(c.x, c.y + 15f), Vector2.down, 30f, ~0, triggers);
            if (h0.HasValue && h0.Value.collider != null && h0.Value.collider.transform.IsChildOf(target)) { aim = new Vector2(c.x, h0.Value.point.y); return true; }
            var xs = new List<Vector2>();
            for (float x = c.x - 4f; x <= c.x + 4f + 1e-6f; x += 0.125f)
            {
                var h = Ray(new Vector2(x, c.y + 15f), Vector2.down, 30f, ~0, triggers);
                if (h.HasValue && h.Value.collider != null && h.Value.collider.transform.IsChildOf(target)) xs.Add(new Vector2(x, h.Value.point.y));
            }
            aim = xs.Count > 0 ? xs[xs.Count / 2] : Vector2.zero;
            return xs.Count > 0;
        }

        // 调试：角色位置 / 速度 / 正在碰的物体
        void Track()
        {
            var p = m_Ch.transform.position;
            var v = m_Ch.Rigidbody2D.linearVelocity;
            var cs = new List<Collider2D>();
            m_Ch.Rigidbody2D.GetContacts(cs);
            L(new J().Str("ev", "track").Num("x", p.x - X0).Num("y", p.y - Y0).Num("vx", v.x).Num("vy", v.y)
                .Str("touch", string.Join(",", cs.Where(k => k != null).Select(k => k.name).Distinct())).Str("rb", m_Ch.Rigidbody2D.name).Bool("monitor", true));
        }

        void Place(Vector2 p)
        {
            m_Ch.transform.position = new Vector3(p.x, p.y, m_Ch.transform.position.z);
            m_Ch.Rigidbody2D.position = p;
            m_Ch.Rigidbody2D.linearVelocity = Vector2.zero;
            SnapCam();
        }

        // 相机跟随每帧只走 1 个单位（原版没乘 deltaTime），角色瞬移到 x≈1000 后要十几秒才跟上；这里当场把 Follow 调到不再变（两边一样）
        void SnapCam()
        {
            var cc = CameraController.Singleton;
            if (cc == null) return;
            int n = 0;
            var last = cc.transform.position;
            while (n < 5000)
            {
                cc.Follow();
                n++;
                var p = cc.transform.position;
                if (p == last) break;
                last = p;
            }
            L(new J().Str("ev", "cam_snap").Int("steps", n).Num("x", last.x - X0).Num("y", last.y - Y0));
        }

        IEnumerator Enemy_(string block, Type cls)
        {
            yield return Play();
            var root = Block(block);
            yield return null;
            yield return null;
            var ts = Targets(root, cls);
            L(new J().Str("ev", "targets").Str("cls", cls.Name).Int("n", ts.Count));
            if (ts.Count == 0) yield break;
            var tgt = ts[0];
            var tp = tgt.transform.position;
            bool hit = Aim(tgt.transform, out var aim, cls == typeof(Water));
            L(new J().Str("ev", "aim").Num("tx", tp.x - X0).Num("ty", tp.y - Y0).Bool("hit", hit)
                .Num("ax", hit ? aim.x - X0 : 0f).Num("ay", hit ? aim.y - Y0 : 0f));
            if (!hit) yield break;
            if (cls == typeof(Saw))
            {
                var tr = Fld<Transform>(tgt, "targetRotation");
                if (tr == null) tr = tgt.transform;
                float r0 = tr.eulerAngles.z, acc = 0f, ts0 = Now;
                int frames = 0;
                while (Now - ts0 < 1f)
                {
                    yield return null;
                    float r1 = tr.eulerAngles.z;
                    acc += Mathf.DeltaAngle(r0, r1);
                    r0 = r1;
                    frames++;
                }
                L(new J().Str("ev", "saw_spin").Num("deg_per_frame", acc / frames).Int("frames", frames)
                    .Num("speed", Fld<float>(tgt, "m_Speed")).Bool("clockwise", Fld<bool>(tgt, "m_RotateClockwise")));
            }
            m_Phase = "drop";
            Place(new Vector2(aim.x, aim.y + 3f));
            float t0 = Now, nt = 0f;
            while (!m_Ch.IsDead.Value && Now - t0 < 4f)
            {
                yield return null;
                if (Now - t0 >= nt) { Track(); nt += 0.25f; }
            }
            if (!m_Ch.IsDead.Value) { L(new J().Str("ev", "error").Str("msg", "not dead")); yield break; }
            float td = Now, tdr = Rt;
            yield return Wait(0.3f);
            yield return Shot("death");
            yield return WaitOpen(UIScreenInfo.END_SCREEN, 4f);
            L(new J().Str("ev", "end_screen").Bool("open", Open(UIScreenInfo.END_SCREEN)).Num("after_death", Now - td).Num("after_death_rt", Rt - tdr));
            yield return Wait(1f);
            m_Phase = "";
        }

        IEnumerator MaceScene()
        {
            yield return Play();
            var root = Block("Middle_1");
            yield return null;
            yield return null;
            var ts = Targets(root, typeof(Mace));
            L(new J().Str("ev", "targets").Str("cls", "Mace").Int("n", ts.Count));
            if (ts.Count == 0) yield break;
            var m = (Mace)ts[0];
            // 狼牙棒是 Smart 的：角色进了它下面 7x10 的范围才动。先把角色放到它左边 2.5 的地面上（在范围里、砸不到），看 4 秒路径
            m_Phase = "path";
            var mp0 = m.transform.position;
            var g0 = Ray(new Vector2(mp0.x - 2.5f, mp0.y - 1.5f), Vector2.down, 30f, LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME), false);
            L(new J().Str("ev", "side_ground").Bool("hit", g0.HasValue).Num("gy", g0.HasValue ? g0.Value.point.y - Y0 : 0f));
            if (!g0.HasValue) yield break;
            Place(new Vector2(mp0.x - 2.5f, g0.Value.point.y + 1f));
            float t0 = Now, ymin = 1e9f, ymax = -1e9f, xs = 0f, nextS = 0f;
            var samples = new List<string>();
            while (Now - t0 < 4f)
            {
                yield return null;
                var p = m.transform.position;
                ymin = Mathf.Min(ymin, p.y);
                ymax = Mathf.Max(ymax, p.y);
                xs = p.x;
                if (Now - t0 >= nextS) { samples.Add(N(p.y - Y0)); nextS += 0.25f; }
            }
            L(new J().Str("ev", "path").Num("x", xs - X0).Num("y_min", ymin - Y0).Num("y_max", ymax - Y0).Str("y_every_0.25s", string.Join(",", samples)));
            m_Phase = "slam";
            var mp = m.transform.position;
            var g = Ray(new Vector2(mp.x, mp.y - 1.5f), Vector2.down, 30f, LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME), false);
            L(new J().Str("ev", "ground").Bool("hit", g.HasValue).Num("gy", g.HasValue ? g.Value.point.y - Y0 : 0f));
            if (!g.HasValue) yield break;
            float tw = Now;
            while (m.transform.position.y < ymax - 0.5f && Now - tw < 6f) yield return null;
            var anim = Fld<Animator>(m, "m_Animator");
            bool smile0 = anim.GetCurrentAnimatorStateInfo(0).IsName("Smile");
            Place(new Vector2(mp.x, g.Value.point.y + 1f));
            float t1 = Now, nt1 = 0f;
            var pf0 = Fld<PathFollower>(m, "m_PathFollower");
            while (!m_Ch.IsDead.Value && Now - t1 < 8f)
            {
                yield return null;
                if (Now - t1 >= nt1)
                {
                    Track();
                    L(new J().Str("ev", "mace_track").Num("y", m.transform.position.y - Y0).Bool("stopped", pf0 != null && pf0.Stopped));
                    nt1 += 0.5f;
                }
            }
            if (!m_Ch.IsDead.Value) { L(new J().Str("ev", "error").Str("msg", "not dead")); yield break; }
            float yk = m.transform.position.y;
            float td = Now, tdr = Rt;
            yield return Wait(0.3f);
            yield return Shot("death");
            yield return Wait(0.7f);
            var pf = Fld<PathFollower>(m, "m_PathFollower");
            L(new J().Str("ev", "mace_after").Bool("smile_before", smile0).Bool("smile", anim.GetCurrentAnimatorStateInfo(0).IsName("Smile"))
                .Num("y_at_kill", yk - Y0).Num("y_after_1s", m.transform.position.y - Y0).Bool("stopped", pf != null && pf.Stopped)
                .Num("char_scale_y", m_Ch.transform.localScale.y));
            yield return WaitOpen(UIScreenInfo.END_SCREEN, 4f);
            L(new J().Str("ev", "end_screen").Bool("open", Open(UIScreenInfo.END_SCREEN)).Num("after_death", Now - td).Num("after_death_rt", Rt - tdr));
            m_Phase = "";
        }

        static int PoolN()
        {
            var pool = ObjectPool.Instance;
            if (pool == null || !pool.HasPool(PoolTag.ChestCoins)) return -1;
            return Fld<Dictionary<PoolTag, Queue<Collectable>>>(pool, "m_poolDictionary")[PoolTag.ChestCoins].Count;
        }

        IEnumerator ChestScene()
        {
            yield return Play();
            var root = Block("Middle_9");
            yield return null;
            yield return null;
            var ts = Targets(root, typeof(Chest));
            L(new J().Str("ev", "targets").Str("cls", "Chest").Int("n", ts.Count));
            if (ts.Count == 0) yield break;
            var c = (Chest)ts[0];
            // 宝箱是 7x7 的触发器、上面一排金币也是触发器，射线挑不出来：直接把角色放进触发器（宝箱位置往上 1.5）
            var cp = c.transform.position;
            var aim = new Vector2(cp.x, cp.y - 1.5f);
            L(new J().Str("ev", "aim").Bool("hit", true).Num("ax", aim.x - X0).Num("ay", aim.y - Y0));
            int coin0 = GameManager.Singleton.m_Coin.Value;
            L(new J().Str("ev", "pool").Str("at", "before").Int("n", PoolN()).Int("coin", coin0));
            m_Phase = "open";
            Place(new Vector2(aim.x, aim.y + 3f));
            float t0 = Now;
            CoinRigidbody2D[] coins = new CoinRigidbody2D[0];
            while (Now - t0 < 5f)
            {
                yield return null;
                coins = c.GetComponentsInChildren<CoinRigidbody2D>(false);
                if (coins.Length > 0) break;
            }
            L(new J().Str("ev", "coins_spawned").Int("n", coins.Length).Int("pool_left", PoolN())
                .Bool("chest_open", Fld<Animator>(c, "m_Animator").GetBool("Open")));
            if (coins.Length == 0) yield break;
            yield return Wait(0.1f);
            var vs = coins.Select(k => N(k.Rigidbody2D.linearVelocity.x) + ":" + N(k.Rigidbody2D.linearVelocity.y));
            L(new J().Str("ev", "coin_vel").Str("v", string.Join(";", vs)).Num("mass", coins[0].Rigidbody2D.mass)
                .Num("gravity_scale", coins[0].Rigidbody2D.gravityScale));
            yield return Wait(0.5f);
            yield return Shot("coins");
            foreach (var at in new[] { 2f, 4f, 8f })
            {
                while (Now - t0 < at) yield return Wait(0.1f);
                L(new J().Str("ev", "pool").Str("at", "t" + (int)at).Int("n", PoolN()).Int("coin", GameManager.Singleton.m_Coin.Value - coin0));
            }
            LogCoinImage(false);
            m_Phase = "";
        }

        void LogCoinImage(bool withVisible)
        {
            var ci = FindAnyObjectByType<UICoinImage>(FindObjectsInactive.Include);
            var d = new J().Str("ev", "coin_image").Bool("enabled", ci != null && ci.enabled)
                .Str("state", ci != null ? State(ci.GetComponent<Animator>(), k_States) : "none");
            if (withVisible) d.Bool("visible", ci != null && ci.enabled && ci.gameObject.activeInHierarchy);
            L(d);
        }

        // ---------------- ui ----------------

        IEnumerator Ui()
        {
            foreach (var w in new[] { new[] { "Info Button", "Info Window", "info" }, new[] { "Help Button", "Help Window", "help" } })
            {
                m_Phase = w[2];
                Click(w[0], "Start Screen");
                yield return Wait(1f);
                yield return Shot(w[2]);
                var wgo = GameObject.Find(w[1]);
                var uw = wgo != null ? wgo.GetComponent<UIWindow>() : null;
                if (uw != null)
                {
                    var wa = Fld<Animator>(uw, "m_Animator");
                    var wcg = Fld<CanvasGroup>(uw, "m_CanvasGroup");
                    var si = wa.GetCurrentAnimatorStateInfo(0);
                    L(new J().Str("ev", "win_dbg").Str("state", si.IsName("Open") ? "Open" : si.IsName("Close") ? "Close" : "?").Num("nt", si.normalizedTime)
                        .Bool("open", Fld<bool>(uw, "m_Open")).Bool("cg", wcg != null && wcg.interactable).Bool("anim_open", wa.GetBool("Open")));
                }
                Click("Close Button", w[1]);
                yield return Wait(1f);
            }
            m_Phase = "share";
            Click("Share Button", "Start Screen");
            yield return Wait(1f);
            var bgGo = GameObject.Find("Share Buttons Background");
            Animator bg = bgGo != null ? bgGo.GetComponent<Animator>() : null;
            L(new J().Str("ev", "share_panel").Str("state", State(bg, k_States)));
            yield return Shot("share");
            foreach (var b in new[] { "Share Twitter Button", "Share Google Plus Button", "Share Facebook Button" })
            {
                Click(b, "Start Screen");
                yield return Wait(0.3f);
            }
            Click("Share Button", "Start Screen");
            yield return Wait(1f);
            L(new J().Str("ev", "share_panel").Str("state", State(bg, k_States)));
            m_Phase = "sound";
            yield return Play();
            Click("Pause Button", "In-Game Screen");
            yield return WaitOpen(UIScreenInfo.PAUSE_SCREEN, 3f);
            yield return Wait(1f);
            L(new J().Str("ev", "time_scale").Num("v", Time.timeScale));
            for (int i = 0; i < 2; i++)
            {
                Click("Sound Button", "Pause Screen");
                yield return Wait(0.5f);
                var sb = (UISoundButton)Btn("Sound Button", "Pause Screen");
                var sp = sb.image.sprite;
                L(new J().Str("ev", "sound_state").Bool("audio", GameManager.Singleton.audioEnabled).Num("listener", AudioListener.volume)
                    .Str("sprite", sp != null ? sp.name : "null").Bool("is_disabled_sprite", sp == Fld<Sprite>(sb, "m_DisabledSoundSprite")));
                yield return Shot("sound_" + i);
            }
            Click("Resume Button", "Pause Screen");
            yield return WaitOpen(UIScreenInfo.IN_GAME_SCREEN, 3f);
            yield return Wait(1f);
            LogCoinImage(true);
            m_Phase = "escape";
            for (int i = 0; i < 2; i++)
            {
                string method = "";
                yield return Escape(v => method = v);
                yield return Wait(0.6f);
                L(new J().Str("ev", "escape").Int("i", i).Str("method", method).Bool("pause_open", Open(UIScreenInfo.PAUSE_SCREEN)).Num("time_scale", Time.timeScale));
            }
            // 安卓返回键：Unity 文档写明 Android 返回键 = KeyCode.Escape，走上面同一条 Cancel 路径，Linux 上没法单独发
            m_Phase = "back";
            L(new J().Str("ev", "back").Str("na", "unity android back = Escape"));
            m_Phase = "";
        }

        // ---------------- exit / exit_check ----------------

        IEnumerator Exit()
        {
            yield return Play();
            yield return Hold(true, 1.0f);
            yield return Wait(0.8f);
            Click("Pause Button", "In-Game Screen");
            yield return WaitOpen(UIScreenInfo.PAUSE_SCREEN, 3f);
            yield return Wait(1f);
            Click("Sound Button", "Pause Screen");
            yield return Wait(0.3f);
            m_Phase = "pause_exit";
            Click("Exit Button", "Pause Screen");
            yield return Wait(1f);
            L(new J().Str("ev", "alive").Bool("v", true));
            m_Phase = "home";
            Click("Home Button", "Pause Screen");
            bool ok = false;
            yield return WaitOpen(UIScreenInfo.START_SCREEN, 8f, v => ok = v);
            yield return Wait(1f);
            var gm = GameManager.Singleton;
            L(new J().Str("ev", "pre_exit").Bool("start_open", ok).Int("coin", gm.m_Coin.Value).Num("score", Fld<float>(gm, "m_Score"))
                .Num("high", Fld<float>(gm, "m_HighScore")).Num("last", Fld<float>(gm, "m_LastScore")).Bool("audio", gm.audioEnabled));
            m_Phase = "start_exit";
            Click("Exit Button", "Start Screen");
            yield return Wait(3f);
            L(new J().Str("ev", "no_quit"));
            m_Phase = "";
        }

        void ExitCheck()
        {
            var gm = GameManager.Singleton;
            L(new J().Str("ev", "loaded").Int("coin", gm.m_Coin.Value).Num("last", Fld<float>(gm, "m_LastScore"))
                .Num("high", Fld<float>(gm, "m_HighScore")).Bool("audio", gm.audioEnabled));
        }

        // ---------------- ui_tour：照 Godot scripts/bench/ui_tour.gd ----------------

        void Say(string s)
        {
            var line = string.Format("UITOUR|{0:F2}|{1}", Time.realtimeSinceStartup, s);
            Debug.Log(line);
            m_TourLines.Add(line);
            L(new J().Str("ev", "tour").Str("msg", s));
        }

        IEnumerator TourShot(string name)
        {
            yield return Shot(name, name);
            Say("shot " + name);
        }

        // Godot 版用真鼠标事件，1 秒内没切界面才退回直接调回调；这里用 ExecuteEvents（和真点同一条 UI 事件路径），同样等 1 秒看界面
        IEnumerator TourClick(Button btn, string label, UIScreenInfo want)
        {
            Press(btn);
            float t = 0f;
            while (t < 1f)
            {
                if (Open(want)) { Say("click " + label + " ok（ExecuteEvents）"); yield break; }
                yield return Wait(0.1f);
                t += 0.1f;
            }
            Say("click " + label + ": 1 秒内没切到界面 " + want + "，改为直接调按钮回调");
            btn.onClick.Invoke();
        }

        IEnumerator Tour()
        {
            float t = 0f;
            while (!Open(UIScreenInfo.START_SCREEN))
            {
                yield return Wait(0.2f);
                t += 0.2f;
                if (t > 30f) { Say("开始界面 30 秒没出来"); yield return TourEnd(); yield break; }
            }
            yield return Wait(2f);
            yield return TourShot("ui_start.png");
            yield return TourClick(Fld<Button>(Screen_(UIScreenInfo.START_SCREEN), "PlayButton"), "Play", UIScreenInfo.IN_GAME_SCREEN);
            m_Right = true;
            yield return Wait(1.5f);
            m_Right = false;
            yield return TourShot("ui_ingame.png");
            yield return TourClick(Fld<Button>(Screen_(UIScreenInfo.IN_GAME_SCREEN), "PauseButton"), "Pause", UIScreenInfo.PAUSE_SCREEN);
            yield return Wait(1.5f);
            yield return TourShot("ui_pause.png");
            Say("time_scale 暂停时 = " + Time.timeScale);
            yield return TourClick(Fld<Button>(Screen_(UIScreenInfo.PAUSE_SCREEN), "ResumeButton"), "Resume", UIScreenInfo.IN_GAME_SCREEN);
            Say("time_scale 继续后 = " + Time.timeScale);
            m_Right = true;
            t = 0f;
            var es = Screen_(UIScreenInfo.END_SCREEN);
            var ch = FindAnyObjectByType<RedCharacter>();
            bool deathShot = false;
            while (!es.IsOpen && t < 40f)
            {
                yield return Wait(0.05f);
                t += 0.05f;
                if (!deathShot && ch != null && ch.IsDead.Value)
                {
                    deathShot = true;
                    yield return Wait(0.3f);
                    t += 0.3f;
                    yield return TourShot("ui_death.png");
                }
            }
            m_Right = false;
            if (!es.IsOpen) { Say("40 秒没死，结束界面没出来"); yield return TourEnd(); yield break; }
            var gm = GameManager.Singleton;
            Say(string.Format("点继续后 {0:F1} 秒角色掉水死亡、结束界面打开；分数 {1} 金币 {2} 最高分 {3}", t, Fld<float>(gm, "m_Score"), gm.m_Coin.Value, Fld<float>(gm, "m_HighScore")));
            yield return Wait(2f);
            yield return TourShot("ui_end.png");
            yield return TourClick(Fld<Button>(es, "ResetButton"), "Reset", UIScreenInfo.IN_GAME_SCREEN);
            m_Right = true;
            yield return Wait(3f);
            m_Right = false;
            yield return TourShot("ui_restart.png");
            yield return TourEnd();
        }

        IEnumerator TourEnd()
        {
            try { File.WriteAllText(Path.Combine(BenchHooks.OutDir, "ui_tour.log"), string.Join("\n", m_TourLines) + "\n"); }
            catch (Exception e) { Debug.Log("G1_ERR|tour log " + e.Message); }
            yield return Quit();
        }
    }
}
