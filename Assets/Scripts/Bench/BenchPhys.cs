// EXP-0078 G2 物理对齐用的两个跑测工具（BENCH-SPEC.md 第 9 节）。只在配置里写了 trace=1 / probe=1 时由 BenchBot 调用，默认不建、不跑。
//   trace=1：开跑后前 trace_secs（默认 25）秒，每个物理帧（FixedUpdate，物理步之前）往 <外部目录>/trace.log 写一行 JSON：
//     {"ev":"tr","f":物理帧序号,"ft":f*固定步长,"t_run","uf":开跑后的渲染帧数,"x","y","vx","vy","g":着地 1/0,
//      "under":脚下 Ground 碰撞体所在物体名（没有是 "-"）,"rs":m_CurrentRunSpeed,"sv":m_CurrentSmoothVelocity,"jr":有没有待执行的跳}
//     位置用 Rigidbody2D.position（物理位置；角色开了插值，FixedUpdate 里 transform.position 是上一渲染帧的插值结果）。
//   probe=1：不跑机器人规则，先把角色放到 Start 块 GrassMid 平地左端（probe_x=28.6, probe_y=3.5；开跑处到这里有坑和坡，3 秒跑不完平地），按步数做三项实测，打一个 {"ev":"probe",...} 后结束（BenchRunner 见 Done 后打 done 并退出）：
//     1. 静止着地 25 个物理步 → horizontal=1 跑 150 步（3 秒）→ 记这一刻的 vx = run_speed
//     2. horizontal=0 停稳 25 步 → 请求一次跳（走原版 Jump）→ 每步记 y；jump_h = 最高点 − 起跳点，air_t = 离地到落回起跳高度的时间
//     3. 停稳 25 步 → 把角色放到起跳点上方 6 个单位、速度清零 → 25 步（0.5 秒）后 g = −vy / 0.5（含角色的 gravityScale）
using System.Globalization;
using System.IO;
using System.Reflection;
using UnityEngine;
using RedRunner.Characters;
using RedRunner.Utilities;

namespace RedRunner.Bench
{
    public class BenchPhys
    {
        public static bool Done;

        readonly RedCharacter m_Char;
        readonly Rigidbody2D m_Rb;
        readonly int m_GroundMask;
        readonly FieldInfo m_FRs, m_FSv;
        readonly int m_Frame0;
        readonly float m_TraceSecs;
        StreamWriter m_Trace;
        int m_F;

        public BenchPhys(RedCharacter c)
        {
            m_Char = c;
            m_Rb = c.Rigidbody2D;
            m_GroundMask = LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME);
            var bf = BindingFlags.Instance | BindingFlags.NonPublic | BindingFlags.Public;
            m_FRs = typeof(RedCharacter).GetField("m_CurrentRunSpeed", bf);
            m_FSv = typeof(RedCharacter).GetField("m_CurrentSmoothVelocity", bf);
            m_Frame0 = Time.frameCount;
            m_TraceSecs = BenchHooks.F("trace_secs", 25f);
            if (BenchHooks.Trace)
                m_Trace = new StreamWriter(Path.Combine(BenchHooks.OutDir, "trace.log"), false);
        }

        float Fv(FieldInfo f) => f != null ? (float)f.GetValue(m_Char) : float.NaN;

        string Under()
        {
            var b = m_Char.Collider2D.bounds;
            var f = new ContactFilter2D();
            f.SetLayerMask(m_GroundMask);
            f.useTriggers = false;
            var hits = new System.Collections.Generic.List<RaycastHit2D>();
            if (Physics2D.Raycast(new Vector2(b.center.x, b.min.y + 0.05f), Vector2.down, f, hits, 0.3f) > 0)
                return hits[0].collider.gameObject.name;
            return "-";
        }

        // 每个物理帧（FixedUpdate 开头）调一次
        public void Frame()
        {
            if (m_Trace != null)
            {
                float tr = BenchRunner.TRunNow;
                if (tr > m_TraceSecs) { m_Trace.Close(); m_Trace = null; }
                else
                {
                    var p = m_Rb.position;
                    var v = m_Rb.linearVelocity;
                    m_Trace.WriteLine(new J().Str("ev", "tr").Int("f", m_F).Num("ft", m_F * Time.fixedDeltaTime).Num("t_run", tr)
                        .Int("uf", Time.frameCount - m_Frame0).Num("x", p.x).Num("y", p.y).Num("vx", v.x).Num("vy", v.y)
                        .Int("g", m_Char.GroundCheck.IsGrounded ? 1 : 0).Str("under", Under())
                        .Num("rs", Fv(m_FRs)).Num("sv", Fv(m_FSv)).Int("jr", BenchHooks.JumpPending ? 1 : 0).ToString());
                    if (m_F % 50 == 0) m_Trace.Flush();
                }
            }
            m_F++;
            if (BenchHooks.Probe) ProbeStep();
        }

        // ---------------- probe ----------------
        int m_Ph, m_K;
        float m_RunSpeed = float.NaN, m_JumpH = float.NaN, m_AirT = float.NaN, m_G = float.NaN;
        float m_Y0, m_YMax, m_TUp = -1f, m_RunX0, m_RunX, m_PrevY, m_PrevVy;
        float m_Rt0 = -1f; int m_Uf0;

        bool m_Placed;

        void Place(Vector2 np)
        {
            m_Rb.position = np;
            m_Char.transform.position = new Vector3(np.x, np.y, m_Char.transform.position.z);
            m_Rb.linearVelocity = Vector2.zero;
        }

        bool Settled() => m_Char.GroundCheck.IsGrounded && Mathf.Abs(m_Rb.linearVelocity.y) < 0.01f && Mathf.Abs(m_Rb.linearVelocity.x) < 0.01f;

        void ProbeStep()
        {
            if (Done) return;
            if (m_Rt0 < 0f) { m_Rt0 = Time.realtimeSinceStartup; m_Uf0 = Time.frameCount; }
            float dt = Time.fixedDeltaTime;
            var p = m_Rb.position;
            var v = m_Rb.linearVelocity;
            switch (m_Ph)
            {
                case 0:  // 先放到 Start 块里最长的一段平地（GrassMid，x≈28.3～48.6、地面 y≈3.02）左端，静止着地 25 步
                    BenchHooks.BotHorizontal = 0f;
                    if (!m_Placed) { m_Placed = true; Place(new Vector2(BenchHooks.F("probe_x", 28.6f), BenchHooks.F("probe_y", 3.5f))); break; }
                    m_K = Settled() ? m_K + 1 : 0;
                    if (m_K >= 25) { m_Ph = 1; m_K = 0; m_RunX0 = p.x; BenchHooks.BotHorizontal = 1f; }
                    break;
                case 1:  // 跑 150 步（3 秒）
                    BenchHooks.BotHorizontal = 1f;
                    if (m_K >= 150) { m_RunSpeed = v.x; m_RunX = p.x - m_RunX0; m_Ph = 2; m_K = 0; BenchHooks.BotHorizontal = 0f; }
                    else m_K++;
                    break;
                case 2:  // 停稳 25 步后跳
                    BenchHooks.BotHorizontal = 0f;
                    m_K = Settled() ? m_K + 1 : 0;
                    if (m_K >= 25) { m_Y0 = p.y; m_YMax = p.y; m_TUp = -1f; m_K = 0; m_Ph = 3; BenchHooks.RequestJump(); }
                    break;
                case 3:  // 跳：每步记 y
                    m_K++;
                    if (p.y > m_YMax) m_YMax = p.y;
                    if (m_TUp < 0f && v.y > 0f) m_TUp = m_K * dt;  // 速度已被 Jump() 改成向上、下一步开始升高
                    else if (m_TUp >= 0f && m_K * dt > m_TUp + dt && p.y <= m_Y0 + 0.02f)
                    {
                        // 落回起跳高度：在上一步和这一步之间按上一步的下落速度插值出穿过 y0 的时刻
                        float frac = m_PrevVy < 0f ? Mathf.Clamp01((m_PrevY - m_Y0) / (-m_PrevVy * dt)) : 1f;
                        m_AirT = (m_K - 1) * dt + frac * dt - m_TUp; m_JumpH = m_YMax - m_Y0; m_Ph = 4; m_K = 0;
                    }
                    else if (m_K > 200) { m_Ph = 4; m_K = 0; }
                    m_PrevY = p.y; m_PrevVy = v.y;
                    break;
                case 4:  // 停稳 25 步后放到 6 个单位高处
                    m_K = Settled() ? m_K + 1 : 0;
                    if (m_K >= 25)
                    {
                        Place(new Vector2(p.x, m_Y0 + 6f));
                        m_K = 0; m_Ph = 5;
                    }
                    break;
                case 5:  // 25 步（0.5 秒）自由下落
                    m_K++;
                    if (m_K >= 25)
                    {
                        m_G = -v.y / (m_K * dt);
                        Done = true;
                        if (m_Trace != null) { m_Trace.Close(); m_Trace = null; }  // 马上要退出，先把 trace 写完
                        float rt = Time.realtimeSinceStartup - m_Rt0;
                        BenchRunner.Log(new J().Str("ev", "probe").Num("run_speed", m_RunSpeed).Num("jump_h", m_JumpH).Num("air_t", m_AirT)
                            .Num("g", m_G).Num("run_x", m_RunX).Num("fixed_dt", dt).Num("fps", rt > 0f ? (Time.frameCount - m_Uf0) / rt : 0f)
                            .Num("gravity_scale", m_Rb.gravityScale));
                    }
                    break;
            }
        }
    }
}
