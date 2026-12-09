using System;
using System.Collections.Generic;

namespace YCloud
{
    internal static class CloudLayerStates
    {
        internal const int Off = 1, Frozen = 2;

        // 一次操作可能改多个层或同一层的多个标志。只传播确实改变且未回滚的那一位。
        internal static Dictionary<T, int> Plan<T>(IEnumerable<(T Id, int Mask, int Value)> changes,
            Func<T, IReadOnlyList<T>> batch, Func<T, int> state) where T : struct
        {
            var result = new Dictionary<T, int>();
            foreach (var entry in changes)
            {
                var members = batch(entry.Id);
                if (members == null) continue;
                int mask = entry.Mask & ~(state(entry.Id) ^ entry.Value);
                if (mask == 0) continue;
                foreach (var id in members)
                    SetBits(id, mask, entry.Value);
            }
            return result;

            void SetBits(T id, int mask, int value)
            {
                if (!result.TryGetValue(id, out int old)) old = state(id);
                result[id] = (old & ~mask) | (value & mask);
            }
        }
    }
}
