using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;

namespace YCloud
{
    internal sealed class CloudStretchOverrule : GripOverrule
    {
        private static readonly CloudStretchOverrule Stretch = new CloudStretchOverrule();
        private static readonly CloudStretchPreview Preview = new CloudStretchPreview();

        internal static void Register()
        {
            RXClass type = RXObject.GetClass(typeof(BlockReference));
            AddOverrule(type, Stretch, false);
            AddOverrule(type, Preview, false);
        }

        internal static void Unregister()
        {
            RXClass type = RXObject.GetClass(typeof(BlockReference));
            RemoveOverrule(type, Preview);
            RemoveOverrule(type, Stretch);
            Preview.Clear();
        }

        public override void GetStretchPoints(Entity entity, Point3dCollection points)
        {
            if (entity is BlockReference reference && !reference.BlockTableRecord.IsNull)
            {
                using (var tx = reference.BlockTableRecord.Database.TransactionManager.StartOpenCloseTransaction())
                {
                    if (ReadMark(reference, tx, out Line leader, out Polyline frame) != null)
                    {
                        // 第 0 点保留块插入点的移动行为。其余点都控制同一个刚性标注。
                        Matrix3d toWorld = reference.BlockTransform;
                        points.Add(reference.Position);
                        points.Add(RevisionMark.GetAnchor(frame).TransformBy(toWorld));
                        points.Add(leader.EndPoint.TransformBy(toWorld));
                        for (int i = 0; i < frame.NumberOfVertices; i++)
                            points.Add(frame.GetPoint3dAt(i).TransformBy(toWorld));
                        return;
                    }
                }
            }
            base.GetStretchPoints(entity, points);
        }

        public override void MoveStretchPointsAt(Entity entity, IntegerCollection indices, Vector3d offset)
        {
            if (entity is BlockReference reference && !reference.BlockTableRecord.IsNull &&
                TryStretch(reference, indices, offset))
                return;
            base.MoveStretchPointsAt(entity, indices, offset);
        }

        private static CloudRecord ReadMark(BlockReference reference, Transaction tx, out Line leader, out Polyline frame)
        {
            leader = null;
            frame = null;
            try
            {
                var record = CloudRecord.ReadSelection(reference, tx, out Polyline cloud);
                if (record != null && record.TryReadMark(cloud, tx, out leader, out frame))
                    return record;
            }
            catch (Autodesk.AutoCAD.Runtime.Exception)
            {
                // 未能读取块或关联数据时，让 CAD 使用该块原有的拉伸行为。
            }
            return null;
        }

        private static bool TryStretch(BlockReference reference, IntegerCollection indices, Vector3d offset)
        {
            // 拖动用的临时块没有 ObjectId，但仍然引用原图中的块定义。
            Database database = reference.BlockTableRecord.Database;
            bool preview = reference.ObjectId.IsNull;
            using (var tx = preview ? database.TransactionManager.StartOpenCloseTransaction()
                                    : database.TransactionManager.StartTransaction())
            {
                var record = ReadMark(reference, tx, out _, out Polyline frame);
                if (record == null || indices.Count == 0 || offset.Length == 0)
                {
                    tx.Commit();
                    return record != null;
                }
                if (indices.Contains(0))
                {
                    reference.TransformBy(Matrix3d.Displacement(offset));
                }
                else if (indices.Cast<int>().Any(i => i > 0 && i < 3 + frame.NumberOfVertices))
                {
                    Vector3d localOffset = offset.TransformBy(reference.BlockTransform.Inverse());
                    var source = (BlockTableRecord)tx.GetObject(reference.BlockTableRecord, OpenMode.ForRead);
                    if (preview)
                        Preview.Move(reference, source, tx, record.MarkParts, localOffset);
                    else
                        StretchDefinition(reference, source, tx, record.MarkParts, localOffset);
                }
                tx.Commit();
                return true;
            }
        }

        private static void StretchDefinition(BlockReference reference, BlockTableRecord source, Transaction tx,
            ObjectId[] mark, Vector3d offset)
        {
            // 单个参照直接移动已有的标注图元。
            if (IsOnlyReference(source, reference.ObjectId))
            {
                MoveMark(tx, mark, offset);
                reference.RecordGraphicsModified(true);
                return;
            }

            // COPY 和可经 OOPS 恢复的参照可能共用定义。深复制时一并重定向 Xrecord 里的对象引用。
            Database database = source.Database;
            using (var target = CloudRecord.CreateDefinition(database, tx))
            using (var members = new ObjectIdCollection(source.Cast<ObjectId>().ToArray()))
            using (var mapping = new IdMapping())
            {
                target.Origin = source.Origin;
                target.Units = source.Units;
                database.DeepCloneObjects(members, target.ObjectId, mapping, false);
                MoveMark(tx, mark.Select(id => mapping[id].Value).ToArray(), offset);
                reference.BlockTableRecord = target.ObjectId;
            }
        }

        private static bool IsOnlyReference(BlockTableRecord source, ObjectId reference)
        {
            try
            {
                using (var active = source.GetBlockReferenceIds(true, false))
                {
                    if (active.Count != 1 || active[0] != reference)
                        return false;
                }
                using (var erased = source.GetErasedBlockReferenceIds())
                    return erased.Count == 0;
            }
            catch (Autodesk.AutoCAD.Runtime.Exception)
            {
                // 未能取得完整参照列表时，按共享定义处理。
                return false;
            }
        }

        private static void MoveMark(Transaction tx, ObjectId[] mark, Vector3d offset)
        {
            var leader = (Line)tx.GetObject(mark[0], OpenMode.ForWrite);
            var frame = (Polyline)tx.GetObject(mark[1], OpenMode.ForWrite);
            var labels = mark.Skip(2).Select(id => (Entity)tx.GetObject(id, OpenMode.ForWrite));
            MoveMark(leader, frame, labels, offset);
        }

        internal static void MoveMark(Line leader, Polyline frame, IEnumerable<Entity> labels,
            Vector3d offset)
        {
            Matrix3d move = Matrix3d.Displacement(offset);
            leader.EndPoint += offset;
            frame.TransformBy(move);
            foreach (Entity label in labels)
                label.TransformBy(move);
        }
    }
}
