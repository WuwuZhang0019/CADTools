using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;
using CadException = Autodesk.AutoCAD.Runtime.Exception;

namespace YCloud
{
    internal sealed class CloudPropertyEvents : IDisposable
    {
        private readonly Document document;
        private readonly Database database;
        private readonly Dictionary<ObjectId, HashSet<string>> pending = new Dictionary<ObjectId, HashSet<string>>();
        private readonly HashSet<ObjectId> refreshSelection = new HashSet<ObjectId>();
        private bool inspectSelection = true;
        private bool redrawLayers;
        private bool busy;
        private bool undoing;

        internal CloudPropertyEvents(Document document)
        {
            this.document = document;
            database = document.Database;
            database.ObjectModified += OnModified;
            document.ImpliedSelectionChanged += OnSelected;
            document.CommandWillStart += OnCommandStart;
            document.CommandEnded += OnCommandEnd;
            document.CommandCancelled += OnCommandEnd;
            document.CommandFailed += OnCommandEnd;
            CadApp.DocumentManager.DocumentLockModeWillChange += OnUnlock;
            CadApp.Idle += OnIdle;
        }

        public void Dispose()
        {
            CadApp.Idle -= OnIdle;
            CadApp.DocumentManager.DocumentLockModeWillChange -= OnUnlock;
            document.CommandFailed -= OnCommandEnd;
            document.CommandCancelled -= OnCommandEnd;
            document.CommandEnded -= OnCommandEnd;
            document.CommandWillStart -= OnCommandStart;
            document.ImpliedSelectionChanged -= OnSelected;
            database.ObjectModified -= OnModified;
            CloudBatchVisibility.Forget(database);
        }

        private void OnModified(object sender, ObjectEventArgs e)
        {
            if (e.DBObject is LayerTableRecord layer && !layer.IsErased)
            {
                if (CloudBatchVisibility.VisibilityChanged(layer))
                    redrawLayers = true;
                return;
            }
            if (busy || undoing || !(e.DBObject is AttributeReference field) || field.IsNewObject ||
                field.IsErased || field.IsUndoing || field.IsCancelling || !CloudPropertyValues.IsCloudTag(field.Tag))
                return;
            // 正处于原生对象的写通知，只记下修改的字段。其余属性仍以块内实际设置为准。
            if (!pending.TryGetValue(field.OwnerId, out var tags))
                pending.Add(field.OwnerId, tags = new HashSet<string>());
            tags.Add(field.Tag);
        }

        private void OnSelected(object sender, EventArgs e)
        {
            if (!busy && !undoing)
                inspectSelection = true;
        }

        private static bool IsUndo(string name) =>
            name == "U" || name == "UNDO" || name == "REDO" || name == "MREDO" || name == "OOPS";

        private void OnCommandStart(object sender, CommandEventArgs e)
        {
            Flush();
            if (IsUndo(e.GlobalCommandName))
                undoing = true;
        }

        private void OnCommandEnd(object sender, CommandEventArgs e)
        {
            if (IsUndo(e.GlobalCommandName))
            {
                undoing = false;
                return;
            }
            Flush();
        }

        private void OnUnlock(object sender, DocumentLockModeWillChangeEventArgs e)
        {
            // OPM 可以在无命令状态编辑。在它释放写锁前重建，进入本次属性编辑的撤销记录。
            if (e.Document == document && e.MyNewMode == DocumentLockMode.NotLocked &&
                e.MyCurrentMode != DocumentLockMode.Read)
                Flush();
        }

        private void OnIdle(object sender, EventArgs e)
        {
            if (busy || undoing || (!redrawLayers && !inspectSelection && refreshSelection.Count == 0 && pending.Count == 0) ||
                document != CadApp.DocumentManager.MdiActiveDocument || !document.Editor.IsQuiescent)
                return;
            try
            {
                if (redrawLayers)
                {
                    redrawLayers = false;
                    document.Editor.Regen();
                }
                if (inspectSelection)
                {
                    inspectSelection = false;
                    InspectSelectedClouds();
                }
                if (pending.Count != 0)
                {
                    using (document.LockDocument())
                        Flush();
                }
                if (refreshSelection.Count != 0)
                {
                    PromptSelectionResult selected = document.Editor.SelectImplied();
                    ObjectId[] ids = selected.Status == PromptStatus.OK
                        ? selected.Value.GetObjectIds() : Array.Empty<ObjectId>();
                    bool affected = ids.Any(refreshSelection.Contains);
                    refreshSelection.Clear();
                    if (affected)
                    {
                        busy = true;
                        document.Editor.SetImpliedSelection(Array.Empty<ObjectId>());
                        document.Editor.SetImpliedSelection(ids);
                    }
                }
            }
            catch (System.Exception error) when (error is CadException || error is InvalidOperationException || error is ArgumentException)
            {
                if (!(error is CadException cad) || !TemporarilyBusy(cad))
                    document.Editor.WriteMessage($"\n云线特性未能刷新。{error.Message}");
            }
            finally { busy = false; }
        }

        private void InspectSelectedClouds()
        {
            PromptSelectionResult selected = document.Editor.SelectImplied();
            if (selected.Status != PromptStatus.OK)
                return;
            using (var tx = database.TransactionManager.StartOpenCloseTransaction())
            {
                foreach (ObjectId id in selected.Value.GetObjectIds())
                {
                    if (!id.IsValid || id.IsErased || id.ObjectClass.DxfName != "INSERT" || pending.ContainsKey(id))
                        continue;
                    var reference = (BlockReference)tx.GetObject(id, OpenMode.ForRead);
                    if (((LayerTableRecord)tx.GetObject(reference.LayerId, OpenMode.ForRead)).IsLocked)
                        continue;
                    var record = CloudRecord.ReadSelection(reference, tx, out Polyline cloud);
                    if (record != null && CloudAttributes.NeedsRefresh(reference, record.ReadCurrentSettings(cloud, tx), tx))
                        pending.Add(id, new HashSet<string>());
                }
            }
        }

        private void Synchronize(ObjectId id, ISet<string> tags)
        {
            if (!id.IsValid || id.IsErased)
                return;
            using (var tx = database.TransactionManager.StartTransaction())
            {
                bool refresh = tx.GetObject(id, OpenMode.ForRead) is BlockReference reference &&
                    CloudAttributes.Synchronize(reference, tags, tx);
                tx.Commit();
                if (refresh)
                    refreshSelection.Add(id);
            }
        }

        private void Flush()
        {
            if (busy || undoing || pending.Count == 0)
                return;
            busy = true;
            try
            {
                foreach (var entry in pending.ToArray())
                {
                    try
                    {
                        try
                        {
                            Synchronize(entry.Key, entry.Value);
                        }
                        catch (System.Exception error) when (entry.Value.Count != 0 &&
                            (error is ArgumentException || error is InvalidOperationException ||
                             (error is CadException cad && !TemporarilyBusy(cad))))
                        {
                            document.Editor.WriteMessage($"\n云线特性未能应用。{error.Message}");
                            // 在同一写锁内恢复原值，失败的修改不会留在属性栏中。
                            entry.Value.Clear();
                            Synchronize(entry.Key, entry.Value);
                        }
                    }
                    catch (CadException error) when (TemporarilyBusy(error))
                    {
                        continue; // 保留用户的修改，等原生属性编辑器释放对象。
                    }
                    catch (System.Exception error) when (error is CadException || error is InvalidOperationException || error is ArgumentException)
                    {
                        document.Editor.WriteMessage($"\n云线特性未能刷新。{error.Message}");
                    }
                    pending.Remove(entry.Key);
                }
            }
            finally { busy = false; }
        }

        private static bool TemporarilyBusy(CadException error) =>
            error.ErrorStatus == ErrorStatus.LockViolation || error.ErrorStatus == ErrorStatus.WasOpenForWrite ||
            error.ErrorStatus == ErrorStatus.WasNotifying || error.ErrorStatus == ErrorStatus.WasOpenForRead;
    }
}
