using System;
using Autodesk.AutoCAD.DatabaseServices;

namespace YCloud
{
    internal sealed class CloudLayerPair
    {
        private const string Key = CloudNames.RecordPrefix + "LAYER_PAIR_V2";
        internal readonly ObjectId Cloud, Mark;
        internal readonly CloudLayerNames Names;
        private CloudLayerPair(ObjectId cloud, ObjectId mark, CloudLayerNames names)
        {
            Cloud = cloud;
            Mark = mark;
            Names = names;
        }

        // 仅接受同一个图层表内的双向关联。重命名图层不影响 ObjectId；孤立或损坏的记录不能驱动其他层。
        internal static CloudLayerPair Read(LayerTableRecord layer, Transaction tx)
        {
            var data = CloudRecord.ReadValues(layer, Key, tx);
            if (layer.IsDependent || data?.Length != 4 || !(data[0].Value is short role) || (role != 0 && role != 1) ||
                !(data[1].Value is ObjectId id) || id.IsNull || !id.IsValid || id.IsErased || id == layer.ObjectId ||
                id.Database != layer.Database || !(data[2].Value is string c) || !(data[3].Value is string m) ||
                !(tx.GetObject(id, OpenMode.ForRead) is LayerTableRecord peer) || peer.OwnerId != layer.OwnerId || peer.IsDependent)
                return null;
            var back = CloudRecord.ReadValues(peer, Key, tx);
            if (back?.Length != 4 || !(back[0].Value is short otherRole) || otherRole != 1 - role ||
                !(back[1].Value is ObjectId source) || source != layer.ObjectId) return null;
            var outline = role == 1 ? layer : peer;
            var mark = role == 1 ? peer : layer;
            return new CloudLayerPair(outline.ObjectId, mark.ObjectId, new CloudLayerNames(outline.Name, mark.Name, c, m));
        }

        internal static CloudLayerNames Plan(CloudSettings settings, LayerTable table, Transaction tx, ObjectId explicitTarget = default)
        {
            bool counted = false;
            bool AlreadyUsed(string name)
            {
                if (!table.Has(name) || table[name] == explicitTarget) return false;
                // 不把原图里已经承载其他对象的散层绑定到新批次，否则点新引线也可能关闭旧图元。
                if (!counted) { table.GenerateUsageData(); counted = true; }
                return ((LayerTableRecord)tx.GetObject(table[name], OpenMode.ForRead)).IsUsed;
            }
            return CloudLayerNames.Resolve(settings.CloudLayer, settings.MarkLayer, name => table.Has(name)
                ? Read((LayerTableRecord)tx.GetObject(table[name], OpenMode.ForRead), tx)?.Names : null, table.Has, AlreadyUsed);
        }

        internal static CloudLayerPair Ensure(Database db, Transaction tx, CloudSettings settings, ObjectId explicitTarget = default)
        {
            bool allowHidden = !explicitTarget.IsNull;
            var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
            var names = Plan(settings, table, tx, explicitTarget);
            if (string.Equals(names.Cloud, names.Mark, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("云线和引线必须分属两个不同的图层。");
            ObjectId c = CloudCommands.RequireLayer(db, tx, names.Cloud, true, allowHidden);
            ObjectId m = CloudCommands.RequireLayer(db, tx, names.Mark, false, allowHidden);
            var cloud = (LayerTableRecord)tx.GetObject(c, OpenMode.ForRead);
            var mark = (LayerTableRecord)tx.GetObject(m, OpenMode.ForRead);
            var cloudPair = Read(cloud, tx);
            var markPair = Read(mark, tx);
            if ((cloudPair != null && cloudPair.Mark != m) || (markPair != null && markPair.Cloud != c))
                throw new InvalidOperationException("批次图层关联已更改，请重新选择批次。");
            if (cloudPair == null)
            {
                Write(cloud, m, 1);
                Write(mark, c, 0);
                if (allowHidden)
                {
                    var source = explicitTarget == m ? mark : cloud;
                    var companion = explicitTarget == m ? cloud : mark;
                    companion.IsOff = source.IsOff;
                    if (!source.IsFrozen || companion.ObjectId != db.Clayer)
                        companion.IsFrozen = source.IsFrozen;
                }
            }
            // 特性面板和下次双击显示实际图层名；创建面板仍可再次输入同一组名称。
            settings.CloudLayer = cloud.Name;
            settings.MarkLayer = mark.Name;
            return new CloudLayerPair(c, m, names);

            void Write(LayerTableRecord layer, ObjectId peer, short role)
            {
                tx.GetObject(layer.ObjectId, OpenMode.ForWrite);
                CloudRecord.WriteValues(layer, Key, tx, new[] {
                    new TypedValue((int)DxfCode.Int16, role),
                    new TypedValue((int)DxfCode.SoftPointerId, peer),
                    new TypedValue((int)DxfCode.Text, names.RequestedCloud),
                    new TypedValue((int)DxfCode.Text, names.RequestedMark)
                });
            }
        }

        // 编辑现有对象时只把一个字段改为已有批次的层名，等同于移入该批次。
        internal static void UseExistingDestination(CloudSettings from, CloudSettings to, Database db, Transaction tx)
        {
            bool newCloud = !string.Equals(from.CloudLayer, to.CloudLayer, StringComparison.OrdinalIgnoreCase);
            bool newMark = !string.Equals(from.MarkLayer, to.MarkLayer, StringComparison.OrdinalIgnoreCase);
            if (newCloud == newMark) return;
            var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
            string target = newCloud ? to.CloudLayer : to.MarkLayer;
            if (!table.Has(target)) return;
            var layer = (LayerTableRecord)tx.GetObject(table[target], OpenMode.ForRead);
            var pair = Read(layer, tx);
            if (pair == null || (newCloud ? pair.Cloud : pair.Mark) != layer.ObjectId) return;
            to.CloudLayer = pair.Names.Cloud;
            to.MarkLayer = pair.Names.Mark;
        }
    }
}
