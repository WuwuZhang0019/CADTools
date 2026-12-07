using System;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        [CommandMethod(CloudGripOverrule.EditCommandName,
            CommandFlags.Modal | CommandFlags.UsePickSet | CommandFlags.NoHistory)]
        public void DragCloudGrip()
        {
            var document = CadApp.DocumentManager.MdiActiveDocument;
            GripEditRequest request = CloudGripOverrule.TakeRequest(document);
            if (request == null || !request.Reference.IsValid || request.Reference.IsErased)
                return;

            Editor editor = document.Editor;
            Database database = document.Database;
            ObjectId[] selected = null;
            try
            {
                CloudGripShape shape;
                Polyline preview;
                ObjectId definitionId;
                ObjectId style = ObjectId.Null;
                using (var read = database.TransactionManager.StartOpenCloseTransaction())
                {
                    var reference = (BlockReference)read.GetObject(request.Reference, OpenMode.ForRead);
                    shape = CloudGripShape.Read(reference, read, out Polyline outline);
                    if (shape == null || (request.Index == RectangleGripFrame.RevisionGrip && !shape.RevisionAnchor.HasValue))
                        return;

                    shape.Record.ReadCurrentSettings(outline, read);
                    definitionId = reference.BlockTableRecord;
                    if (shape.RevisionAnchor.HasValue)
                        style = ResolveStyle(database, read, shape.Record.Settings);
                    preview = CloudGeometry.CopyOutline(outline);
                }

                using (preview)
                {
                    PromptSelectionResult selection = editor.SelectImplied();
                    selected = selection.Status == PromptStatus.OK
                        ? selection.Value.GetObjectIds()
                        : new[] { request.Reference };
                    editor.SetImpliedSelection(Array.Empty<ObjectId>());
                    preview.ColorIndex = 6;
                    Matrix3d worldToBlock = shape.BlockToWorld.Inverse();
                    Point3d originalGrip = shape.WorldGrip(request.Index);
                    bool moveAll = request.Index == RectangleGripFrame.CenterGrip;
                    string prompt = moveAll
                        ? "\n指定整组云线的新位置 <取消>"
                        : request.Index == RectangleGripFrame.RevisionGrip
                            ? "\n指定版次标注的新位置 <取消>"
                            : "\n指定轮廓夹点的新位置 <取消>";

                    var jig = new PointPreview(prompt, (view, point) =>
                    {
                        Point3d blockPoint = point.TransformBy(worldToBlock);
                        if (!UpdateGripPreview(preview, shape, request.Index, blockPoint,
                            out int[] previewCorners, out _, out Point3d? anchor))
                            return;

                        Matrix3d toWorld = moveAll
                            ? Matrix3d.Displacement(point - originalGrip) * shape.BlockToWorld
                            : shape.BlockToWorld;
                        if (!view.PushModelTransform(toWorld))
                            return;
                        try
                        {
                            view.Draw(preview);
                            if (anchor.HasValue)
                            {
                                using (var mark = new RevisionMark(database, preview, previewCorners, anchor.Value,
                                    shape.Record.Settings, style))
                                {
                                    foreach (Entity part in mark.Entities)
                                    {
                                        part.ColorIndex = 6;
                                        view.Draw(part);
                                    }
                                }
                            }
                        }
                        finally
                        {
                            view.PopModelTransform();
                        }
                    });

                    if (editor.Drag(jig).Status != PromptStatus.OK || jig.Point.IsEqualTo(originalGrip))
                        return;
                    if (!UpdateGripPreview(preview, shape, request.Index, jig.Point.TransformBy(worldToBlock),
                        out int[] corners, out CloudBoundary boundary, out Point3d? finalAnchor))
                    {
                        editor.WriteMessage("\n无法按此尺寸生成云线，请调整夹点位置。");
                        return;
                    }

                    using (var tx = database.TransactionManager.StartTransaction())
                    {
                        var reference = (BlockReference)tx.GetObject(request.Reference, OpenMode.ForWrite);
                        if (reference.BlockTableRecord != definitionId)
                            return;

                        if (moveAll)
                            reference.TransformBy(Matrix3d.Displacement(jig.Point - originalGrip));
                        else
                        {
                            // 只替换当前参照的块定义，保持已经复制的云线独立。
                            var pair = CloudLayerPair.Ensure(database, tx, shape.Record.Settings);
                            reference.LayerId = pair.Cloud;
                            reference.BlockTableRecord = WriteDefinition(database, tx, preview, corners,
                                shape.Record.Settings, pair, finalAnchor, boundary);
                            CloudAttributes.Write(reference, shape.Record.Settings, tx);
                        }
                        tx.Commit();
                    }
                }
            }
            catch (System.Exception error) when (error is Autodesk.AutoCAD.Runtime.Exception || error is InvalidOperationException)
            {
                editor.WriteMessage($"\n云线夹点编辑未完成。{error.Message}");
            }
            finally
            {
                if (selected != null)
                    editor.SetImpliedSelection(selected.Where(id => id.IsValid && !id.IsErased).ToArray());
            }
        }

        private static bool UpdateGripPreview(Polyline outline, CloudGripShape shape, int index, Point3d blockPoint,
            out int[] corners, out CloudBoundary boundary, out Point3d? anchor)
        {
            corners = shape.Record.Corners;
            boundary = shape.Record.Boundary;
            anchor = shape.RevisionAnchor;
            if (index == RectangleGripFrame.CenterGrip)
                return true;
            if (index == RectangleGripFrame.RevisionGrip)
            {
                anchor = shape.MoveRevision(blockPoint);
                return true;
            }
            Point2d target = shape.InOutlinePlane(blockPoint);
            if (boundary != null)
            {
                boundary = shape.ResizeBoundary(index, target);
                return boundary != null && CloudPaths.TrySetOutline(outline, shape.Record.Settings, boundary);
            }

            Point2d[] rectangle = shape.Frame.Resize(index, target);
            return CloudGeometry.SetOutline(outline, rectangle, shape.Record.Settings, out corners);
        }
    }
}
