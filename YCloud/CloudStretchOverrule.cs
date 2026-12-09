using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    internal class CloudStretchOverrule : GripOverrule
    {
        internal CloudStretchOverrule() => SetCustomFilter();
        public override bool IsApplicable(Autodesk.AutoCAD.Runtime.RXObject subject) => CloudRecord.HandlesGrips(subject);

        private static CloudStretchOverrule stretch;
        private static readonly CloudStretchPreview Preview = new CloudStretchPreview();
        private static readonly HashSet<Database> failures = new HashSet<Database>();

        internal static void Register(CloudStretchOverrule rule = null)
        {
            RXClass type = RXObject.GetClass(typeof(BlockReference));
            // 完整插件用同一条规则处理夹点和 STRETCH，独立拉伸测试可只注册拉伸规则。
            stretch = rule ?? new CloudStretchOverrule();
            AddOverrule(type, stretch, false);
            AddOverrule(type, Preview, false);
            foreach (Document doc in CadApp.DocumentManager) Listen(doc);
            CadApp.DocumentManager.DocumentCreated += Created;
            CadApp.DocumentManager.DocumentToBeDestroyed += Closing;
        }

        internal static void Unregister()
        {
            CadApp.DocumentManager.DocumentCreated -= Created;
            CadApp.DocumentManager.DocumentToBeDestroyed -= Closing;
            foreach (Document doc in CadApp.DocumentManager) Stop(doc);
            RXClass type = RXObject.GetClass(typeof(BlockReference));
            RemoveOverrule(type, Preview);
            RemoveOverrule(type, stretch);
            stretch = null;
            Preview.Clear();
        }

        internal static bool IsStretch(string name) =>
            string.Equals(name, "STRETCH", System.StringComparison.OrdinalIgnoreCase) ||
            string.Equals(name, "GRIP_STRETCH", System.StringComparison.OrdinalIgnoreCase);

        private static void Created(object sender, DocumentCollectionEventArgs e) => Listen(e.Document);
        private static void Closing(object sender, DocumentCollectionEventArgs e) => Stop(e.Document);
        private static void Listen(Document doc)
        {
#if YCLOUD_STRETCH_FIX_TEST
            doc.CommandWillStart += StartTrace;
#endif
            doc.CommandEnded += End;
            doc.CommandCancelled += End;
            doc.CommandFailed += End;
        }

        private static void Stop(Document doc)
        {
#if YCLOUD_STRETCH_FIX_TEST
            doc.CommandWillStart -= StartTrace;
            StretchDiagnostics.End(doc.Database);
#endif
            doc.CommandEnded -= End;
            doc.CommandCancelled -= End;
            doc.CommandFailed -= End;
            Preview.Clear(doc.Database);
            failures.Remove(doc.Database);
        }

#if YCLOUD_STRETCH_FIX_TEST
        private static void StartTrace(object sender, CommandEventArgs e)
        {
            if (sender is Document doc && IsStretch(e.GlobalCommandName))
                StretchDiagnostics.Begin(doc.Database);
        }
#endif

        private static void End(object sender, CommandEventArgs e)
        {
            if (sender is Document doc && IsStretch(e.GlobalCommandName))
            {
                Preview.Clear(doc.Database);
                StretchDiagnostics.End(doc.Database);
                if (failures.Remove(doc.Database))
                    doc.Editor.WriteMessage("\n有云线标注未能完成拉伸，详情见 %TEMP%\\YCloud-STRETCH.log。");
            }
        }

        public override void GetStretchPoints(Entity entity, Point3dCollection points)
        {
            bool recognized = false;
            try
            {
                if (entity is BlockReference reference && !reference.BlockTableRecord.IsNull)
                using (var tx = reference.BlockTableRecord.Database.TransactionManager.StartOpenCloseTransaction())
                {
                    if (ReadMark(reference, tx, ref recognized, out _, out Line leader, out Polyline frame) != null)
                    {
                        // 第 0 点保留块插入点的移动行为。其余点都控制同一个刚性标注。
                        Matrix3d toWorld = reference.BlockTransform;
                        StretchDiagnostics.Phase(reference.BlockTableRecord.Database, "stretch-points");
                        var result = new List<Point3d> { reference.Position, RevisionPlacement.Anchor(frame).TransformBy(toWorld),
                            leader.EndPoint.TransformBy(toWorld) };
                        for (int i = 0; i < frame.NumberOfVertices; i++) result.Add(frame.GetPoint3dAt(i).TransformBy(toWorld));
                        foreach (var p in result) points.Add(p);
                        return;
                    }
                }
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log("get-points", e);
                if (recognized) return;
            }
            base.GetStretchPoints(entity, points);
        }

        public override void MoveStretchPointsAt(Entity entity, IntegerCollection indices, Vector3d offset)
        {
            if (!TryMoveCloudStretch(entity, indices, offset))
                base.MoveStretchPointsAt(entity, indices, offset);
        }

        protected bool TryMoveCloudStretch(Entity entity, IntegerCollection indices, Vector3d offset)
        {
            bool recognized = false;
            Database db = null;
            bool preview = true;
            try
            {
                if (entity is BlockReference reference && !reference.BlockTableRecord.IsNull)
                {
                    db = reference.BlockTableRecord.Database;
                    preview = reference.ObjectId.IsNull;
                    if (TryStretch(reference, db, preview, indices, offset, ref recognized)) return true;
                }
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log(preview ? "preview-move" : "commit-move", e);
                if (recognized)
                {
                    if (!preview && db != null) failures.Add(db);
                    return true; // 自定义标注点索引不交给原生块处理。
                }
            }
            return false;
        }

        private static CloudRecord ReadMark(BlockReference reference, Transaction tx, ref bool recognized, out Polyline cloud,
            out Line leader, out Polyline frame)
        {
            leader = null;
            frame = null;
            var record = CloudRecord.ReadSelection(reference, tx, out cloud, readReferenceLayer: false);
            recognized = record != null && record.MarkParts.Length >= 3;
            return recognized && record.TryReadMark(cloud, tx, out leader, out frame) ? record : null;
        }

        private static bool TryStretch(BlockReference reference, Database database, bool preview,
            IntegerCollection indices, Vector3d offset, ref bool recognized)
        {
            // 拖动用的临时块没有 ObjectId，但仍然引用原图中的块定义。
            using (var tx = preview ? database.TransactionManager.StartOpenCloseTransaction()
                                    : database.TransactionManager.StartTransaction())
            {
                var record = ReadMark(reference, tx, ref recognized, out var cloud, out _, out Polyline frame);
                if (record == null)
                {
                    if (recognized && indices.Cast<int>().Any(i => i > 0))
                        throw new System.InvalidOperationException("云线标注关联不完整，无法移动选中的标注点。");
                    tx.Commit();
                    return false;
                }
                if (indices.Count == 0 || offset.Length == 0)
                {
                    if (preview) Preview.Remove(reference);
                    tx.Commit();
                    return true;
                }
                if (indices.Contains(0))
                {
                    if (preview) Preview.Remove(reference);
                    reference.TransformBy(Matrix3d.Displacement(offset));
                }
                else if (indices.Cast<int>().Any(i => i > 0 && i < 3 + frame.NumberOfVertices))
                {
                    Vector3d localOffset = offset.TransformBy(reference.BlockTransform.Inverse());
                    var placement = PlanMark(tx, record, cloud, frame, localOffset);
                    if (preview)
                    {
                        Preview.Set(reference, cloud.ObjectId, record.MarkParts, placement);
                        StretchDiagnostics.Phase(database, "preview-sample");
                    }
                    else
                    {
                        StretchDiagnostics.Phase(database, "commit-begin");
                        if (!reference.IsWriteEnabled)
                            reference = (BlockReference)tx.GetObject(reference.ObjectId, OpenMode.ForWrite);
                        MoveMark(reference, tx, record.MarkParts, placement);
                    }
                }
                tx.Commit();
                if (!preview) StretchDiagnostics.Phase(database, "commit-complete");
                return true;
            }
        }

        internal static RevisionPlacement PlanMark(Transaction tx, CloudRecord record, Polyline cloud, Polyline frame,
            Vector3d offset)
        {
            var date = record.MarkParts.Length > 3
                ? (MText)tx.GetObject(record.MarkParts[3], OpenMode.ForRead) : null;
            return RevisionPlacement.Plan(cloud, record.Corners, frame, date, offset);
        }

        internal static void MoveMark(BlockReference reference, Transaction tx, ObjectId[] mark, RevisionPlacement placement)
        {
            var source = (BlockTableRecord)tx.GetObject(reference.BlockTableRecord, OpenMode.ForRead);
            // 单个参照直接移动已有的标注图元。
            if (IsOnlyReference(source, reference.ObjectId))
            {
                MoveMark(tx, source.ObjectId, mark, placement);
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
                MoveMark(tx, target.ObjectId, mark.Select(id => mapping[id].Value).ToArray(), placement);
                reference.BlockTableRecord = target.ObjectId;
            }
            reference.RecordGraphicsModified(true);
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

        private static void MoveMark(Transaction tx, ObjectId owner, ObjectId[] mark, RevisionPlacement placement)
        {
            var parts = mark.Select(id => tx.GetObject(id, OpenMode.ForWrite) as Entity).ToArray();
            if (parts.Any(p => p == null || p.OwnerId != owner) || !(parts[0] is Line leader) ||
                !(parts[1] is Polyline frame) || !(parts[2] is DBText || parts[2] is MText) ||
                (parts.Length > 3 && !(parts[3] is MText)))
                throw new System.InvalidOperationException("标注图元不完整，已取消本次云线修改。");
            Matrix3d move = Matrix3d.Displacement(placement.MarkOffset);
            leader.StartPoint = placement.Start;
            leader.EndPoint = placement.End;
            frame.TransformBy(move);
            parts[2].TransformBy(move);
            if (parts.Length > 3)
                ((MText)parts[3]).Location += placement.DateOffset;
        }
    }
}
