// EXP-0078 跑测模式的伪随机数：mulberry32（JS 里常见那个），和 Godot 版逐位一致（BENCH-SPEC.md 第 3 节）。
// 状态是 32 位无符号整数；Next01() 返回 [0,1) 的双精度；Range / RangeInt 的公式两边写法一样。
namespace RedRunner.Bench
{
    public sealed class BenchRandom
    {
        uint m_State;

        public BenchRandom(uint seed) { m_State = seed; }

        public double Next01()
        {
            unchecked
            {
                m_State += 0x6D2B79F5u;
                uint t = m_State;
                t = (t ^ (t >> 15)) * (t | 1u);
                t ^= t + (t ^ (t >> 7)) * (t | 61u);
                return (t ^ (t >> 14)) / 4294967296.0;
            }
        }

        // 浮点 range(a,b) = a + (b-a)*next01()（双精度算完再转 float）
        public float Range(float a, float b) { return (float)(a + ((double)b - a) * Next01()); }

        // 整数 range(a,b) = a + floor((b-a)*next01())，和 Unity Random.Range(int,int) 一样不含上界
        public int RangeInt(int a, int b) { return a + (int)System.Math.Floor((b - a) * Next01()); }
    }
}
