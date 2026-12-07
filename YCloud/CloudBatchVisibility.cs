using System.Collections.Generic;
using System;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.GraphicsInterface;

namespace YCloud
{
    internal sealed class CloudBatchVisibility : DrawableOverrule
    {
        // 普通关层时 CAD 仍可能绘制块内其他层的图元。仅对本插件的块执行整组隐藏。
        internal CloudBatchVisibility() => SetExtensionDictionaryEntryFilter(CloudRecord.BatchReferenceKey);
        private static readonly Dictionary<IntPtr, Dictionary<ObjectId, bool>> hiddenLayers =
            new Dictionary<IntPtr, Dictionary<ObjectId, bool>>();

        public override bool WorldDraw(Drawable drawable, WorldDraw draw)
        {
            if (drawable is BlockReference reference && reference.Database != null && !reference.LayerId.IsNull)
            {
                var db = reference.Database;
                try
                {
                    using (var tx = db.TransactionManager.StartOpenCloseTransaction())
                    {
                        var layer = (LayerTableRecord)tx.GetObject(reference.LayerId, OpenMode.ForRead);
                        bool hidden = layer.IsOff || layer.IsFrozen;
                        lock (hiddenLayers)
                        {
                            if (!hiddenLayers.TryGetValue(db.UnmanagedObject, out var layers))
                                hiddenLayers[db.UnmanagedObject] = layers = new Dictionary<ObjectId, bool>();
                            layers[layer.ObjectId] = hidden;
                        }
                        if (hidden)
                            return true;
                    }
                }
                catch (Autodesk.AutoCAD.Runtime.Exception)
                {
                    // 在复制预览或图纸关闭期间图层可能不可读，此时采用 CAD 原生绘制。
                }
            }
            return base.WorldDraw(drawable, draw);
        }

        internal static bool VisibilityChanged(LayerTableRecord layer)
        {
            bool hidden = layer.IsOff || layer.IsFrozen;
            lock (hiddenLayers)
            {
                if (!hiddenLayers.TryGetValue(layer.Database.UnmanagedObject, out var layers) ||
                    !layers.TryGetValue(layer.ObjectId, out bool previous) || previous == hidden)
                    return false;
                layers[layer.ObjectId] = hidden;
                return true;
            }
        }

        internal static void Forget(Database database)
        {
            lock (hiddenLayers)
                hiddenLayers.Remove(database.UnmanagedObject);
        }
    }
}
