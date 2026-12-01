using System;
using System.Linq;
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
        private static Document pendingDocument;
        private static ObjectId pendingCloud;
        private static Document editDocument;
        private static ObjectId editCloud;

        public void Initialize()
        {
            Overrule.AddOverrule(RXObject.GetClass(typeof(Polyline)), EraseRule, false);
            Overrule.AddOverrule(RXObject.GetClass(typeof(BlockReference)), GripRule, false);
            CloudStretchOverrule.Register();
            Overrule.Overruling = true;
            CadApp.BeginDoubleClick += OnDoubleClick;
            CadApp.DocumentManager.DocumentLockModeChanged += OnLockModeChanged;
            CadApp.Idle += OnIdle;
        }

        public void Terminate()
        {
            CadApp.Idle -= OnIdle;
            CadApp.DocumentManager.DocumentLockModeChanged -= OnLockModeChanged;
            CadApp.BeginDoubleClick -= OnDoubleClick;
            CloudStretchOverrule.Unregister();
            Overrule.RemoveOverrule(RXObject.GetClass(typeof(BlockReference)), GripRule);
            Overrule.RemoveOverrule(RXObject.GetClass(typeof(Polyline)), EraseRule);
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
                command != "BEDIT" && command != "REFEDIT")
                return;
            args.Veto();
        }

        private static void OnIdle(object sender, EventArgs args)
        {
            Document document = pendingDocument;
            ObjectId cloud = pendingCloud;
            pendingDocument = null;
            pendingCloud = ObjectId.Null;
            if (document == null || document != CadApp.DocumentManager.MdiActiveDocument ||
                !document.Editor.IsQuiescent || cloud.IsErased)
                return;

            editDocument = document;
            editCloud = cloud;
            document.SendStringToExecute("YCLOUDEDIT ", false, false, false);
        }

        internal static ObjectId TakeEditTarget(Document doc)
        {
            ObjectId selection = doc == editDocument ? editCloud : ObjectId.Null;
            editDocument = null;
            editCloud = ObjectId.Null;
            return selection.IsNull || selection.IsErased ? ObjectId.Null : selection;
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
