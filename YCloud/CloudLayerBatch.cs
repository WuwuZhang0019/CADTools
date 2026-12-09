using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;

namespace YCloud
{
    internal sealed class CloudLayerBatch
    {
        private const string PairKey = CloudNames.RecordPrefix + "LAYER_PAIR_V2";
        private const string BatchKey = CloudNames.RecordPrefix + "LAYER_BATCH_V3";
        internal readonly ObjectId Cloud, Mark, Overall;
        internal readonly CloudLayerNames Names;
        internal ObjectId[] Members => Cloud == Overall ? new[] { Cloud, Mark } : new[] { Cloud, Mark, Overall };

        private CloudLayerBatch(ObjectId cloud, ObjectId mark, ObjectId overall, CloudLayerNames names)
        {
            Cloud = cloud;
            Mark = mark;
            Overall = overall;
            Names = names;
        }

        internal static CloudLayerBatch Read(LayerTableRecord layer, Transaction tx)
        {
            if (layer.IsDependent) return null;
            var batch = CloudRecord.ReadValues(layer, BatchKey, tx);
            return batch == null ? ReadLegacyPair(layer, tx) : ReadBatch(layer, tx, batch);
        }

        // 三个成员都须指向同一组，避免被复制或损坏的单条记录改变其他图层。
        private static CloudLayerBatch ReadBatch(LayerTableRecord layer, Transaction tx, TypedValue[] data)
        {
            if (data.Length != 6 || !(data[0].Value is ObjectId c) || !(data[1].Value is ObjectId m) ||
                !(data[2].Value is ObjectId o) || c == m || c == o || m == o ||
                (layer.ObjectId != c && layer.ObjectId != m && layer.ObjectId != o) ||
                !(data[3].Value is string requestedCloud) || !(data[4].Value is string requestedMark) ||
                !(data[5].Value is string requestedOverall))
                return null;
            var cloud = GetMember(layer, c, tx);
            var mark = GetMember(layer, m, tx);
            var overall = GetMember(layer, o, tx);
            foreach (var member in new[] { cloud, mark, overall })
            {
                if (member == null) return null;
                if (member.ObjectId == layer.ObjectId) continue;
                var back = CloudRecord.ReadValues(member, BatchKey, tx);
                if (back == null || !back.Select(v => v.Value).SequenceEqual(data.Select(v => v.Value)))
                    return null;
            }
            return new CloudLayerBatch(c, m, o,
                new CloudLayerNames(cloud.Name, mark.Name, requestedCloud, requestedMark, overall.Name, requestedOverall));
        }

        private static CloudLayerBatch ReadLegacyPair(LayerTableRecord layer, Transaction tx)
        {
            var data = CloudRecord.ReadValues(layer, PairKey, tx);
            if (data?.Length != 4 || !(data[0].Value is short role) || (role != 0 && role != 1) ||
                !(data[1].Value is ObjectId id) || id == layer.ObjectId ||
                !(data[2].Value is string c) || !(data[3].Value is string m))
                return null;
            var peer = GetMember(layer, id, tx);
            if (peer == null) return null;
            var back = CloudRecord.ReadValues(peer, PairKey, tx);
            if (back?.Length != 4 || !(back[0].Value is short otherRole) || otherRole != 1 - role ||
                !(back[1].Value is ObjectId source) || source != layer.ObjectId) return null;
            var outline = role == 1 ? layer : peer;
            var mark = role == 1 ? peer : layer;
            return new CloudLayerBatch(outline.ObjectId, mark.ObjectId, outline.ObjectId,
                new CloudLayerNames(outline.Name, mark.Name, c, m));
        }

        private static LayerTableRecord GetMember(LayerTableRecord layer, ObjectId id, Transaction tx) =>
            !id.IsNull && id.IsValid && !id.IsErased && id.Database == layer.Database &&
            tx.GetObject(id, OpenMode.ForRead) is LayerTableRecord member &&
            member.OwnerId == layer.OwnerId && !member.IsDependent ? member : null;

        internal static CloudLayerNames Plan(CloudSettings settings, LayerTable table, Transaction tx, ObjectId explicitTarget = default)
        {
            bool counted = false;
            bool AlreadyUsed(string name)
            {
                if (!table.Has(name) || table[name] == explicitTarget) return false;
                // 已承载其他图元的散层不能自动并入新批次。
                if (!counted) { table.GenerateUsageData(); counted = true; }
                return ((LayerTableRecord)tx.GetObject(table[name], OpenMode.ForRead)).IsUsed;
            }
            return CloudLayerNames.Resolve(settings.CloudLayer, settings.MarkLayer, name => table.Has(name)
                ? Read((LayerTableRecord)tx.GetObject(table[name], OpenMode.ForRead), tx)?.Names : null,
                table.Has, AlreadyUsed, settings.OverallLayer);
        }

        internal static CloudLayerBatch Ensure(Database db, Transaction tx, CloudSettings settings, ObjectId explicitTarget = default)
        {
            bool allowHidden = !explicitTarget.IsNull;
            var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
            var names = Plan(settings, table, tx, explicitTarget);
            ObjectId c = CloudCommands.RequireLayer(db, tx, names.Cloud, true, allowHidden);
            ObjectId m = CloudCommands.RequireLayer(db, tx, names.Mark, false, allowHidden);
            ObjectId o = string.Equals(names.Overall, names.Cloud, StringComparison.OrdinalIgnoreCase)
                ? c : CloudCommands.RequireLayer(db, tx, names.Overall, true, allowHidden);
            if (c == m || m == o)
                throw new InvalidOperationException("引线必须使用独立的不打印图层。");

            var batch = new CloudLayerBatch(c, m, o, names);
            var members = batch.Members.Select(id => (LayerTableRecord)tx.GetObject(id, OpenMode.ForRead)).ToArray();
            var bound = members.Select(layer => Read(layer, tx)).ToArray();
            if (bound.Any(existing => existing != null && (existing.Cloud != c || existing.Mark != m || existing.Overall != o)))
                throw new InvalidOperationException("批次图层关联已更改，请重新选择批次。");
            if (bound[0] == null)
            {
                if (o == c)
                {
                    Write(members[0], PairKey, PairData(m, 1, names));
                    Write(members[1], PairKey, PairData(c, 0, names));
                }
                else
                {
                    var data = new[] {
                        new TypedValue((int)DxfCode.SoftPointerId, c),
                        new TypedValue((int)DxfCode.SoftPointerId, m),
                        new TypedValue((int)DxfCode.SoftPointerId, o),
                        new TypedValue((int)DxfCode.Text, names.RequestedCloud),
                        new TypedValue((int)DxfCode.Text, names.RequestedMark),
                        new TypedValue((int)DxfCode.Text, names.RequestedOverall)
                    };
                    foreach (var layer in members)
                        Write(layer, BatchKey, data);
                }
                if (allowHidden)
                {
                    var source = members.FirstOrDefault(layer => layer.ObjectId == explicitTarget) ?? members[0];
                    bool freeze = source.IsFrozen && !batch.Members.Contains(db.Clayer);
                    foreach (var layer in members)
                    {
                        layer.IsOff = source.IsOff;
                        if (layer.ObjectId != db.Clayer)
                            layer.IsFrozen = freeze;
                    }
                }
            }

            settings.CloudLayer = names.Cloud;
            settings.MarkLayer = names.Mark;
            settings.OverallLayer = names.Overall;
            return batch;

            void Write(LayerTableRecord layer, string key, TypedValue[] data)
            {
                tx.GetObject(layer.ObjectId, OpenMode.ForWrite);
                CloudRecord.WriteValues(layer, key, tx, data);
            }
        }

        private static TypedValue[] PairData(ObjectId peer, short role, CloudLayerNames names) => new[] {
            new TypedValue((int)DxfCode.Int16, role),
            new TypedValue((int)DxfCode.SoftPointerId, peer),
            new TypedValue((int)DxfCode.Text, names.RequestedCloud),
            new TypedValue((int)DxfCode.Text, names.RequestedMark)
        };

        // 改一个字段到另一批的同类实际图层时，移入该批。
        internal static void UseExistingDestination(CloudSettings from, CloudSettings to, Database db, Transaction tx)
        {
            var current = new[] { from.CloudLayer, from.MarkLayer, from.OverallLayer };
            var next = new[] { to.CloudLayer, to.MarkLayer, to.OverallLayer };
            var changed = Enumerable.Range(0, next.Length)
                .Where(i => !string.Equals(current[i], next[i], StringComparison.OrdinalIgnoreCase)).ToArray();
            if (changed.Length == 1 && !string.IsNullOrEmpty(next[changed[0]]))
            {
                int role = changed[0];
                var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
                if (table.Has(next[role]))
                {
                    var layer = (LayerTableRecord)tx.GetObject(table[next[role]], OpenMode.ForRead);
                    var batch = Read(layer, tx);
                    if (batch != null && new[] { batch.Cloud, batch.Mark, batch.Overall }[role] == layer.ObjectId)
                    {
                        to.CloudLayer = batch.Names.Cloud;
                        to.MarkLayer = batch.Names.Mark;
                        to.OverallLayer = batch.Names.Overall;
                        return;
                    }
                }
            }
            if (string.Equals(from.CloudLayer, from.OverallLayer, StringComparison.OrdinalIgnoreCase) &&
                string.Equals(from.OverallLayer, to.OverallLayer, StringComparison.OrdinalIgnoreCase))
                to.OverallLayer = to.CloudLayer;
        }
    }
}
