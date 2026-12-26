// 极简 JSON 拼接（JsonUtility 不支持字典）。照抄 exp/realistic-scene/unity/Assets/Scripts/Bench.cs 末尾的 J 类（复制，不引用原文件），
// 只多了一个命名空间。
using System;
using System.Collections.Generic;
using System.Globalization;

namespace RedRunner.Bench
{
    public class J
    {
        readonly List<string> parts = new List<string>();
        static string Q(string s) => "\"" + (s ?? "").Replace("\\", "\\\\").Replace("\"", "\\\"").Replace("\n", "\\n") + "\"";
        public J Str(string k, string v) { parts.Add(Q(k) + ":" + Q(v)); return this; }
        public J Num(string k, double v) { parts.Add(Q(k) + ":" + Math.Round(v, 3).ToString(CultureInfo.InvariantCulture)); return this; }
        public J Int(string k, long v) { parts.Add(Q(k) + ":" + v.ToString(CultureInfo.InvariantCulture)); return this; }
        public J Bool(string k, bool v) { parts.Add(Q(k) + ":" + (v ? "true" : "false")); return this; }
        public J Obj(string k, J v) { parts.Add(Q(k) + ":" + v); return this; }
        public J Merge(J o) { if (o != null) parts.AddRange(o.parts); return this; }
        public override string ToString() => "{" + string.Join(",", parts) + "}";
    }
}
