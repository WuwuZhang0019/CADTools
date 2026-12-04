using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        // 在原生 CAD 中使用内存数据库，核对块属性、实际图元与共享副本。
        [CommandMethod("YUIPROPCHECK", CommandFlags.Modal)]
        public void CheckBlockProperties()
        {
            var editor = CadApp.DocumentManager.MdiActiveDocument.Editor;
            var previous = HostApplicationServices.WorkingDatabase;
            using (var db = new Database(true, true))
            {
                try
                {
                    HostApplicationServices.WorkingDatabase = db;
                    CheckBlockProperties(db);
                    editor.WriteMessage("\nYUIPROPCHECK PASS");
                }
                catch (System.Exception error)
                {
                    editor.WriteMessage($"\nYUIPROPCHECK FAIL：{error.Message}");
                }
                finally { HostApplicationServices.WorkingDatabase = previous; }
            }
        }

        private static void CheckBlockProperties(Database db)
        {
            using (var tx = db.TransactionManager.StartTransaction())
            {
                var drawnDate = new DateTime(2026, 12, 4);
                var settings = new CloudSettings { Mark = false, Style = "Standard", DrawnDate = drawnDate };
                using (var outline = MakeCloud(db, settings, Matrix3d.Identity, Point3d.Origin,
                    new Point3d(1600, 900, 0), out var corners))
                    InsertCloud(db, tx, db.CurrentSpaceId, outline, corners, settings, null);

                var space = (BlockTableRecord)tx.GetObject(db.CurrentSpaceId, OpenMode.ForWrite);
                var original = (BlockReference)tx.GetObject(space.Cast<ObjectId>().Single(), OpenMode.ForRead);
                Require(original.AttributeCollection.Count == CloudPropertyValues.Tags.Length, "新画云线缺少属性。");
                var styles = (TextStyleTable)tx.GetObject(db.TextStyleTableId, OpenMode.ForWrite);
                using (var style = new TextStyleTableRecord { Name = "YCloudTestStyle", FileName = "txt.shx" })
                {
                    styles.Add(style);
                    tx.AddNewlyCreatedDBObject(style, true);
                }
                using (var copy = new BlockReference(new Point3d(2500, 200, 0), original.BlockTableRecord))
                {
                    space.AppendEntity(copy);
                    tx.AddNewlyCreatedDBObject(copy, true);
                    var tags = new HashSet<string>();
                    CloudAttributes.Synchronize(copy, tags, tx);
                    Require(copy.AttributeCollection.Count == 9, "旧参照未补全属性。");

                    var edits = new Dictionary<string, string>
                    {
                        ["轮廓样式"] = "手绘", ["比例"] = "10", ["云线图层"] = "CLOUD-P", ["引线图层"] = "CLOUD-Y",
                        ["修改版次"] = "是", ["版次"] = "A2", ["第二行"] = "新增照明", ["文字样式"] = "YCloudTestStyle", ["字高"] = "4.5"
                    };
                    foreach (ObjectId id in copy.AttributeCollection)
                    {
                        var field = (AttributeReference)tx.GetObject(id, OpenMode.ForWrite);
                        Require(field.Invisible, "属性出现在图面。");
                        field.TextString = edits[field.Tag];
                        tags.Add(field.Tag);
                    }
                    CloudAttributes.Synchronize(copy, tags, tx);
                    Require(copy.BlockTableRecord != original.BlockTableRecord, "编辑影响了共享块定义。");
                    var record = CloudRecord.ReadSelection(copy, tx, out var cloud);
                    Require(record.TryReadMark(cloud, tx, out var leader, out var frame), "版次未生成。");
                    var text = (MText)tx.GetObject(record.MarkParts[2], OpenMode.ForRead);
                    var date = (MText)tx.GetObject(record.MarkParts[3], OpenMode.ForRead);
                    Require(record.Settings.DrawnDate == drawnDate && date.Contents == "2026.12.4" &&
                        date.Layer == leader.Layer && date.Location.Y > frame.GeometricExtents.MaxPoint.Y,
                        "创建日期未保留在标注上方。");
                    Require(cloud.Layer == "CLOUD-P" && leader.Layer == "CLOUD-Y" && frame.NumberOfVertices == 4, "框线或图层错误。");
                    Require(!((LayerTableRecord)tx.GetObject(leader.LayerId, OpenMode.ForRead)).IsPlottable, "引线图层应为不打印。");
                    Require(text.TextHeight == 45 && text.TextStyleId == styles["YCloudTestStyle"] &&
                        text.Contents.Contains("A2") && text.Contents.Contains(@"\P新增照明"), "实际标注与特性不一致。");
                    Require(record.Settings.Calligraphy && record.Settings.DrawingScale == 10 &&
                        !CloudAttributes.NeedsRefresh(copy, record.ReadCurrentSettings(cloud, tx), tx), "云线参数与属性不一致。");
                    Require(!CloudRecord.ReadSelection(original, tx, out _).Settings.Mark, "原云线被联动修改。");
                    var toggle = copy.AttributeCollection.Cast<ObjectId>().Select(id =>
                        (AttributeReference)tx.GetObject(id, OpenMode.ForWrite)).Single(a => a.Tag == "修改版次");
                    toggle.TextString = "否";
                    CloudAttributes.Synchronize(copy, new HashSet<string> { toggle.Tag }, tx);
                    var unmarked = CloudRecord.ReadSelection(copy, tx, out _);
                    Require(unmarked.MarkParts.Length == 0 && unmarked.Settings.DrawnDate == drawnDate,
                        "关闭版次后未正确保留原绘制日期。");
                }
                tx.Commit();
            }
        }

        private static void Require(bool valid, string message)
        {
            if (!valid)
                throw new InvalidOperationException(message);
        }
    }
}
