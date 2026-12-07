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
        CloudLayerNames Bind(string c, string m)
        {
            var n = CloudLayerNames.Resolve(c, m, name => layers.TryGetValue(name, out var p) ? p : null, layers.ContainsKey);
            foreach (string name in new[] { n.Cloud, n.Mark })
            {
                if (layers.TryGetValue(name, out var old))
                    Check(old != null && old.Cloud == n.Cloud && old.Mark == n.Mark, "rebound existing layer " + name);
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

        // 0/1 和 2/3 分别是两批可见图元会命中的两个层，4 是任意无关图层。
        const int off = CloudLayerStates.Off, frozen = CloudLayerStates.Frozen;
        int[] state = { 0, 0, 0, 0, 0 };
        int? Peer(int id) => id < 4 ? id ^ 1 : (int?)null;
        void Apply(params (int Id, int Mask, int Value)[] events)
        {
            foreach (var e in CloudLayerStates.Plan(events, Peer, id => state[id])) state[e.Key] = e.Value;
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
        Console.WriteLine("PASS: layer naming, collisions, both pick directions, OFF/ON, FREEZE/THAW, combined states and rollback");
    }
}
