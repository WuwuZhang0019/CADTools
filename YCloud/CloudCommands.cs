using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows.Forms;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.Colors;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;
using Exception = System.Exception;

[assembly: CommandClass(typeof(YCloud.CloudCommands))]
[assembly: ExtensionApplication(typeof(YCloud.CloudIntegration))]

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        [CommandMethod("YUI", CommandFlags.Modal | CommandFlags.NoPaperSpace)]
        public void DrawCloud()
        {
            Document doc = CadApp.DocumentManager.MdiActiveDocument;
            Editor editor = doc.Editor;
            Database database = doc.Database;
            try
            {
                string version = typeof(CloudCommands).Assembly.GetName().Version.ToString(3);
                editor.WriteMessage($"\nYUI {version}");
                try
                {
                    UpgradeLooseClouds(database, editor);
                }
                catch (Autodesk.AutoCAD.Runtime.Exception error)
                {
                    editor.WriteMessage($"\n未能检查旧版云线，仍可绘制新云线。{error.Message}");
                }

                using (var form = CreateForm(database, CloudSettings.Read(), false))
                {
                    bool closed = false;
                    bool prompting = false;
                    bool refreshQueued = false;

                    void InterruptPrompt()
                    {
                        if (!prompting || refreshQueued || doc != CadApp.DocumentManager.MdiActiveDocument)
                            return;

                        refreshQueued = true;
                        try
                        {
                            doc.Window.Focus();
                            // 将关键字交给当前提示，等该提示返回后再启动新的输入。
                            doc.SendStringToExecute(PointPreview.RefreshKeyword + "\n", true, false, false);
                        }
                        catch (Autodesk.AutoCAD.Runtime.Exception error)
                        {
                            refreshQueued = false;
                            editor.WriteMessage($"\n未能切换当前输入。{error.Message}");
                        }
                    }

                    T ReadPrompt<T>(Func<T> prompt)
                    {
                        prompting = true;
                        try
                        {
                            return prompt();
                        }
                        finally
                        {
                            prompting = false;
                        }
                    }

                    PromptStatus Drag(PointPreview jig)
                    {
                        jig.EnableRefresh = true;
                        PromptResult result = ReadPrompt(() => editor.Drag(jig));
                        if (!jig.RefreshRequested && result.Status != PromptStatus.Keyword)
                            return result.Status;
                        refreshQueued = false;
                        return PromptStatus.Keyword;
                    }

                    bool InputChanged(CloudMode mode, PromptStatus status) =>
                        refreshQueued || mode != form.Mode || status == PromptStatus.Keyword;

                    form.ModeChanged += (_, __) => InterruptPrompt();
                    form.FormClosing += (_, __) =>
                    {
                        closed = true;
                        CloudSettings settings = form.ReadSettings();
                        if (ValidateInput(settings) == null)
                            SaveDefaults(editor, settings);
                        InterruptPrompt();
                    };
                    Autodesk.AutoCAD.ApplicationServices.Application.ShowModelessDialog(form);
                    doc.Window.Focus();
                    while (!closed)
                    {
                        CloudMode mode = form.Mode;
                        Point3d first = Point3d.Origin;
                        ObjectId source = ObjectId.Null;
                        PromptStatus status;
                        if (mode == CloudMode.Pick)
                        {
                            var options = new PromptEntityOptions("\n选择用于生成云线的闭合对象 <退出>") { AllowNone = true };
                            options.SetRejectMessage("\n请选择闭合平面曲线。");
                            options.AddAllowedClass(typeof(Curve), false);
                            PointPreview.AddRefreshKeyword(options);
                            PromptEntityResult hit = ReadPrompt(() => editor.GetEntity(options));
                            if (hit.Status == PromptStatus.Keyword)
                                refreshQueued = false;
                            status = hit.Status;
                            if (status == PromptStatus.OK)
                                source = hit.ObjectId;
                        }
                        else
                        {
                            string prompt = mode == CloudMode.Circle
                                ? "\n指定圆形云线的圆心 <退出>"
                                : "\n指定矩形云线的第一个角点 <退出>";
                            var jig = new PointPreview(prompt);
                            status = Drag(jig);
                            first = jig.Point;
                        }

                        if (closed)
                            break;
                        if (InputChanged(mode, status))
                            continue;
                        if (status != PromptStatus.OK)
                            break;

                        CloudSettings settings = form.ReadSettings();
                        string validationError = ValidateSettings(database, settings);
                        if (validationError != null)
                        {
                            editor.WriteMessage("\n" + validationError);
                            continue;
                        }
                        SaveDefaults(editor, settings);

                        int[] corners = Array.Empty<int>();
                        CloudBoundary boundary = null;
                        using (Polyline cloud = mode == CloudMode.Pick
                            ? PickOutline(doc, settings, source, out boundary)
                            : DrawOutline(doc, settings, first, Drag, out corners, out boundary, out status))
                        {
                            if (closed)
                                break;
                            if (InputChanged(mode, status))
                                continue;
                            if (status != PromptStatus.OK)
                                break;
                            if (cloud == null)
                                continue;

                            bool requestedMark = settings.Mark;
                            Point3d? anchor = requestedMark
                                ? PlaceMark(doc, cloud, corners, settings, Matrix3d.Identity, true, jig => status = Drag(jig))
                                : null;
                            if (closed)
                                break;
                            if (InputChanged(mode, status))
                                continue;
                            settings.Mark = anchor.HasValue;

                            // 本次图面写入只放一个块参照。云线和标注从一开始就是块内图元。
                            try
                            {
                                using (var tx = database.TransactionManager.StartTransaction())
                                {
                                    InsertCloud(database, tx, database.CurrentSpaceId, cloud, corners, settings, anchor, boundary);
                                    tx.Commit();
                                }
                            }
                            catch (Exception error) when (error is InvalidOperationException || error is Autodesk.AutoCAD.Runtime.Exception)
                            {
                                editor.WriteMessage($"\n本条云线未生成。{error.Message}");
                                continue;
                            }

                            if (requestedMark && !settings.Mark)
                            {
                                editor.WriteMessage("\n已生成云线块，未放置版次。");
                                break;
                            }
                            editor.WriteMessage("\n已生成整体云线。");
                        }
                    }
                    if (!closed)
                        form.Close();
                }
            }
            catch (Exception error)
            {
                editor.WriteMessage($"\nYUI 绘制失败。{error.Message}");
            }
        }

        private static Polyline PickOutline(Document document, CloudSettings settings, ObjectId source, out CloudBoundary boundary)
        {
            Database database = document.Database;
            boundary = null;
            using (var tx = database.TransactionManager.StartOpenCloseTransaction())
            {
                if (tx.GetObject(source, OpenMode.ForRead) is Entity entity && entity.OwnerId == database.CurrentSpaceId)
                    CloudPaths.TryReadBoundary(entity, out boundary);
            }
            if (boundary == null)
            {
                document.Editor.WriteMessage("\n请选择支持的闭合平面曲线。块内对象和开放曲线请跳过。");
                return null;
            }

            return MakeClosedCloud(document, settings, boundary);
        }

        private static Polyline DrawOutline(Document document, CloudSettings settings, Point3d first,
            Func<PointPreview, PromptStatus> drag, out int[] corners, out CloudBoundary boundary, out PromptStatus status)
        {
            Editor editor = document.Editor;
            Database database = document.Database;
            corners = Array.Empty<int>();
            boundary = null;
            Matrix3d plane = editor.CurrentUserCoordinateSystem;
            Matrix3d inverse = plane.Inverse();
            Point3d start = first.TransformBy(inverse);
            bool circle = settings.Mode == CloudMode.Circle;
            string prompt = circle ? "\n指定圆周上一点 <退出>" : "\n指定矩形云线的另一个角点 <退出>";
            var second = new PointPreview(prompt, (view, point) =>
            {
                Point3d end = point.TransformBy(inverse);
                using (Polyline preview = circle
                    ? CloudPaths.MakeCircle(database, settings, plane, start, end)
                    : MakeCloud(database, settings, plane, start, end, out _))
                {
                    if (preview != null)
                    {
                        preview.ColorIndex = 6;
                        view.Draw(preview);
                    }
                }
            });
            status = drag(second);
            if (status != PromptStatus.OK)
                return null;

            Point3d finish = second.Point.TransformBy(inverse);
            if (!circle)
            {
                Polyline rectangle = MakeCloud(database, settings, plane, start, finish, out corners);
                if (rectangle == null)
                    editor.WriteMessage("\n矩形宽高须大于零。弧段过多时请增大出图比例。");
                return rectangle;
            }

            boundary = CloudPaths.CircleBoundary(plane, start, finish);
            if (boundary == null)
            {
                editor.WriteMessage("\n圆半径须大于零。请重新指定圆心和圆周点。");
                return null;
            }

            return MakeClosedCloud(document, settings, boundary);
        }

        private static Polyline MakeClosedCloud(Document document, CloudSettings settings, CloudBoundary boundary)
        {
            Polyline cloud = CloudPaths.MakePicked(document.Database, settings, boundary);
            if (cloud == null)
                document.Editor.WriteMessage("\n无法生成该轮廓。弧段过多时请增大出图比例。");
            return cloud;
        }

        [CommandMethod("YCLOUDEDIT", CommandFlags.Modal | CommandFlags.UsePickSet)]
        public void EditCloud()
        {
            Document doc = CadApp.DocumentManager.MdiActiveDocument;
            Database database = doc.Database;
            Editor editor = doc.Editor;
            try
            {
                ObjectId id = CloudIntegration.TakeEditTarget(doc);
                if (id.IsNull)
                {
                    var options = new PromptEntityOptions("\n选择要编辑的修订云线：");
                    options.SetRejectMessage("\n请选择修订云线。");
                    options.AddAllowedClass(typeof(Polyline), true);
                    options.AddAllowedClass(typeof(BlockReference), true);
                    var selection = editor.GetEntity(options);
                    if (selection.Status != PromptStatus.OK)
                        return;
                    id = selection.ObjectId;
                }
                editor.SetImpliedSelection(Array.Empty<ObjectId>());

                CloudSettings settings;
                Point3d? anchor = null;
                using (var tx = database.TransactionManager.StartTransaction())
                {
                    var selected = tx.GetObject(id, OpenMode.ForRead) as Entity;
                    CloudRecord record = CloudRecord.ReadSelection(selected, tx, out Polyline cloud);
                    if (record == null)
                    {
                        editor.WriteMessage("\n请选择升级云线创建的修订云线。");
                        return;
                    }
                    if (record.MarkParts.Length == 3 &&
                        CloudRecord.OwnedPart(record.MarkParts[1], cloud, tx, OpenMode.ForRead) is Polyline outline &&
                        outline.NumberOfVertices >= 3)
                        anchor = RevisionMark.GetAnchor(outline);
                    settings = record.Settings;
                    settings.Mark = anchor.HasValue;
                    record.ReadLayers(cloud, tx);
                }

                using (var form = CreateForm(database, settings, true))
                {
                    if (Autodesk.AutoCAD.ApplicationServices.Application.ShowModalDialog(form) != DialogResult.OK)
                        return;
                    settings = form.ReadSettings();
                }
                using (var tx = database.TransactionManager.StartTransaction())
                {
                    var selected = (Entity)tx.GetObject(id, OpenMode.ForRead);
                    CloudRecord record = CloudRecord.ReadSelection(selected, tx, out Polyline original);
                    if (record == null)
                        return;
                    using (Polyline cloud = CloudGeometry.CopyOutline(original))
                    {
                        int[] corners = record.Corners;
                        if (record.Settings.Minimum != settings.Minimum || record.Settings.Maximum != settings.Maximum ||
                            record.Settings.DrawingScale != settings.DrawingScale || record.Settings.Calligraphy != settings.Calligraphy)
                        {
                            if (!RebuildOutline(cloud, record, settings, ref corners))
                            {
                                editor.WriteMessage("\n无法按该比例重建轮廓。弧段过多时请增大出图比例。");
                                return;
                            }
                        }

                        var existingBlock = selected as BlockReference;
                        if (!settings.Mark)
                            anchor = null;
                        else if (!anchor.HasValue)
                        {
                            anchor = PlaceMark(doc, cloud, corners, settings,
                                existingBlock?.BlockTransform ?? Matrix3d.Identity, false);
                            if (!anchor.HasValue)
                                return;
                        }

                        if (existingBlock != null)
                        {
                            // COPY 可能共享块定义。创建新定义，只更新本次所选块参照。
                            ObjectId definition = WriteDefinition(database, tx, cloud, corners, settings, anchor, record.Boundary);
                            var writable = (BlockReference)tx.GetObject(id, OpenMode.ForWrite);
                            writable.BlockTableRecord = definition;
                        }
                        else
                        {
                            InsertCloud(database, tx, original.OwnerId, cloud, corners, settings, anchor);
                            foreach (ObjectId part in record.MarkParts)
                                CloudRecord.OwnedPart(part, original, tx, OpenMode.ForWrite)?.Erase();
                            tx.GetObject(id, OpenMode.ForWrite).Erase();
                        }
                    }
                    tx.Commit();
                }
            }
            catch (Exception error)
            {
                editor.WriteMessage($"\nYCLOUDEDIT 编辑失败。{error.Message}");
            }
        }

        private static bool RebuildOutline(Polyline cloud, CloudRecord record, CloudSettings settings, ref int[] corners)
        {
            if (!cloud.Closed || corners.Any(index => index < 0 || index >= cloud.NumberOfVertices))
                return false;
            if (record.Boundary != null)
                return CloudPaths.TrySetOutline(cloud, settings, record.Boundary);
            Point2d[] rectangle = corners.Select(cloud.GetPoint2dAt).ToArray();
            return CloudGeometry.SetOutline(cloud, rectangle, settings, out corners);
        }

        private static SettingsForm CreateForm(Database database, CloudSettings settings, bool edit)
        {
            using (var tx = database.TransactionManager.StartOpenCloseTransaction())
            {
                var table = (TextStyleTable)tx.GetObject(database.TextStyleTableId, OpenMode.ForRead);
                var names = new List<string>();
                foreach (ObjectId id in table)
                {
                    var entry = (TextStyleTableRecord)tx.GetObject(id, OpenMode.ForRead);
                    if (!entry.IsShapeFile && !entry.IsDependent)
                        names.Add(entry.Name);
                }
                names.Sort(StringComparer.CurrentCultureIgnoreCase);
                var current = (TextStyleTableRecord)tx.GetObject(database.Textstyle, OpenMode.ForRead);
                return new SettingsForm(settings, names.ToArray(), current.Name, edit, values => ValidateSettings(database, values));
            }
        }

        private static Polyline MakeCloud(Database database, CloudSettings settings, Matrix3d plane,
            Point3d start, Point3d end, out int[] corners)
        {
            var cloud = new Polyline();
            try
            {
                cloud.SetDatabaseDefaults(database);
                if (CloudGeometry.SetOutline(cloud, CloudGeometry.RectangularCorners(start, end), settings, out corners))
                {
                    cloud.Elevation = start.Z;
                    cloud.TransformBy(plane);
                    return cloud;
                }
            }
            catch
            {
                cloud.Dispose();
                throw;
            }
            cloud.Dispose();
            return null;
        }

        private static Point3d? PlaceMark(Document doc, Polyline cloud, int[] corners, CloudSettings settings,
            Matrix3d localToWorld, bool showOutline, Func<PointPreview, PromptStatus> drag = null)
        {
            Database database = doc.Database;
            Matrix3d worldToLocal = localToWorld.Inverse();
            ObjectId style;
            using (var tx = database.TransactionManager.StartOpenCloseTransaction())
                style = ResolveStyle(database, tx, settings);
            var jig = new PointPreview("\n指定版次标注的位置 <取消>", (view, point) =>
            {
                if (showOutline)
                {
                    cloud.ColorIndex = 6;
                    view.Draw(cloud);
                }
                using (var mark = new RevisionMark(database, cloud, corners, point.TransformBy(worldToLocal), settings, style))
                {
                    bool transformed = !localToWorld.IsEqualTo(Matrix3d.Identity);
                    if (transformed && !view.PushModelTransform(localToWorld))
                        return;
                    try
                    {
                        foreach (Entity part in mark.Entities)
                        {
                            part.ColorIndex = 6;
                            view.Draw(part);
                        }
                    }
                    finally
                    {
                        if (transformed)
                            view.PopModelTransform();
                    }
                }
            });
            PromptStatus status = drag == null ? doc.Editor.Drag(jig).Status : drag(jig);
            if (status != PromptStatus.OK)
                return null;
            return jig.Point.TransformBy(worldToLocal);
        }

        private static void InsertCloud(Database database, Transaction tx, ObjectId spaceId, Polyline cloud,
            int[] corners, CloudSettings settings, Point3d? anchor, CloudBoundary boundary = null)
        {
            Point3d insertionPoint = cloud.GetPoint3dAt(0);
            var toLocal = Matrix3d.Displacement(Point3d.Origin - insertionPoint);
            cloud.TransformBy(toLocal);
            ObjectId definition = WriteDefinition(database, tx, cloud, corners, settings,
                anchor?.TransformBy(toLocal), boundary?.TransformBy(toLocal));
            ObjectId referenceLayer = RequireLayer(database, tx, CloudSettings.ReferenceLayer, true);
            AppendCloudReference(database, tx, spaceId, definition, insertionPoint, referenceLayer);
        }

        private static void AppendCloudReference(Database database, Transaction tx, ObjectId spaceId,
            ObjectId definition, Point3d insertionPoint, ObjectId referenceLayer)
        {
            var space = (BlockTableRecord)tx.GetObject(spaceId, OpenMode.ForWrite);
            using (var reference = new BlockReference(insertionPoint, definition))
            {
                reference.SetDatabaseDefaults(database);
                reference.LayerId = referenceLayer;
                space.AppendEntity(reference);
                tx.AddNewlyCreatedDBObject(reference, true);
            }
        }

        private static ObjectId WriteDefinition(Database database, Transaction tx, Polyline cloud, int[] corners,
            CloudSettings settings, Point3d? anchor, CloudBoundary boundary = null)
        {
            using (var definition = CreateEmptyCloudBlock(database, tx))
            {
                cloud.LayerId = RequireLayer(database, tx, settings.CloudLayer, true);
                cloud.ColorIndex = 256;
                definition.AppendEntity(cloud);
                tx.AddNewlyCreatedDBObject(cloud, true);
                ObjectId[] parts = anchor.HasValue
                    ? WriteMark(database, tx, definition, cloud, corners, anchor.Value, settings)
                    : Array.Empty<ObjectId>();
                new CloudRecord(settings, corners, parts, boundary).WriteBlockOutline(cloud, tx);
                return definition.ObjectId;
            }
        }

        private static BlockTableRecord CreateEmptyCloudBlock(Database database, Transaction tx)
        {
            var table = (BlockTable)tx.GetObject(database.BlockTableId, OpenMode.ForWrite);
            var definition = new BlockTableRecord { Name = "*U" };
            try
            {
                table.Add(definition);
                tx.AddNewlyCreatedDBObject(definition, true);
                return definition;
            }
            catch
            {
                definition.Dispose();
                throw;
            }
        }

        private static void UpgradeLooseClouds(Database database, Editor editor)
        {
            ObjectId spaceId = database.CurrentSpaceId;
            var candidates = new List<(Point3d Insertion, ObjectId[] Members)>();
            int skipped = 0;
            using (var scan = database.TransactionManager.StartOpenCloseTransaction())
            {
                var space = (BlockTableRecord)scan.GetObject(spaceId, OpenMode.ForRead);
                if (!space.IsLayout)
                    return;

                foreach (ObjectId id in space)
                {
                    if (id.IsErased || id.ObjectClass.DxfName != "LWPOLYLINE")
                        continue;
                    var cloud = (Polyline)scan.GetObject(id, OpenMode.ForRead);
                    CloudRecord record = CloudRecord.ReadLooseOutline(cloud, scan);
                    if (record == null)
                        continue;

                    Entity[] parts = record.MarkParts.Select(part =>
                        CloudRecord.OwnedPart(part, cloud, scan, OpenMode.ForRead)).ToArray();
                    if (cloud.NumberOfVertices == 0 || record.MarkParts.Contains(id) ||
                        (parts.Length != 0 && (!(parts[0] is Line) || !(parts[1] is Polyline) || parts[2] is not (DBText or MText))) ||
                        IsUnavailableForUpgrade(cloud, scan) || parts.Any(part => IsUnavailableForUpgrade(part, scan)))
                    {
                        skipped++;
                        continue;
                    }
                    candidates.Add((cloud.GetPoint3dAt(0), new[] { id }.Concat(record.MarkParts).ToArray()));
                }
            }

            int upgraded = 0;
            foreach (var candidate in candidates)
            {
                try
                {
                    using (var tx = database.TransactionManager.StartTransaction())
                    using (var definition = CreateEmptyCloudBlock(database, tx))
                    using (var members = new ObjectIdCollection(candidate.Members))
                    {
                        ObjectId referenceLayer = RequireLayer(database, tx, CloudSettings.ReferenceLayer, true);
                        // 扫描已关闭。AssumeOwnershipOf 需要自己打开待移动的原始图元。
                        definition.AssumeOwnershipOf(members);
                        var toLocal = Matrix3d.Displacement(Point3d.Origin - candidate.Insertion);
                        foreach (ObjectId id in candidate.Members)
                        {
                            var member = (Entity)tx.GetObject(id, OpenMode.ForWrite);
                            if (member.OwnerId != definition.ObjectId)
                                throw new InvalidOperationException("图元未转入云线块。");
                            member.TransformBy(toLocal);
                        }
                        var cloud = (Polyline)tx.GetObject(candidate.Members[0], OpenMode.ForWrite);
                        CloudRecord.PromoteLegacyOutline(cloud, tx);
                        AppendCloudReference(database, tx, spaceId, definition.ObjectId, candidate.Insertion, referenceLayer);
                        tx.Commit();
                    }
                    upgraded++;
                }
                catch (Exception error) when (error is Autodesk.AutoCAD.Runtime.Exception || error is InvalidOperationException)
                {
                    skipped++;
                    editor.WriteMessage($"\n云线 {candidate.Members[0].Handle} 未能合并。{error.Message}");
                }
            }

            if (upgraded > 0)
                editor.WriteMessage($"\n已自动合并 {upgraded} 组旧版云线。");
            if (skipped > 0)
                editor.WriteMessage($"\n有 {skipped} 组旧版云线未合并，请检查标注关联和图层锁定状态。");
            if (upgraded == 0 && skipped == 0)
                editor.WriteMessage("\n当前图面未找到旧版散件云线。");
        }

        private static bool IsUnavailableForUpgrade(Entity entity, Transaction scan) =>
            entity == null || entity.IsWriteEnabled ||
            ((LayerTableRecord)scan.GetObject(entity.LayerId, OpenMode.ForRead)).IsLocked;

        private static ObjectId[] WriteMark(Database database, Transaction tx, BlockTableRecord definition, Polyline cloud,
            int[] corners, Point3d anchor, CloudSettings settings)
        {
            ObjectId layer = RequireLayer(database, tx, settings.MarkLayer, false);
            using (var mark = new RevisionMark(database, cloud, corners, anchor, settings, ResolveStyle(database, tx, settings)))
            {
                Entity[] entities = mark.Entities;
                var ids = new ObjectId[entities.Length];
                for (int index = 0; index < entities.Length; ++index)
                {
                    Entity part = entities[index];
                    part.LayerId = layer;
                    part.ColorIndex = 256;
                    ids[index] = definition.AppendEntity(part);
                    tx.AddNewlyCreatedDBObject(part, true);
                    CloudRecord.LinkMarkPart(part, cloud.ObjectId, tx);
                }
                return ids;
            }
        }

        private static ObjectId ResolveStyle(Database database, Transaction tx, CloudSettings settings)
        {
            var table = (TextStyleTable)tx.GetObject(database.TextStyleTableId, OpenMode.ForRead);
            return table.Has(settings.Style) ? table[settings.Style] : database.Textstyle;
        }

        private static string ValidateInput(CloudSettings settings) => settings.GetInputError() ??
            ValidateLayerName(settings.CloudLayer, "云线图层") ?? ValidateLayerName(settings.MarkLayer, "引线图层");

        private static string ValidateLayerName(string name, string label)
        {
            try
            {
                SymbolUtilityServices.ValidateSymbolName(name, false);
                return null;
            }
            catch (Autodesk.AutoCAD.Runtime.Exception error)
            {
                return $"{label}名「{name}」无效（{error.ErrorStatus}）。";
            }
        }

        private static string ValidateSettings(Database database, CloudSettings settings)
        {
            string error = ValidateInput(settings);
            if (error != null)
                return error;

            try
            {
                using (var tx = database.TransactionManager.StartOpenCloseTransaction())
                {
                    var table = (LayerTable)tx.GetObject(database.LayerTableId, OpenMode.ForRead);
                    FindLayer(tx, table, settings.CloudLayer, true);
                    if (settings.Mark)
                        FindLayer(tx, table, settings.MarkLayer, false);
                }
            }
            catch (Exception problem) when (problem is InvalidOperationException || problem is Autodesk.AutoCAD.Runtime.Exception)
            {
                return problem.Message;
            }
            return null;
        }

        private static LayerTableRecord FindLayer(Transaction tx, LayerTable table, string name, bool plot)
        {
            if (!table.Has(name))
                return null;

            var existing = (LayerTableRecord)tx.GetObject(table[name], OpenMode.ForRead);
            if (plot && !existing.IsPlottable)
                throw new InvalidOperationException($"图层「{name}」已存在，所选用途需要可打印图层。请换用符合用途的图层名。");
            if (existing.IsDependent || existing.IsLocked || existing.IsOff || existing.IsFrozen)
                throw new InvalidOperationException($"图层「{name}」当前不可用，请检查外部参照、可见和锁定设置。");
            return existing;
        }

        private static ObjectId RequireLayer(Database database, Transaction tx, string name, bool plot)
        {
            var table = (LayerTable)tx.GetObject(database.LayerTableId, OpenMode.ForRead);
            LayerTableRecord existing = FindLayer(tx, table, name, plot);
            if (existing != null)
            {
                if (!plot && existing.IsPlottable)
                {
                    if (!existing.IsWriteEnabled)
                        existing.UpgradeOpen();
                    existing.IsPlottable = false;
                }
                return existing.ObjectId;
            }
            if (!table.IsWriteEnabled)
                table.UpgradeOpen();
            using (var layer = new LayerTableRecord
            {
                Name = name,
                IsPlottable = plot,
                Color = Color.FromColorIndex(ColorMethod.ByAci, 6)
            })
            {
                ObjectId id = table.Add(layer);
                tx.AddNewlyCreatedDBObject(layer, true);
                return id;
            }
        }

        private static void SaveDefaults(Editor editor, CloudSettings settings)
        {
            if (!settings.IsValid)
                return;
            try
            {
                settings.Save();
            }
            catch (Exception error) when (error is UnauthorizedAccessException || error is System.IO.IOException ||
                error is System.Security.SecurityException)
            {
                editor.WriteMessage($"\n无法保存上次设置。{error.Message}");
            }
        }
    }
}
