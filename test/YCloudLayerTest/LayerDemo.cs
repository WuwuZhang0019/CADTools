using System;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        // 在空图生成两个真实的插件块，保留图层的初始状态供手动开关和冻结。
        [CommandMethod("YUILAYERDEMO2", CommandFlags.Modal | CommandFlags.NoPaperSpace)]
        public void DrawLayerDemo()
        {
            var doc = CadApp.DocumentManager.MdiActiveDocument;
            var db = doc.Database;
            if (!CreateLayerDemo(db))
            {
                doc.Editor.WriteMessage("\n样例图层已存在，请在新建空图中运行。");
                return;
            }
            doc.Editor.Command("_.ZOOM", "_Extents");
            doc.Editor.WriteMessage("\n左边 12 月 1 日，右边 12 月 7 日。用 11 或 4 点任一侧的轮廓、引线或文字。");
        }

        private static bool CreateLayerDemo(Database db)
        {
            using (var tx = db.TransactionManager.StartTransaction())
            {
                string[] layers = { "DIM_MODI-Y20261201", "DIM_MODI-Y20261207" };
                const string marks = "YUILAYERDEMO-MARK";
                var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
                if (table.Has(layers[0]) || table.Has(layers[1]) || table.Has(marks))
                    return false;
                for (int i = 0; i < layers.Length; i++)
                {
                    var settings = new CloudSettings {
                        CloudLayer = layers[i], MarkLayer = marks, Revision = (i + 1).ToString(),
                        RevisionSecondLine = i == 0 ? "第一次修改" : "第二次修改",
                        Style = "Standard", DrawnDate = new DateTime(2026, 12, i == 0 ? 1 : 7),
                        Height = 4, DrawingScale = 10
                    };
                    settings.UseAutomaticArcs();
                    double x = i * 7000;
                    using (var outline = MakeCloud(db, settings, Matrix3d.Identity, new Point3d(x, 0, 0),
                        new Point3d(x + 4000, 2500, 0), out int[] corners))
                        InsertCloud(db, tx, db.CurrentSpaceId, outline, corners, settings, new Point3d(x + 4600, 900, 0));
                }
                tx.Commit();
            }
            return true;
        }
    }
}
