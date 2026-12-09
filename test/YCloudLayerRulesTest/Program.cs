using System;
using System.Collections.Generic;
using System.Linq;
using YCloud;

internal static class Program
{
    private static void Check(bool ok, string reason)
    {
        if (!ok) throw new InvalidOperationException(reason);
    }

    private static void Main()
    {
        var layers = new Dictionary<string, CloudLayerNames>(StringComparer.OrdinalIgnoreCase);
        CloudLayerNames Bind(string c, string m, string overall = null)
        {
            var n = CloudLayerNames.Resolve(c, m, name => layers.TryGetValue(name, out var p) ? p : null,
                layers.ContainsKey, overall: overall);
            foreach (string name in new[] { n.Cloud, n.Mark, n.Overall }.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                if (layers.TryGetValue(name, out var old))
                    Check(old != null && old.Cloud == n.Cloud && old.Mark == n.Mark && old.Overall == n.Overall,
                        "rebound existing layer " + name);
                layers[name] = n;
            }
            return n;
        }
        void Pair(string c, string m, string c2, string m2)
        {
            layers.Clear();
            // 一个同名的普通图层不能被征用为自动派生的标注层。
            layers[c2 + "-Y"] = null;
            var a = Bind(c, m);
            var b = Bind(c2, m2);
            Check(new[] { a.Cloud, a.Mark, b.Cloud, b.Mark }.Distinct(StringComparer.OrdinalIgnoreCase).Count() == 4, "shared pick layer");
            Check(Bind(c.ToLowerInvariant(), m).Cloud == a.Cloud && Bind(c2, m2).Mark == b.Mark, "raw names drifted");
            Check(Bind(b.Cloud, b.Mark).Cloud == b.Cloud && Bind(a.Cloud, a.Mark).Mark == a.Mark, "actual names drifted");
        }
        Pair("DIM_MODI-Y20261201", "MARK", "DIM_MODI-Y20261207", "MARK");
        Pair("A", "DIM_MODI-Y", "B", "DIM_MODI-Y");
        Pair("DIM_MODI-P", "DATE1", "DIM_MODI-P", "DATE2");
        Pair("CUSTOM-P", "DATE1", "CUSTOM-P", "DATE2");
        Pair("A", "X", "B", "Y");
        var occupied = CloudLayerNames.Resolve("NEW", "OLD-MARK", _ => null,
            n => n == "OLD-MARK", n => n == "OLD-MARK");
        Check(occupied.Cloud == "NEW" && occupied.Mark == "NEW-Y", "borrowed a populated legacy layer");
        layers.Clear();
        Bind("A", "X"); Bind("B", "Y");
        var both = Bind("A", "Y");
        Check(Bind("A", "Y").Mark == both.Mark && layers["A"].Mark == "X" && layers["Y"].Cloud == "B", "crossed existing pairs");
        var large = Bind(new string('A', 255), "X");
        Check(large.Mark.Length <= 255, "too long");
        var today = new DateTime(2026, 12, 9);
        Check(CloudLayerNames.ForDate("CUSTOM-20261208", today) == "CUSTOM-20261209" &&
            CloudLayerNames.ForDate("CUSTOM-20261209", today) == "CUSTOM-20261209" &&
            CloudLayerNames.ForDate("CUSTOM", today) == "CUSTOM-20261209", "日期没有正确滚动");
        Check(CloudLayerNames.ForDate(new string('A', 255), today).Length == 255, "带日期的默认名超长");
        layers.Clear();
        var a3 = Bind("C-20261209", "M-20261209", "O-20261209");
        var b3 = Bind("C-20261209", "M-20261209", "O2-20261209");
        var c3 = Bind("C-20261209", "M2-20261209", "O-20261209");
        var allNames = new[] { a3, b3, c3 }.SelectMany(n => new[] { n.Cloud, n.Mark, n.Overall }).ToArray();
        Check(allNames.Distinct(StringComparer.OrdinalIgnoreCase).Count() == 9 &&
            allNames.All(n => n.EndsWith("-20261209", StringComparison.Ordinal)), "换其中一层后各批不得混用，仍需保留日期后缀");
        Check(Bind(b3.Cloud, b3.Mark, b3.Overall).Cloud == b3.Cloud &&
            Bind("C-20261209", "M2-20261209", "O-20261209").Overall == c3.Overall, "三层批次未复用");

        // 0/1 和 2/3 分别是两批可见图元会命中的两个层，4 是任意无关图层。
        const int off = CloudLayerStates.Off, frozen = CloudLayerStates.Frozen;
        int[] state = { 0, 0, 0, 0, 0 };
        int[] Members(int id) => id < 4 ? new[] { id, id ^ 1 } : null;
        void Apply(params (int Id, int Mask, int Value)[] events)
        {
            foreach (var e in CloudLayerStates.Plan(events, Members, id => state[id])) state[e.Key] = e.Value;
        }
        void Change(int id, int flag, bool set)
        {
            int other = state[id ^ 2];
            state[id] = set ? state[id] | flag : state[id] & ~flag;
            Apply((id, flag, state[id]));
            Check(state[id] == state[id ^ 1] && state[id ^ 2] == other && state[id ^ 3] == other &&
                state[4] == 0, "operation crossed batches or left a label");
        }
        for (int id = 0; id < 4; id++)
            foreach (int flag in new[] { off, frozen })
            {
                Change(id, flag, true);
                Change(id ^ 2, flag == off ? frozen : off, true);
                Change(id ^ 1, flag, false);
                Change(id ^ 3, flag == off ? frozen : off, false);
                Check(state.All(s => s == 0), "state not restored");
            }
        // 11 后紧接 4，再开层时不可误解冻。同命令多步以及回滚后的旧通知。
        Change(0, off, true); Change(1, frozen, true); Change(0, off, false);
        Check(state[0] == frozen && state[1] == frozen, "ON thawed layer");
        Change(1, frozen, false);
        Apply((0, off, off));
        Check(state.All(s => s == 0), "rolled back change replayed");
        state[0] = off; state[1] = frozen;
        Apply((0, off, off), (1, frozen, frozen));
        Check(state[0] == (off | frozen) && state[1] == (off | frozen) && state[2] == 0, "lost separate flag changes");
        int[] linked = new int[7];
        int[] Batch(int id) => id == 6 ? null : id < 3 ? new[] { 0, 1, 2 } : new[] { 3, 4, 5 };
        for (int i = 0; i < 6; i++)
        foreach (int flag in new[] { off, frozen })
        foreach (int value in new[] { flag, 0 })
        {
            linked[i] = value;
            foreach (var item in CloudLayerStates.Plan(new[] { (i, flag, value) }, Batch, id => linked[id]))
                linked[item.Key] = item.Value;
            Check(linked.Select((mask, id) => mask == (id / 3 == i / 3 ? value : 0)).All(match => match),
                "独立整体层的开关或冻结传播错误");
        }
        Console.WriteLine("PASS: layer naming, collisions, both pick directions, OFF/ON, FREEZE/THAW, combined states and rollback");
    }
}
