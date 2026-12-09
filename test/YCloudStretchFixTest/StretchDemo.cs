using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        [CommandMethod("YUISAFEDEMO", CommandFlags.Modal | CommandFlags.NoPaperSpace)]
        public void CreateStretchDemo()
        {
            var doc = CadApp.DocumentManager.MdiActiveDocument;
            var db = doc.Database;
            using (var tx = db.TransactionManager.StartTransaction())
            {
                var space = (BlockTableRecord)tx.GetObject(db.CurrentSpaceId, OpenMode.ForRead);
                if (space.Cast<ObjectId>().Any())
                {
                    doc.Editor.WriteMessage("\n请新建空白模型图再运行，本命令不会修改已有图元。");
                    return;
                }
                for (int i = 0; i < 2; i++)
                {
                    var s = new CloudSettings {
                        CloudLayer = "YUI-STRETCH-" + (i + 1), MarkLayer = "YUI-STRETCH-MARK",
                        Mark = true, Revision = "加点位", RevisionSecondLine = i == 0 ? "" : "照明",
                        Style = "Standard", DrawnDate = DateTime.Today, Height = 8, DrawingScale = 10
                    };
                    s.UseAutomaticArcs();
                    double y = i * 2300;
                    using (var cloud = MakeCloud(db, s, Matrix3d.Identity, new Point3d(0, y, 0),
                        new Point3d(2200, y + 1500, 0), out int[] corners))
                        InsertCloud(db, tx, space.ObjectId, cloud, corners, s, new Point3d(4900, y + 750, 0));
                }
                tx.Commit();
            }
            doc.Editor.Command("_.ZOOM", "_Extents");
            doc.Editor.WriteMessage("\n输入 S，从右往左框住右侧两个文字框，再拖动。云线保持原位，引线两端随标注的位置自动连接。");
        }
    }
}
