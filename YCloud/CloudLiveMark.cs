using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;
using Polyline = Autodesk.AutoCAD.DatabaseServices.Polyline;

namespace YCloud
{
    public sealed partial class CloudCommands
    {
        private static PromptStatus PlaceNewMark(Document doc, SettingsForm form, Polyline outline, CloudBoundary boundary,
            Func<PointPreview, PromptStatus> drag, ref CloudSettings settings, ref int[] corners, out Point3d? anchor)
        {
            var initial = settings;
            Point2d[] rectangle = corners.Select(outline.GetPoint2dAt).ToArray();
            bool Rebuild(Polyline target, CloudSettings values, out int[] indices)
            {
                indices = Array.Empty<int>();
                return boundary == null ? CloudGeometry.SetOutline(target, rectangle, values, out indices)
                    : CloudPaths.TrySetOutline(target, values, boundary);
            }
            bool SameOutline(CloudSettings a, CloudSettings b) =>
                a.DrawingScale == b.DrawingScale && a.Calligraphy == b.Calligraphy;
            bool ReadLatest(out CloudSettings values)
            {
                if (!form.TryReadPreviewSettings(out values))
                    return false;
                values.DrawnDate = initial.DrawnDate;
                return true;
            }

            anchor = null;
            using (var outlineGraphics = new PlacementTransients(doc))
            using (var markGraphics = new PlacementTransients(doc))
            {
                Polyline shownOutline = null;
                CloudSettings outlineValues = null;
                int[] shownCorners = Array.Empty<int>();
                Point3d? lastPoint = null;
                ObjectId style = ObjectId.Null;
                string styleName = null;
                bool refreshing = false;
                void Refresh(bool fromPanel)
                {
                    if (!lastPoint.HasValue || refreshing || doc != CadApp.DocumentManager.MdiActiveDocument ||
                        form.IsDisposed || form.Mode != initial.Mode)
                        return;
                    refreshing = true;
                    try
                    {
                        if (!ReadLatest(out var values))
                        {
                            markGraphics.Clear();
                            return;
                        }
                        if (outlineValues == null || !SameOutline(outlineValues, values))
                        {
                            var next = new Polyline();
                            bool handedOff = false;
                            try
                            {
                                next.SetDatabaseDefaults(doc.Database);
                                next.Normal = outline.Normal;
                                next.Elevation = outline.Elevation;
                                if (!Rebuild(next, values, out int[] nextCorners))
                                {
                                    markGraphics.Clear();
                                    return;
                                }
                                if (!outlineGraphics.Clear())
                                    return;
                                handedOff = true;
                                if (!outlineGraphics.Show(next))
                                {
                                    shownOutline = null;
                                    outlineValues = null;
                                    markGraphics.Clear();
                                    return;
                                }
                                shownOutline = next;
                                shownCorners = nextCorners;
                                outlineValues = values;
                            }
                            finally
                            {
                                if (!handedOff) next.Dispose();
                            }
                        }

                        if (!markGraphics.Clear() || !values.Mark || string.IsNullOrWhiteSpace(values.Revision))
                            return;
                        if (styleName != values.Style)
                        {
                            using (var tx = doc.Database.TransactionManager.StartOpenCloseTransaction())
                                style = ResolveStyle(doc.Database, tx, values);
                            styleName = values.Style;
                        }
                        // Show 接管这些图元的生命周期，直到移除临时显示之后才释放。
                        markGraphics.Show(new RevisionMark(doc.Database, shownOutline, shownCorners,
                            lastPoint.Value, values, style).Entities);
                    }
                    catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
                    {
                        StretchDiagnostics.Log("live-mark-preview", e);
                    }
                    finally
                    {
                        try
                        {
                            if (fromPanel && doc == CadApp.DocumentManager.MdiActiveDocument)
                                doc.Editor.UpdateScreen();
                        }
                        catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
                        {
                            StretchDiagnostics.Log("live-mark-screen", e);
                        }
                        finally { refreshing = false; }
                    }
                }

                void Changed(object sender, EventArgs args) => Refresh(fromPanel: true);
                form.PreviewSettingsChanged += Changed;
                try
                {
                    while (true)
                    {
                        var jig = new PointPreview("\n指定版次标注的位置 <取消>", pointChanged: point =>
                        {
                            lastPoint = point;
                            Refresh(fromPanel: false);
                        });
                        PromptStatus status = drag(jig);
                        if (status != PromptStatus.OK)
                            return status;
                        if (!ReadLatest(out var latest))
                        {
                            doc.Editor.WriteMessage("\n请填写有效的比例和字高，再指定放置点。");
                            continue;
                        }
                        string error = ValidateSettings(doc.Database, latest);
                        if (error != null)
                        {
                            doc.Editor.WriteMessage("\n" + error);
                            continue;
                        }
                        if (!SameOutline(initial, latest) && !Rebuild(outline, latest, out corners))
                        {
                            doc.Editor.WriteMessage("\n无法按当前比例生成云线，请增大比例。");
                            continue;
                        }
                        settings = latest;
                        SaveDefaults(doc.Editor, latest);
                        anchor = latest.Mark ? jig.Point : (Point3d?)null;
                        return status;
                    }
                }
                finally { form.PreviewSettingsChanged -= Changed; }
            }
        }
    }

    // 临时图元在光标停在面板上时仍能刷新，且不会写入图纸。
    internal sealed class PlacementTransients : IDisposable
    {
        private readonly Document document;
        private readonly IntegerCollection viewports = new IntegerCollection();
        private readonly List<Entity> displayed = new List<Entity>();

        internal PlacementTransients(Document document) => this.document = document;

        // 接管 parts，即使添加到临时显示失败也负责释放。
        internal bool Show(params Entity[] parts)
        {
            int index = 0;
            try
            {
                var manager = TransientManager.CurrentTransientManager;
                for (; index < parts.Length; index++)
                {
                    Entity entity = parts[index];
                    entity.ColorIndex = 6;
                    if (manager.AddTransient(entity, TransientDrawingMode.DirectTopmost, 128, viewports))
                        displayed.Add(entity);
                    else
                    {
                        Clear();
                        return false;
                    }
                }
                return true;
            }
            finally
            {
                for (; index < parts.Length; index++)
                    parts[index].Dispose();
            }
        }

        internal bool Clear()
        {
            if (displayed.Count == 0)
                return true;
            if (document != CadApp.DocumentManager.MdiActiveDocument)
                return false;
            try
            {
                var manager = TransientManager.CurrentTransientManager;
                for (int i = displayed.Count - 1; i >= 0; i--)
                {
                    Entity entity = displayed[i];
                    if (!manager.EraseTransient(entity, viewports))
                        continue;
                    displayed.RemoveAt(i);
                    entity.Dispose();
                }
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log("live-mark-erase", e);
            }
            return displayed.Count == 0;
        }

        public void Dispose()
        {
            if (!Clear())
                CadApp.Idle += FinishCleanup;
        }

        private void FinishCleanup(object sender, EventArgs args)
        {
            // 切图时可能无法立即擦除。释放前等图形系统解绑，或等该图纸关闭。
            if (!CadApp.DocumentManager.Cast<Document>().Contains(document))
            {
                foreach (var entity in displayed)
                    entity.Dispose();
                displayed.Clear();
            }
            if (Clear())
                CadApp.Idle -= FinishCleanup;
        }
    }
}
