using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.EditorInput;
using Autodesk.AutoCAD.Runtime;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    public sealed class CloudIntegration : IExtensionApplication
    {
        private static readonly EraseCloudWithMark EraseRule = new EraseCloudWithMark();
        private static readonly CloudGripOverrule GripRule = new CloudGripOverrule();
        private static readonly CloudBatchVisibility BatchVisibility = new CloudBatchVisibility();
        private static Document pendingDocument;
        private static ObjectId pendingCloud;
        private readonly Dictionary<Document, CloudPropertyEvents> propertyEditors = new Dictionary<Document, CloudPropertyEvents>();

        public void Initialize()
        {
            Overrule.AddOverrule(RXObject.GetClass(typeof(Polyline)), EraseRule, false);
            Overrule.AddOverrule(RXObject.GetClass(typeof(BlockReference)), GripRule, false);
            CloudStretchOverrule.Register();
            Overrule.AddOverrule(RXObject.GetClass(typeof(BlockReference)), BatchVisibility, false);
            Overrule.Overruling = true;
            foreach (Document document in CadApp.DocumentManager)
                propertyEditors.Add(document, new CloudPropertyEvents(document));
            CadApp.DocumentManager.DocumentCreated += OnCreated;
            CadApp.DocumentManager.DocumentToBeDestroyed += OnClosing;
            CadApp.BeginDoubleClick += OnDoubleClick;
            CadApp.DocumentManager.DocumentLockModeChanged += OnLockModeChanged;
            CadApp.Idle += OnIdle;
        }

        public void Terminate()
        {
            CadApp.DocumentManager.DocumentCreated -= OnCreated;
            CadApp.DocumentManager.DocumentToBeDestroyed -= OnClosing;
            foreach (var monitor in propertyEditors.Values)
                monitor.Dispose();
            propertyEditors.Clear();
            CadApp.Idle -= OnIdle;
            CadApp.DocumentManager.DocumentLockModeChanged -= OnLockModeChanged;
            CadApp.BeginDoubleClick -= OnDoubleClick;
            CloudStretchOverrule.Unregister();
            Overrule.RemoveOverrule(RXObject.GetClass(typeof(BlockReference)), BatchVisibility);
            Overrule.RemoveOverrule(RXObject.GetClass(typeof(BlockReference)), GripRule);
            Overrule.RemoveOverrule(RXObject.GetClass(typeof(Polyline)), EraseRule);
        }

        private void OnCreated(object sender, DocumentCollectionEventArgs e) =>
            propertyEditors.Add(e.Document, new CloudPropertyEvents(e.Document));

        private void OnClosing(object sender, DocumentCollectionEventArgs e)
        {
            if (propertyEditors.TryGetValue(e.Document, out var monitor))
            {
                monitor.Dispose();
                propertyEditors.Remove(e.Document);
            }
        }

        private static void OnDoubleClick(object sender, BeginDoubleClickEventArgs args)
        {
            pendingDocument = null;
            pendingCloud = ObjectId.Null;
            Document document = CadApp.DocumentManager.MdiActiveDocument;
            if (document == null || !document.Editor.IsQuiescent)
                return;

            try
            {
                var options = new PromptNestedEntityOptions(string.Empty)
                {
                    UseNonInteractivePickPoint = true,
                    NonInteractivePickPoint = args.Location
                };
                PromptNestedEntityResult hit = document.Editor.GetNestedEntity(options);
                if (hit.Status != PromptStatus.OK)
                    return;
                ObjectId[] containers = hit.GetContainers();
                if (containers?.Length > 1)
                    return;
                ObjectId target = containers?.Length == 1 ? containers[0] : hit.ObjectId;
                using (var tx = document.Database.TransactionManager.StartOpenCloseTransaction())
                {
                    var entity = tx.GetObject(target, OpenMode.ForRead) as Entity;
                    if (CloudRecord.ReadSelection(entity, tx, out _) == null)
                        return;
                }
                pendingDocument = document;
                pendingCloud = target;
            }
            catch (Autodesk.AutoCAD.Runtime.Exception)
            {
                // 拾取失败时交给 CAD 的常规双击处理。
            }
        }

        private static void OnLockModeChanged(object sender, DocumentLockModeChangedEventArgs args)
        {
            if (pendingDocument == null || args.Document != pendingDocument)
                return;
            string command = args.GlobalCommandName?.TrimStart('_', '.', '-').ToUpperInvariant();
            if (command != "PEDIT" && command != "PROPERTIES" && command != "QUICKPROPERTIES" &&
                command != "BEDIT" && command != "REFEDIT" && command != "EATTEDIT" && command != "ATTEDIT")
                return;
            args.Veto();
        }

        private static async void OnIdle(object sender, EventArgs args)
        {
            Document document = pendingDocument;
            ObjectId cloud = pendingCloud;
            if (document != null && document == CadApp.DocumentManager.MdiActiveDocument && !document.Editor.IsQuiescent)
                return;
            pendingDocument = null;
            pendingCloud = ObjectId.Null;
            if (document == null || document != CadApp.DocumentManager.MdiActiveDocument || !cloud.IsValid || cloud.IsErased)
                return;

            // 需要拾点时仍在 CAD 命令上下文中，双击直接进入编辑面板。
            try
            {
                await CadApp.DocumentManager.ExecuteInCommandContextAsync(_ =>
                {
                    if (document == CadApp.DocumentManager.MdiActiveDocument && cloud.IsValid && !cloud.IsErased)
                        CloudCommands.EditCloud(document, cloud);
                    return Task.CompletedTask;
                }, null);
            }
            catch (System.Exception error)
            {
                document.Editor.WriteMessage($"\n云线编辑未完成。{error.Message}");
            }
        }

        private sealed class EraseCloudWithMark : ObjectOverrule
        {
            internal EraseCloudWithMark() => SetExtensionDictionaryEntryFilter(CloudRecord.Key);

            public override void Erase(DBObject cloud, bool erasing)
            {
                if (!erasing || cloud.IsUndoing || cloud.Database == null)
                {
                    base.Erase(cloud, erasing);
                    return;
                }

                using (var tx = cloud.Database.TransactionManager.StartOpenCloseTransaction())
                {
                    CloudRecord record = CloudRecord.Read(cloud, tx);
                    if (record != null)
                    {
                        var parts = record.MarkParts
                            .Select(id => CloudRecord.OwnedPart(id, cloud, tx, OpenMode.ForWrite)).ToArray();
                        foreach (Entity part in parts)
                            part?.Erase();
                    }
                    base.Erase(cloud, erasing);
                    tx.Commit();
                }
            }
        }
    }
}
