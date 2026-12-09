using System;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
#if YCLOUD_PANEL_TEST
        private const string LayerDemoCommand = "YUIPANELDEMO";
#else
        private const string LayerDemoCommand = "YUILAYERDEMO2";
#endif
        // 在空图生成两个真实的插件块，保留图层的初始状态供手动开关和冻结。
        [CommandMethod(LayerDemoCommand, CommandFlags.Modal | CommandFlags.NoPaperSpace)]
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
            doc.Editor.WriteMessage("\n左组标注在云线左边，右组标注在云线右边。可用夹点或 S 跨侧移动，再用 11、4 检查批次图层。");
        }

        private static bool CreateLayerDemo(Database db)
        {
            using (var tx = db.TransactionManager.StartTransaction())
            {
                DateTime today = DateTime.Today;
                string[] layers = { CloudLayerNames.ForDate("YUI-DEMO-P1", today), CloudLayerNames.ForDate("YUI-DEMO-P2", today) };
                string marks = CloudLayerNames.ForDate("YUI-DEMO-Y", today);
                string overall = CloudLayerNames.ForDate("YUI-DEMO-YCLOUD", today);
                var table = (LayerTable)tx.GetObject(db.LayerTableId, OpenMode.ForRead);
                if (table.Has(layers[0]) || table.Has(layers[1]) || table.Has(marks) || table.Has(overall))
                    return false;
                for (int i = 0; i < layers.Length; i++)
                {
                    var settings = new CloudSettings {
                        CloudLayer = layers[i], MarkLayer = marks, OverallLayer = overall, Revision = (i + 1).ToString(),
                        RevisionSecondLine = i == 0 ? "第一次修改" : "第二次修改",
                        Style = "Standard", DrawnDate = today,
                        Height = 4, DrawingScale = 10
                    };
                    settings.UseAutomaticArcs();
                    double x = i * 8400;
                    using (var outline = MakeCloud(db, settings, Matrix3d.Identity, new Point3d(x, 0, 0),
                        new Point3d(x + 4000, 2500, 0), out int[] corners))
                        InsertCloud(db, tx, db.CurrentSpaceId, outline, corners, settings,
                            new Point3d(x + (i == 0 ? -1900 : 5900), 1900, 0));
                }
                tx.Commit();
            }
            return true;
        }
    }
}
