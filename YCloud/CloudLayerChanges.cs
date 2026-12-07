using System;
using System.Collections.Generic;
using Autodesk.AutoCAD.DatabaseServices;
using static YCloud.CloudLayerStates;

namespace YCloud
{
    // 读取 CAD 实际的图层变化，因而支持 CAD、LISP、天正以及图层管理器，不依赖命令别名。
    internal sealed class CloudLayerChanges : IDisposable
    {
        private readonly Database db;
        private readonly Dictionary<ObjectId, int> previous = new Dictionary<ObjectId, int>();
        private readonly List<(ObjectId Id, int Mask, int Value)> changes = new List<(ObjectId, int, int)>();
        private bool applying;
        internal bool Suspended;
        internal bool CurrentLayerPreventedFreeze { get; private set; }
        internal bool Pending => changes.Count != 0;
        internal void DiscardPending() => changes.Clear();

        internal CloudLayerChanges(Database database)
        {
            db = database;
            db.ObjectOpenedForModify += OnOpen;
            db.ObjectModified += OnModified;
        }

        public void Dispose()
        {
            db.ObjectOpenedForModify -= OnOpen;
            db.ObjectModified -= OnModified;
        }

        private static int State(LayerTableRecord layer) => (layer.IsOff ? Off : 0) | (layer.IsFrozen ? Frozen : 0);

        private void OnOpen(object sender, ObjectEventArgs e)
        {
            if (e.DBObject is LayerTableRecord layer && !layer.IsErased && !layer.ExtensionDictionary.IsNull)
                previous[layer.ObjectId] = State(layer);
        }

        private void OnModified(object sender, ObjectEventArgs e)
        {
            if (!(e.DBObject is LayerTableRecord layer) || layer.IsErased || layer.ExtensionDictionary.IsNull) return;
            int value = State(layer);
            int mask = previous.TryGetValue(layer.ObjectId, out int old) ? old ^ value : Off | Frozen;
            previous[layer.ObjectId] = value;
            if (!applying && !Suspended && !layer.IsNewObject && !layer.IsUndoing && !layer.IsCancelling && mask != 0)
                changes.Add((layer.ObjectId, mask, value));
        }

        internal bool Flush()
        {
            if (applying || Suspended || !Pending) return false;
            applying = true;
            CurrentLayerPreventedFreeze = false;
            try
            {
                bool changed = false;
                using (var tx = db.TransactionManager.StartTransaction())
                {
                    ObjectId? Peer(ObjectId id)
                    {
                        if (!id.IsValid || id.IsErased) return null;
                        var source = (LayerTableRecord)tx.GetObject(id, OpenMode.ForRead);
                        var pair = CloudLayerPair.Read(source, tx);
                        return pair == null ? (ObjectId?)null : id == pair.Cloud ? pair.Mark : pair.Cloud;
                    }
                    var desired = Plan(changes, Peer, id => State((LayerTableRecord)tx.GetObject(id, OpenMode.ForRead)));
                    // 当前层不能被冻结；另一个成员也不单独冻结，避免留下半条云线。
                    var current = db.Clayer;
                    if (desired.TryGetValue(current, out int currentState) && (currentState & Frozen) != 0)
                    {
                        desired[current] = currentState & ~Frozen;
                        ObjectId? other = Peer(current);
                        if (other.HasValue) desired[other.Value] &= ~Frozen;
                        CurrentLayerPreventedFreeze = true;
                    }
                    foreach (var entry in desired)
                    {
                        var layer = (LayerTableRecord)tx.GetObject(entry.Key, OpenMode.ForRead);
                        int mask = State(layer) ^ entry.Value;
                        if (mask == 0) continue;
                        tx.GetObject(entry.Key, OpenMode.ForWrite);
                        if ((mask & Off) != 0) layer.IsOff = (entry.Value & Off) != 0;
                        if ((mask & Frozen) != 0) layer.IsFrozen = (entry.Value & Frozen) != 0;
                        changed = true;
                    }
                    tx.Commit();
                }
                changes.Clear();
                return changed;
            }
            finally { applying = false; }
        }
    }
}
