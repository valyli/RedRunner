// EXP-0078 跑测机器人（BENCH-SPEC.md 第 4 节）：一直往右（horizontal = 1.0），每个物理帧在着地时判断要不要跳，
// 跳的请求交给 BenchHooks，由 RedCharacter.Update 走原版 Jump()（速度、平滑、跳跃力都是原版参数）。
//   「脚下」= 角色主碰撞体 bounds 的底边中点；「身体中心」= 脚下往上 0.5。
//   坑：脚下往前 1.2 的点往下射线 3，打不到 Ground 层（非触发器）→ 跳
//   挡路：身体中心往前射线 1.0，打到 Ground 层或敌人（Spike / Saw / Mace / Water，按碰撞体所在物体或父物体上有 Enemy 组件认）→ 跳；含触发器（水是触发器）
//   卡住：横向速度 < 0.5 持续 0.3 秒 → 跳；两次跳之间至少 0.25 秒
// 规格之外补的一条（BENCH-CHANGES 第 3 节第 8 条）：只会往右跑的机器人过不了要左右来回跳着爬的竖井（Middle_6/9/11/14/15 都有），
//   连续 3 秒最远 x 没再前进 1 个单位 → 往前找落脚点（SurfaceAhead）瞬移过去，skips+1。
using System.Collections.Generic;
using UnityEngine;
using RedRunner.Characters;
using RedRunner.Enemies;
using RedRunner.Utilities;

namespace RedRunner.Bench
{
    public class BenchBot : MonoBehaviour
    {
        public static Vector3 LastGrounded;
        public static int JumpPit, JumpBlock, JumpStuck;  // 各原因触发的跳跃请求数（调试用）
        public const float SkipAfter = 3f, SkipProgress = 1f;
        float m_BestX, m_ProgressAt;

        RedCharacter m_Char;
        BenchPhys m_Phys;
        int m_GroundMask, m_GroundLayer;
        float m_Stuck, m_LastJump = -10f;
        readonly List<RaycastHit2D> m_Hits = new List<RaycastHit2D>();
        ContactFilter2D m_All;

        public void Init(RedCharacter c)
        {
            m_Char = c;
            m_GroundLayer = LayerMask.NameToLayer(GroundCheck.GROUND_LAYER_NAME);
            m_GroundMask = LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME);
            m_All = new ContactFilter2D { useTriggers = true };
            m_All.NoFilter();
            m_All.useTriggers = true;
            LastGrounded = c.transform.position;
            m_BestX = c.transform.position.x;
            m_ProgressAt = Time.fixedTime;
        }

        // 往前找落脚点：从 x+from 起每隔 1 个单位、从 y=80 往下射线 100，第一个打到 Ground 层非触发器的点（水、坑打不到 Ground，自然跳过）
        // 返回落脚点上方 1.0 的位置
        public static bool SurfaceAhead(float x, float from, float to, out Vector3 pos)
        {
            var f = new ContactFilter2D();
            f.SetLayerMask(LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME));
            f.useTriggers = false;
            var hits = new List<RaycastHit2D>();
            for (float d = from; d <= to; d += 1f)
            {
                hits.Clear();
                if (Physics2D.Raycast(new Vector2(x + d, 80f), Vector2.down, f, hits, 100f) > 0)
                {
                    pos = new Vector3(x + d, hits[0].point.y + 1f, 0f);
                    return true;
                }
            }
            pos = Vector3.zero;
            return false;
        }

        // 脚下 len 以内有没有 Ground
        public static bool GroundUnder(Vector3 p, float len)
        {
            var f = new ContactFilter2D();
            f.SetLayerMask(LayerMask.GetMask(GroundCheck.GROUND_LAYER_NAME));
            f.useTriggers = false;
            var hits = new List<RaycastHit2D>();
            return Physics2D.Raycast(p, Vector2.down, f, hits, len) > 0;
        }

        void Skip()
        {
            float x = m_Char.transform.position.x;
            if (SurfaceAhead(x, 2f, 40f, out var p))
            {
                m_Char.transform.position = p;
                m_Char.Rigidbody2D.linearVelocity = Vector2.zero;
                BenchHooks.Skips++;
                BenchRunner.Log(new J().Str("ev", "skip").Num("from_x", x).Num("to_x", p.x).Num("to_y", p.y));
            }
            m_ProgressAt = Time.fixedTime;
        }

        void FixedUpdate()
        {
            if (m_Char == null || !GameManager.Singleton.gameRunning) return;
            // trace=1 / probe=1（BENCH-SPEC 第 9 节）：先记这一物理帧的轨迹；probe 模式不跑下面的机器人规则
            if (BenchHooks.Trace || BenchHooks.Probe)
            {
                if (m_Phys == null) m_Phys = new BenchPhys(m_Char);
                m_Phys.Frame();
                if (BenchHooks.Probe) return;
            }
            var rb = m_Char.Rigidbody2D;
            if (m_Char.transform.position.x > m_BestX + SkipProgress) { m_BestX = m_Char.transform.position.x; m_ProgressAt = Time.fixedTime; }
            else if (Time.fixedTime - m_ProgressAt >= SkipAfter) { Skip(); return; }
            m_Stuck = Mathf.Abs(rb.linearVelocity.x) < 0.5f ? m_Stuck + Time.fixedDeltaTime : 0f;
            if (!m_Char.GroundCheck.IsGrounded) return;
            LastGrounded = m_Char.transform.position;
            if (Time.fixedTime - m_LastJump < 0.25f) return;

            var b = m_Char.Collider2D.bounds;
            var feet = new Vector2(b.center.x, b.min.y);
            bool pit = !GroundBelow(feet + new Vector2(1.2f, 0f), 3f);
            bool block = !pit && Blocked(feet + new Vector2(0f, 0.5f), 1.0f);
            bool stuck = !pit && !block && m_Stuck >= 0.3f;
            if (pit || block || stuck)
            {
                if (pit) JumpPit++; else if (block) JumpBlock++; else JumpStuck++;
                BenchHooks.RequestJump();
                m_LastJump = Time.fixedTime;
                m_Stuck = 0f;
            }
        }

        bool GroundBelow(Vector2 o, float len)
        {
            var f = new ContactFilter2D();
            f.SetLayerMask(m_GroundMask);
            f.useTriggers = false;
            m_Hits.Clear();
            return Physics2D.Raycast(o, Vector2.down, f, m_Hits, len) > 0;
        }

        bool Blocked(Vector2 o, float len)
        {
            m_Hits.Clear();
            int n = Physics2D.Raycast(o, Vector2.right, m_All, m_Hits, len);
            for (int i = 0; i < n; i++)
            {
                var c = m_Hits[i].collider;
                if (c == null || c.transform.IsChildOf(m_Char.transform)) continue;
                if (c.gameObject.layer == m_GroundLayer && !c.isTrigger) return true;
                if (c.GetComponentInParent<Enemy>() != null) return true;
            }
            return false;
        }
    }
}
