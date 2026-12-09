using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
#if YCLOUD_PANEL_TEST
        private const string LayerCheckCommand = "YUIPANELLAYERCHECK";
#else
        private const string LayerCheckCommand = "YUILAYERCHECK2";
#endif
        // 用真实 AutoCAD 数据库检查最外块以及每个可点图元；不修改当前图纸或用户的 11、4 命令。
        [CommandMethod(LayerCheckCommand, CommandFlags.Modal)]
        public void CheckLayerIsolation()
        {
            var editor = CadApp.DocumentManager.MdiActiveDocument.Editor;
            var previous = HostApplicationServices.WorkingDatabase;
            using (var db = new Database(true, true))
            using (var events = new CloudLayerChanges(db))
            {
                try
                {
                    HostApplicationServices.WorkingDatabase = db;
                    if (!CreateLayerDemo(db)) throw new InvalidOperationException("未生成样例。");
                    ObjectId[][] picks;
                    using (var tx = db.TransactionManager.StartTransaction())
                    {
                        var space = (BlockTableRecord)tx.GetObject(db.CurrentSpaceId, OpenMode.ForRead);
                        picks = space.Cast<ObjectId>().Select(id =>
                        {
                            var block = (BlockReference)tx.GetObject(id, OpenMode.ForRead);
                            var record = CloudRecord.ReadSelection(block, tx, out var outline);
                            if (record == null || record.MarkParts.Length != 4 || block.LayerId == outline.LayerId)
                                throw new InvalidOperationException("块、轮廓或四个标注图元不完整。");
                            var parts = record.MarkParts.Select(part =>
                                CloudRecord.OwnedPart(part, outline, tx, OpenMode.ForRead).LayerId).ToArray();
                            if (parts.Distinct().Count() != 1 || parts[0] == block.LayerId || parts[0] == outline.LayerId ||
                                ((LayerTableRecord)tx.GetObject(parts[0], OpenMode.ForRead)).IsPlottable ||
                                !((LayerTableRecord)tx.GetObject(outline.LayerId, OpenMode.ForRead)).IsPlottable ||
                                !((LayerTableRecord)tx.GetObject(block.LayerId, OpenMode.ForRead)).IsPlottable)
                                throw new InvalidOperationException("引线、文字、日期与打印设置不一致。");
                            return new[] { block.LayerId, outline.LayerId }.Concat(parts).ToArray();
                        }).ToArray();
                    }
                    if (picks.Length != 2 || picks[0].Intersect(picks[1]).Any())
                        throw new InvalidOperationException("两批共享可被拾取的图层。");
                    for (int batch = 0; batch < 2; batch++)
                    foreach (ObjectId id in picks[batch].Distinct())
                    foreach (bool freeze in new[] { false, true })
                    foreach (bool hide in new[] { true, false })
                    {
                        using (var tx = db.TransactionManager.StartTransaction())
                        {
                            var hit = (LayerTableRecord)tx.GetObject(id, OpenMode.ForWrite);
                            if (freeze) hit.IsFrozen = hide; else hit.IsOff = hide;
                            tx.Commit();
                        }
                        events.Flush();
                        using (var tx = db.TransactionManager.StartOpenCloseTransaction())
                        {
                            for (int i = 0; i < picks.Length; i++)
                            foreach (ObjectId part in picks[i])
                            {
                                var layer = (LayerTableRecord)tx.GetObject(part, OpenMode.ForRead);
                                bool expected = i == batch && hide;
                                if (layer.IsOff != (!freeze && expected) || layer.IsFrozen != (freeze && expected))
                                    throw new InvalidOperationException("独立开关/冻结失败：" + layer.Name);
                            }
                        }
                    }
                    editor.WriteMessage($"\n{LayerCheckCommand} PASS");
                }
                catch (System.Exception error) { editor.WriteMessage($"\n{LayerCheckCommand} FAIL " + error.Message); }
                finally { HostApplicationServices.WorkingDatabase = previous; }
            }
        }
    }
}
