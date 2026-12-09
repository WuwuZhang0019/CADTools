using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;
using YCloud;

#if !YCLOUD_STRETCH_FIX_TEST && !YCLOUD_PANEL_TEST
[assembly: ExtensionApplication(typeof(YCloudTests.NativeStretchTest))]
#endif
[assembly: CommandClass(typeof(YCloudTests.NativeStretchTest))]

namespace YCloudTests
{
    // 2026-12-07：自动回归命令仅在空白模型空间生成样例。
#if YCLOUD_PANEL_TEST
    public sealed class NativeStretchTest
    {
        private const string CheckCommand = "YUIPANELCHECK";
#elif YCLOUD_STRETCH_FIX_TEST
    public sealed class NativeStretchTest
    {
        private const string CheckCommand = "YUISAFECHECK";
#else
    public sealed class NativeStretchTest : IExtensionApplication
    {
        private const string CheckCommand = "YUISTRETCHTEST";
        public void Initialize()
        {
            CloudStretchOverrule.Register();
            Overrule.Overruling = true;
        }

        public void Terminate() => CloudStretchOverrule.Unregister();
#endif

        [CommandMethod(CheckCommand, CommandFlags.Modal | CommandFlags.NoPaperSpace)]
        public void Run()
        {
            var doc = CadApp.DocumentManager.MdiActiveDocument;
            try
            {
                Run(doc.Database, doc.Editor);
            }
            catch (System.Exception error)
            {
                doc.Editor.WriteMessage($"\n{CheckCommand} FAIL：{error.Message}");
            }
        }

        private static void Run(Database db, Editor ed)
        {
            ObjectId triangle, copy, rectangle, line;
            using (var tx = db.TransactionManager.StartTransaction())
            {
                var space = (BlockTableRecord)tx.GetObject(db.CurrentSpaceId, OpenMode.ForRead);
                if (space.Cast<ObjectId>().Any())
                {
                    ed.WriteMessage("\n自动回归请使用空白模型空间。");
                    return;
                }
                space = (BlockTableRecord)tx.GetObject(db.CurrentSpaceId, OpenMode.ForWrite);
                ObjectId oldDef = MakeDefinition(db, tx, true);
                triangle = Append(space, tx, new BlockReference(Point3d.Origin, oldDef));
                copy = Append(space, tx, new BlockReference(new Point3d(0, 30, 0), oldDef));
                rectangle = Append(space, tx, new BlockReference(new Point3d(0, 60, 0), MakeDefinition(db, tx, false)));
                line = Append(space, tx, new Line(new Point3d(18, 6, 0), new Point3d(40, 6, 0)));
                tx.Commit();
            }

            var delta = new Vector3d(8, 5, 0);
            var oldTriangle = Read(db, triangle);
            var oldCopy = Read(db, copy);
            var oldRectangle = Read(db, rectangle);
            if (oldTriangle.DateText != null || oldRectangle.DateText != "2026.12.4")
                throw new InvalidOperationException("旧标注不应补填日期，新标注应包含绘制日期。");
            var originalUcs = ed.CurrentUserCoordinateSystem;
            using (var originalView = ed.GetCurrentView())
            {
                try
                {
                    ed.CurrentUserCoordinateSystem = Matrix3d.Identity;
                    ed.Command("_.PLAN", "_World");
                    ed.Command("_.ZOOM", "_Window", "_non", new Point3d(-45, -15, 0), "_non", new Point3d(70, 90, 0));
                    Stretch(ed, 0, delta);
                    Check(oldTriangle, Read(db, triangle), delta);
                    Check(oldCopy, Read(db, copy), default);
                    Check(oldRectangle, Read(db, rectangle), default);
                    using (var tx = db.TransactionManager.StartOpenCloseTransaction())
                    {
                        var ordinary = (Line)tx.GetObject(line, OpenMode.ForRead);
                        if (!ordinary.StartPoint.IsEqualTo(new Point3d(18, 6, 0)) ||
                            !ordinary.EndPoint.IsEqualTo(new Point3d(40, 6, 0) + delta))
                            throw new InvalidOperationException("同一交叉框里的普通直线拉伸不正确。");
                    }
                    Stretch(ed, 60, delta);
                    Check(oldRectangle, Read(db, rectangle), delta);
                    Check(oldTriangle, Read(db, triangle), delta);
                    // 框住三条引线的文字端，包含共享过块定义的参照，避开所有云线端。
                    var again = new Vector3d(-3, 2, 0);
                    ed.Command("_.STRETCH", "_C", "_non", new Point3d(59, 77, 0), "_non", new Point3d(29, -8, 0),
                        "", "_non", Point3d.Origin, "_non", Point3d.Origin + again);
                    Check(oldTriangle, Read(db, triangle), delta + again);
                    Check(oldCopy, Read(db, copy), again);
                    Check(oldRectangle, Read(db, rectangle), delta + again);

                    var cross = new Vector3d(-72, 6, 0);
                    ed.Command("_.STRETCH", "_C", "_non", new Point3d(59, 77, 0), "_non", new Point3d(29, 55, 0),
                        "", "_non", Point3d.Origin, "_non", Point3d.Origin + cross);
                    var moved = Read(db, rectangle);
                    Check(oldRectangle, moved, delta + again + cross);
                    if (!moved.Start.IsEqualTo(new Point3d(0, 70, 0)) || moved.End.X <= moved.Center.X)
                        throw new InvalidOperationException("文字跨侧后，轮廓与文字框没有使用新的连接侧。");
                    ed.WriteMessage($"\n{CheckCommand} PASS：单个及多个标注、跨侧换头、日期对齐、COPY 副本和混选直线核对通过。");
                }
                finally
                {
                    ed.CurrentUserCoordinateSystem = originalUcs;
                    ed.SetCurrentView(originalView);
                }
            }
        }

        private static void Stretch(Editor ed, int y, Vector3d delta) =>
            ed.Command("_.STRETCH", "_C", "_non", new Point3d(49, y + 10, 0), "_non", new Point3d(31, y - 10, 0),
                "", "_non", Point3d.Origin, "_non", Point3d.Origin + delta);

        private static ObjectId MakeDefinition(Database db, Transaction tx, bool legacy)
        {
            var settings = new CloudSettings { Height = 2, DrawingScale = 1, Style = "Standard",
                Revision = "A1", RevisionSecondLine = legacy ? "" : "照明调整",
                DrawnDate = legacy ? (DateTime?)null : new DateTime(2026, 12, 4) };
            using (var def = CloudRecord.CreateDefinition(db, tx))
            using (var cloud = new Polyline())
            {
                cloud.SetDatabaseDefaults(db);
                var corners = CloudGeometry.RectangularCorners(Point3d.Origin, new Point3d(20, 10, 0));
                if (!CloudGeometry.SetOutline(cloud, corners, settings, out int[] indices))
                    throw new InvalidOperationException("测试云线轮廓无效。");
                def.AppendEntity(cloud);
                tx.AddNewlyCreatedDBObject(cloud, true);
                var ids = new ObjectId[legacy ? 3 : 4];
                if (legacy)
                {
                    using (var frame = new Polyline(3))
                    {
                        frame.AddVertexAt(0, new Point2d(35, -2), 0, 0, 0);
                        frame.AddVertexAt(1, new Point2d(45, -2), 0, 0, 0);
                        frame.AddVertexAt(2, new Point2d(40, 4), 0, 0, 0);
                        frame.Closed = true;
                        ids[0] = Append(def, tx, new Line(new Point3d(20, 0, 0), new Point3d(40, 4, 0)));
                        ids[1] = def.AppendEntity(frame);
                        tx.AddNewlyCreatedDBObject(frame, true);
                        ids[2] = Append(def, tx, new DBText { TextString = settings.Revision, Height = 2, Position = new Point3d(38, -1, 0) });
                    }
                }
                else
                {
                    using (var mark = new RevisionMark(db, cloud, indices, new Point3d(40, 0, 0), settings, db.Textstyle))
                        for (int i = 0; i < ids.Length; i++)
                        {
                            ids[i] = def.AppendEntity(mark.Entities[i]);
                            tx.AddNewlyCreatedDBObject(mark.Entities[i], true);
                        }
                }
                foreach (var id in ids)
                    CloudRecord.LinkMarkPart((Entity)tx.GetObject(id, OpenMode.ForWrite), cloud.ObjectId, tx);
                new CloudRecord(settings, indices, ids).WriteBlockOutline(cloud, tx);
                return def.ObjectId;
            }
        }

        private static ObjectId Append(BlockTableRecord owner, Transaction tx, Entity entity)
        {
            using (entity)
            {
                ObjectId id = owner.AppendEntity(entity);
                tx.AddNewlyCreatedDBObject(entity, true);
                return id;
            }
        }

        private sealed class Snapshot
        {
            internal Point3d[] Fixed, Moving;
            internal Point3d Start, End, Center;
            internal Point3d[] Corners;
            internal bool EndOnFrame, DateAligned;
            internal string Text, SecondLine;
            internal string DateText;
        }

        private static Snapshot Read(Database db, ObjectId id)
        {
            using (var tx = db.TransactionManager.StartOpenCloseTransaction())
            {
                var reference = (BlockReference)tx.GetObject(id, OpenMode.ForRead);
                var record = CloudRecord.ReadSelection(reference, tx, out Polyline cloud);
                if (record == null || !record.TryReadMark(cloud, tx, out Line leader, out Polyline frame))
                    throw new InvalidOperationException("拉伸前后云线和标注的关联应当有效。");
                var text = tx.GetObject(record.MarkParts[2], OpenMode.ForRead);
                var label = text is DBText single ? single.Position : ((MText)text).Location;
                var date = record.MarkParts.Length == 4
                    ? (MText)tx.GetObject(record.MarkParts[3], OpenMode.ForRead) : null;
                Point3d World(Point3d p) => p.TransformBy(reference.BlockTransform);
                Point3d center = RevisionPlacement.Anchor(frame);
#if YCLOUD_PANEL_TEST
                CheckNativeGrips(reference, World(center), World(leader.EndPoint));
#endif
                var bounds = frame.GeometricExtents;
                bool alignLeft = leader.StartPoint.X <= center.X;
                double dateEdge = date?.Location.X ?? 0;
                if (date?.Attachment == AttachmentPoint.BottomCenter) dateEdge -= date.ActualWidth / 2;
                if (date?.Attachment == AttachmentPoint.BottomRight) dateEdge -= date.ActualWidth;
                if (date != null && !alignLeft) dateEdge += date.ActualWidth;
                double frameEdge = alignLeft ? bounds.MinPoint.X : bounds.MaxPoint.X;
                return new Snapshot
                {
                    Fixed = Enumerable.Range(0, cloud.NumberOfVertices).Select(cloud.GetPoint3dAt).Select(World).ToArray(),
                    Moving = Enumerable.Range(0, frame.NumberOfVertices).Select(frame.GetPoint3dAt)
                        .Concat(new[] { label }).Select(World).ToArray(),
                    Start = World(leader.StartPoint), End = World(leader.EndPoint), Center = World(center),
                    Corners = record.Corners.Select(cloud.GetPoint3dAt).Select(World).ToArray(),
                    EndOnFrame = frame.GetClosestPointTo(leader.EndPoint, false).DistanceTo(leader.EndPoint) < 1e-7,
                    DateAligned = date == null || (Math.Abs(dateEdge - frameEdge) < 1e-7 &&
                        date.Location.Y > bounds.MaxPoint.Y),
                    Text = text is DBText old ? old.TextString : ((MText)text).Contents,
                    SecondLine = record.Settings.RevisionSecondLine,
                    DateText = date?.Contents
                };
            }
        }

#if YCLOUD_PANEL_TEST
        private static void CheckNativeGrips(BlockReference reference, Point3d center, Point3d end)
        {
            using (var points = new Point3dCollection())
            {
                reference.GetGripPoints(points, new IntegerCollection(), new IntegerCollection());
                if (!points.Cast<Point3d>().Any(point => point.IsEqualTo(center)) ||
                    !points.Cast<Point3d>().Any(point => point.IsEqualTo(end)))
                    throw new InvalidOperationException("原生普通夹点接口没有返回标注中心和引线端夹点。");
            }
            var grips = new GripDataCollection();
            reference.GetGripPoints(grips, 1, 5, Vector3d.ZAxis, (GetGripPointsFlags)0);
            if (!grips.Cast<GripData>().Any(grip => grip.GripPoint.IsEqualTo(center) && grip.TriggerGrip) ||
                !grips.Cast<GripData>().Any(grip => grip.GripPoint.IsEqualTo(end) && grip.TriggerGrip))
                throw new InvalidOperationException("原生扩展夹点接口没有返回可交互的标注夹点。");
        }
#endif

        private static void Check(Snapshot before, Snapshot after, Vector3d delta)
        {
            bool Matches(Point3d[] a, Point3d[] b, Vector3d shift) =>
                a.Length == b.Length && a.Select((point, i) => (point + shift).IsEqualTo(b[i])).All(same => same);
            if (!Matches(before.Fixed, after.Fixed, default) || !Matches(before.Moving, after.Moving, delta) ||
                before.Text != after.Text || before.SecondLine != after.SecondLine || before.DateText != after.DateText)
                throw new InvalidOperationException("云线或标注未满足框选位移。");
            if (delta.Length == 0)
            {
                if (!before.Start.IsEqualTo(after.Start) || !before.End.IsEqualTo(after.End))
                    throw new InvalidOperationException("未被框选的副本引线发生变化。");
                return;
            }
            var nearest = after.Corners.OrderBy(p => p.DistanceTo(after.Center)).First();
            if (!after.Start.IsEqualTo(nearest) || !after.EndOnFrame || !after.DateAligned)
                throw new InvalidOperationException("引线没有连接最近轮廓角点和框边，或日期未对齐。");
        }
    }
}
