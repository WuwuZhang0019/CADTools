using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using static YCloud.CloudPropertyValues;

namespace YCloud
{
    // 可编辑的隐藏块属性由 AutoCAD 显示在 Ctrl+1 中，图面仍只绘制云线与版次标注。
    internal static class CloudAttributes
    {
        private static Dictionary<string, AttributeReference> Read(BlockReference reference, Transaction tx)
        {
            var result = new Dictionary<string, AttributeReference>();
            foreach (ObjectId id in reference.AttributeCollection)
            {
                if (!id.IsErased && tx.GetObject(id, OpenMode.ForRead) is AttributeReference attribute &&
                    IsCloudTag(attribute.Tag))
                    result[attribute.Tag] = attribute;
            }
            return result;
        }

        internal static bool NeedsRefresh(BlockReference reference, CloudSettings settings, Transaction tx)
        {
            var attributes = Read(reference, tx);
            foreach (string tag in Tags)
                if (!attributes.TryGetValue(tag, out var attribute) || attribute.TextString != Value(settings, tag))
                    return true;
            return false;
        }

        internal static void Write(BlockReference reference, CloudSettings settings, Transaction tx)
        {
            CloudRecord.MarkBatchReference(reference, tx);
            var block = (BlockTableRecord)tx.GetObject(reference.BlockTableRecord, OpenMode.ForRead);
            var definitions = new Dictionary<string, AttributeDefinition>();
            foreach (ObjectId id in block)
                if (!id.IsErased && id.ObjectClass.DxfName == "ATTDEF" &&
                    tx.GetObject(id, OpenMode.ForRead) is AttributeDefinition def && IsCloudTag(def.Tag))
                    definitions[def.Tag] = def;

            var attributes = Read(reference, tx);
            foreach (string tag in Tags)
            {
                string value = Value(settings, tag);
                if (!definitions.TryGetValue(tag, out var definition))
                {
                    tx.GetObject(block.ObjectId, OpenMode.ForWrite);
                    ObjectId definitionId;
                    using (var added = new AttributeDefinition())
                    {
                        added.SetDatabaseDefaults(reference.Database);
                        added.LayerId = reference.LayerId;
                        added.Position = Point3d.Origin;
                        added.Height = 1;
                        added.Tag = tag;
                        added.Prompt = tag;
                        added.TextString = value;
                        added.Invisible = true;
                        added.Preset = true;
                        added.LockPositionInBlock = true;
                        definitionId = block.AppendEntity(added);
                        tx.AddNewlyCreatedDBObject(added, true);
                    }
                    definition = (AttributeDefinition)tx.GetObject(definitionId, OpenMode.ForRead);
                }
                if (attributes.TryGetValue(tag, out var attribute))
                {
                    if (attribute.TextString != value)
                    {
                        tx.GetObject(attribute.ObjectId, OpenMode.ForWrite);
                        attribute.TextString = value;
                    }
                    if (attribute.LayerId != reference.LayerId)
                    {
                        tx.GetObject(attribute.ObjectId, OpenMode.ForWrite);
                        attribute.LayerId = reference.LayerId;
                    }
                }
                else
                {
                    tx.GetObject(reference.ObjectId, OpenMode.ForWrite);
                    using (var added = new AttributeReference())
                    {
                        added.SetAttributeFromBlock(definition, reference.BlockTransform);
                        added.LayerId = reference.LayerId;
                        added.TextString = value;
                        reference.AttributeCollection.AppendAttribute(added);
                        tx.AddNewlyCreatedDBObject(added, true);
                    }
                }
            }
        }

        internal static bool Synchronize(BlockReference reference, ISet<string> edited, Transaction tx)
        {
            var record = CloudRecord.ReadSelection(reference, tx, out Polyline outline);
            if (record == null)
                return false;
            CloudSettings current = record.ReadCurrentSettings(outline, tx);
            bool moved = RebindMovedReference(reference, outline, record, current, tx);
            CloudSettings settings = current.Copy();
            bool changed = false;
            foreach (var field in Read(reference, tx))
            {
                if (!edited.Contains(field.Key) || Value(current, field.Key) == field.Value.TextString)
                    continue;
                SetValue(settings, field.Key, field.Value.TextString);
                changed = true;
            }
            if (!changed)
            {
                if (!moved && !NeedsRefresh(reference, current, tx))
                    return false;
                Write(reference, current, tx);
                return true;
            }
            var db = reference.Database;
            string error = CloudCommands.ValidateSettings(db, settings);
            if (error != null)
                throw new ArgumentException(error);
            if (settings.Style != current.Style)
            {
                var styles = (TextStyleTable)tx.GetObject(db.TextStyleTableId, OpenMode.ForRead);
                if (!styles.Has(settings.Style) || tx.GetObject(styles[settings.Style], OpenMode.ForRead)
                    is not TextStyleTableRecord style || style.IsShapeFile || style.IsDependent)
                    throw new ArgumentException("文字样式须填写当前图中可用的样式名。");
            }
            bool refreshPalette = NeedsRefresh(reference, settings, tx);
            if (moved) record = CloudRecord.ReadSelection(reference, tx, out outline);
            CloudCommands.ApplySettings(reference, outline, record, settings, tx,
                (cloud, _) => DefaultAnchor(cloud, settings));
            return refreshPalette || moved;
        }

        private static bool RebindMovedReference(BlockReference reference, Polyline outline, CloudRecord record,
            CloudSettings settings, Transaction tx)
        {
            if (reference.LayerId == outline.LayerId || reference.Layer == "0") return false;
            var oldLayer = (LayerTableRecord)tx.GetObject(outline.LayerId, OpenMode.ForRead);
            var oldBatch = CloudLayerBatch.Read(oldLayer, tx);
            if (oldBatch == null || oldBatch.Cloud != oldLayer.ObjectId || oldBatch.Overall == reference.LayerId ||
                CloudRecord.ReadValues(reference, CloudRecord.BatchReferenceKey, tx) == null) return false;
            var target = (LayerTableRecord)tx.GetObject(reference.LayerId, OpenMode.ForRead);
            if (target.IsDependent || target.IsLocked) return false;
            var batch = CloudLayerBatch.Read(target, tx);
            if (batch == null)
            {
                if (oldBatch.Overall != oldBatch.Cloud && target.IsPlottable)
                {
                    settings.CloudLayer = oldBatch.Names.RequestedCloud;
                    settings.MarkLayer = oldBatch.Names.RequestedMark;
                    settings.OverallLayer = target.Name;
                }
                else
                {
                    settings.CloudLayer = target.IsPlottable ? target.Name : oldBatch.Names.RequestedCloud;
                    settings.MarkLayer = target.IsPlottable ? oldBatch.Names.RequestedMark : target.Name;
                    settings.OverallLayer = oldBatch.Overall == oldBatch.Cloud ? settings.CloudLayer : oldBatch.Names.RequestedOverall;
                }
                batch = CloudLayerBatch.Ensure(reference.Database, tx, settings, target.ObjectId);
            }
            settings.CloudLayer = batch.Names.Cloud;
            settings.MarkLayer = batch.Names.Mark;
            settings.OverallLayer = batch.Names.Overall;
            // 原生 COPY 可以共享定义。只复制这一个参照的图元，并保留日期、已有拉伸位置及 Xrecord 引用。
            var source = (BlockTableRecord)tx.GetObject(reference.BlockTableRecord, OpenMode.ForRead);
            using (var copy = CloudRecord.CreateDefinition(reference.Database, tx))
            using (var members = new ObjectIdCollection(source.Cast<ObjectId>().ToArray()))
            using (var map = new IdMapping())
            {
                copy.Origin = source.Origin;
                copy.Units = source.Units;
                reference.Database.DeepCloneObjects(members, copy.ObjectId, map, false);
                var copyOutline = (Polyline)tx.GetObject(map[outline.ObjectId].Value, OpenMode.ForWrite);
                copyOutline.LayerId = batch.Cloud;
                if (record.MarkParts.Length == 0)
                    CloudRecord.WritePendingMarkLayer(copyOutline, settings.MarkLayer, tx);
                foreach (ObjectId id in record.MarkParts)
                    if (CloudRecord.OwnedPart(id, outline, tx, OpenMode.ForRead) != null)
                        ((Entity)tx.GetObject(map[id].Value, OpenMode.ForWrite)).LayerId = batch.Mark;
                foreach (ObjectId id in copy)
                    if (id.ObjectClass.DxfName == "ATTDEF")
                        ((Entity)tx.GetObject(id, OpenMode.ForWrite)).LayerId = batch.Overall;
                tx.GetObject(reference.ObjectId, OpenMode.ForWrite);
                reference.BlockTableRecord = copy.ObjectId;
                reference.LayerId = batch.Overall;
                reference.RecordGraphicsModified(true);
            }
            return true;
        }

        private static Point3d DefaultAnchor(Polyline cloud, CloudSettings settings)
        {
            // 特性面板开启版次时无需交互拾点，在云线平面右上方放置标注。
            Point2d corner = cloud.GetPoint2dAt(0);
            for (int i = 1; i < cloud.NumberOfVertices; i++)
            {
                Point2d vertex = cloud.GetPoint2dAt(i);
                corner = new Point2d(Math.Max(corner.X, vertex.X), Math.Max(corner.Y, vertex.Y));
            }
            double height = settings.Height * settings.DrawingScale;
            return new Point3d(corner.X + 2 * height, corner.Y + 3 * height, cloud.Elevation)
                .TransformBy(Matrix3d.PlaneToWorld(cloud.Normal));
        }
    }
}
