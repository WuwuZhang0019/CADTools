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
        internal Fixture()
        {
            void Add(int n, Entity e)
            {
                e.ObjectId = new ObjectId(Db, n);
                e.OwnerId = Definition;
                Db.Entities.Add(e.ObjectId, e);
            }
            Add(2, new Entity { Position = new Point3d(0, 0) });
            Add(3, new Line { StartPoint = new Point3d(1, 1), EndPoint = new Point3d(8, 4), LayerId = 7, EntityColor = 6 });
            Add(4, new Entity { Position = new Point3d(9, 4) });
            Add(5, new Entity { Position = new Point3d(10, 4) });
            Add(6, new Entity { Position = new Point3d(9, 6) });
            Mark = Enumerable.Range(3, 4).Select(n => new ObjectId(Db, n)).ToArray();
        }
        internal BlockReference Clone(double x = 0, bool rotate = false) => new BlockReference {
            BlockTableRecord = Definition, BlockTransform = new Matrix3d(x, 0, rotate) };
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
        preview.Set(a, f.Outline, f.Mark, new Vector3d(5, 2));
        preview.Set(b, f.Outline, f.Mark, new Vector3d(3, 4));
        preview.Set(otherBlock, other.Outline, other.Mark, new Vector3d(1, 1));
        var first = Draw(preview, f.Clone());
        Check(first, 0,0, 1,1, 13,6, 14,6, 15,6, 14,8);
        Check(Draw(preview, f.Clone(100, true)), 100,0, 99,1, 92,11, 92,12, 92,13, 90,12);
        Require(Draw(preview, f.Clone(100)).NativeFallback, "共用块定义且同位置但不同角度的参照串用了预览");
        for (int i = 0; i < 200; i++)
            preview.Set(f.Clone(), f.Outline, f.Mark, new Vector3d(i, 7));
        Check(Draw(preview, a), 0,0, 1,1, 207,11, 208,11, 209,11, 208,13);
        Check(Draw(preview, b), 100,0, 99,1, 92,11, 92,12, 92,13, 90,12);
        preview.Remove(a);
        Require(Draw(preview, a).NativeFallback, "回到原点后仍有旧预览");
        preview.Set(a, f.Outline, f.Mark.Take(3).ToArray(), new Vector3d(2, 1));
        Check(Draw(preview, a), 0,0, 1,1, 10,5, 11,5, 12,5);

        var failure = new WorldDraw();
        failure.Geometry.ThrowOn = f.Db.Entities[f.Mark[1]];
        preview.WorldDraw(a, failure);
        Require(failure.NativeFallback && failure.Geometry.Transform.Count == 0 && StretchDiagnostics.LastStage == "preview-draw",
            "显示中止时没有安全退出");
        preview.Clear(f.Db);
        Require(Draw(preview, a).NativeFallback && Draw(preview, b).NativeFallback, "结束或取消后残留预览");
        Require(first.Geometry.Retained.All(e => e.ObjectId.Database.Entities[e.ObjectId] == e),
            "CAD 图形缓存仍在使用已失效的图元");
        Require(((Line)f.Db.Entities[f.Mark[0]]).EndPoint.X == 8 && f.Db.Entities[f.Mark[3]].Position.Y == 6,
            "拖动预览修改了 DWG 图元");
        Check(Draw(preview, otherBlock), 0,0, 1,1, 9,5, 10,5, 11,5, 10,7);
        preview.Clear();
        Require(Draw(preview, otherBlock).NativeFallback, "卸载后残留预览");
        Console.WriteLine("PASS：多标注、重复采样、旋转副本、旧文字、日期、异常退出、取消清理和多文档隔离。");
    }
}
