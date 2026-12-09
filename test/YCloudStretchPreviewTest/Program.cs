using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;
using YCloud;

internal static class Program
{
    private sealed class Fixture
    {
        internal readonly Database Db = new Database();
        internal ObjectId Definition => new ObjectId(Db, 1);
        internal ObjectId Outline => new ObjectId(Db, 2);
        internal readonly ObjectId[] Mark;
        private readonly Polyline cloud = new Polyline {
            Vertices = new[] { new Point3d(0, -2), new Point3d(2, -2), new Point3d(2, 0), new Point3d(0, 0) } };
        private readonly Polyline frame = new Polyline {
            Position = new Point3d(9, 0),
            Vertices = new[] { new Point3d(8, -1), new Point3d(14, -1), new Point3d(14, 1), new Point3d(8, 1) } };
        internal readonly MText Date = new MText {
            Position = new Point3d(8, 2), ActualWidth = 4, TextHeight = 3, Attachment = AttachmentPoint.BottomLeft };
        internal Fixture()
        {
            void Add(int n, Entity e)
            {
                e.ObjectId = new ObjectId(Db, n);
                e.OwnerId = Definition;
                Db.Entities.Add(e.ObjectId, e);
            }
            Add(2, cloud);
            Add(3, new Line { StartPoint = new Point3d(2, 0), EndPoint = new Point3d(8, 0), LayerId = 7, EntityColor = 6 });
            Add(4, frame);
            Add(5, new Entity { Position = new Point3d(10, 0) });
            Add(6, Date);
            Mark = Enumerable.Range(3, 4).Select(n => new ObjectId(Db, n)).ToArray();
        }
        internal BlockReference Clone(double x = 0, bool rotate = false) => new BlockReference {
            BlockTableRecord = Definition, BlockTransform = new Matrix3d(x, 0, rotate) };
        internal RevisionPlacement Plan(double x, bool dated = true, double y = 0) =>
            RevisionPlacement.Plan(cloud, new[] { 0, 1, 2, 3 }, frame, dated ? Date : null, new Vector3d(x, y));
    }

    private static void Require(bool ok, string label)
    {
        if (!ok) throw new InvalidOperationException(label);
    }
    private static WorldDraw Draw(CloudStretchPreview preview, BlockReference block)
    {
        var w = new WorldDraw();
        w.SubEntityTraits.Layer = 10;
        w.SubEntityTraits.TrueColor = 2;
        preview.WorldDraw(block, w);
        Require(w.Geometry.Transform.Count == 0 && w.SubEntityTraits.Layer == 10 && w.SubEntityTraits.TrueColor == 2,
            "预览未恢复 CAD 原先的图层、颜色或变换");
        return w;
    }

    private static void Check(WorldDraw draw, params int[] xy)
    {
        var actual = draw.Geometry.Points.SelectMany(p => new[] { p.X, p.Y }).ToArray();
        Require(!draw.NativeFallback && actual.SequenceEqual(xy.Select(i => (double)i)),
            "轮廓、引线、框、文字或日期位置不正确：" + string.Join(",", actual));
    }

    private static void Main()
    {
        var preview = new CloudStretchPreview();
        var f = new Fixture();
        var other = new Fixture();
        var dynamicBlock = f.Clone();
        dynamicBlock.IsDynamicBlock = true;
        Require(!preview.IsApplicable(dynamicBlock), "动态块不应进入云线预览");
        var a = f.Clone();
        var b = f.Clone(100, true);
        var otherBlock = other.Clone();
        preview.Set(a, f.Outline, f.Mark, f.Plan(5));
        preview.Set(b, f.Outline, f.Mark, f.Plan(3));
        preview.Set(otherBlock, other.Outline, other.Mark, other.Plan(1));
        var first = Draw(preview, f.Clone());
        Check(first, 0,0, 2,0, 13,0, 14,0, 15,0, 13,2);
        Check(Draw(preview, f.Clone(100, true)), 100,0, 100,2, 100,11, 100,12, 100,13, 98,11);
        Require(Draw(preview, f.Clone(100)).NativeFallback, "共用块定义且同位置但不同角度的参照串用了预览");
        preview.Set(a, f.Outline, f.Mark, f.Plan(-16));
        Check(Draw(preview, a), 0,0, 0,0, -2,0, -7,0, -6,0, -6,2);
        var oblique = f.Plan(5, y: 20);
        Require(oblique.End.X > 13 && (f.Date.Location + oblique.DateOffset).X == 13,
            "斜向拉伸时日期应靠框左边，不能随引线端在底边上滑动");
        f.Date.Attachment = AttachmentPoint.BottomCenter; // 旧图的日期以底边中心为插入点。
        var legacyDate = f.Plan(-16);
        Require((f.Date.Location + legacyDate.DateOffset).X == -4,
            "旧图居中附着的日期没有换到引线的另一侧");
        f.Date.Attachment = AttachmentPoint.BottomLeft;
        for (int i = 0; i < 200; i++)
            preview.Set(f.Clone(), f.Outline, f.Mark, f.Plan(i));
        Check(Draw(preview, a), 0,0, 2,0, 207,0, 208,0, 209,0, 207,2);
        Check(Draw(preview, b), 100,0, 100,2, 100,11, 100,12, 100,13, 98,11);
        preview.Remove(a);
        Require(Draw(preview, a).NativeFallback, "回到原点后仍有旧预览");
        preview.Set(a, f.Outline, f.Mark.Take(3).ToArray(), f.Plan(2, dated: false));
        Check(Draw(preview, a), 0,0, 2,0, 10,0, 11,0, 12,0);

        var failure = new WorldDraw();
        failure.Geometry.ThrowOn = f.Db.Entities[f.Mark[1]];
        preview.WorldDraw(a, failure);
        Require(failure.NativeFallback && failure.Geometry.Transform.Count == 0 && StretchDiagnostics.LastStage == "preview-draw",
            "显示中止时没有安全退出");
        preview.Clear(f.Db);
        Require(Draw(preview, a).NativeFallback && Draw(preview, b).NativeFallback, "结束或取消后残留预览");
        Require(first.Geometry.Retained.All(e => e.ObjectId.Database.Entities[e.ObjectId] == e),
            "CAD 图形缓存仍在使用已失效的图元");
        Require(((Line)f.Db.Entities[f.Mark[0]]).EndPoint.X == 8 && f.Date.Position.X == 8 && f.Date.Position.Y == 2,
            "拖动预览修改了 DWG 图元");
        Check(Draw(preview, otherBlock), 0,0, 2,0, 9,0, 10,0, 11,0, 9,2);
        preview.Clear();
        Require(Draw(preview, otherBlock).NativeFallback, "卸载后残留预览");
        Console.WriteLine("PASS：跨侧两端换位、日期对齐、多标注、旋转副本、取消清理和多文档隔离。");
    }
}
