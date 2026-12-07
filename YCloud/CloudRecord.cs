using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;

namespace YCloud
{
    internal sealed class CloudRecord
    {
        internal const string Key = CloudNames.RecordPrefix + "RECTANGLE_V1";
        private const string BlockOutlineKey = CloudNames.RecordPrefix + "BLOCK_RECTANGLE_V1";
        private const string BlockPathKey = CloudNames.RecordPrefix + "BLOCK_PATH_V1";
        private const string ParentKey = CloudNames.RecordPrefix + "MARK_PARENT_V1";
        private const string PendingMarkLayerKey = CloudNames.RecordPrefix + "MARK_LAYER_V1";
        private const string RevisionSecondLineKey = CloudNames.RecordPrefix + "REVISION_SECOND_LINE";
        private const string DrawnDateKey = CloudNames.RecordPrefix + "DRAWN_DATE";
        internal const string BatchReferenceKey = CloudNames.RecordPrefix + "BATCH_REFERENCE";
        internal CloudSettings Settings { get; }
        internal int[] Corners { get; }
        internal ObjectId[] MarkParts { get; }
        internal CloudBoundary Boundary { get; }
        private string referenceCloudLayer;

        internal CloudRecord(CloudSettings settings, int[] corners, ObjectId[] markParts, CloudBoundary boundary = null)
        {
            Settings = settings;
            Corners = corners;
            MarkParts = markParts;
            Boundary = boundary;
        }

        internal static BlockTableRecord CreateDefinition(Database database, Transaction tx)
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

        // 在 CAD 分派夹点回调前筛选，保留动态块自身的可见性和查找夹点。
        internal static bool HandlesGrips(Autodesk.AutoCAD.Runtime.RXObject subject)
        {
            try
            {
                if (!(subject is BlockReference block) || block.BlockTableRecord.IsNull || block.IsDynamicBlock)
                    return false;
                using (var tx = block.BlockTableRecord.Database.TransactionManager.StartOpenCloseTransaction())
                    return ReadSelection(block, tx, out _, readReferenceLayer: false) != null;
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                return false;
            }
        }

        internal static CloudRecord ReadSelection(Entity selected, Transaction tx, out Polyline outline,
            bool readReferenceLayer = true)
        {
            outline = selected as Polyline;
            if (outline != null)
                return ReadLooseOutline(outline, tx);

            if (!(selected is BlockReference reference))
                return null;

            var definition = (BlockTableRecord)tx.GetObject(reference.BlockTableRecord, OpenMode.ForRead);
            if (!definition.IsAnonymous || definition.IsDynamicBlock)
                return null;

            foreach (ObjectId id in definition)
            {
                if (id.IsErased || id.ObjectClass.DxfName != "LWPOLYLINE")
                    continue;
                var candidate = (Polyline)tx.GetObject(id, OpenMode.ForRead);
                CloudRecord record = Read(candidate, tx, BlockPathKey) ?? Read(candidate, tx, BlockOutlineKey);
                if (record != null)
                {
                    outline = candidate;
                    // 旧版有整体层和 0 层轮廓；新块的参照及轮廓都在实际批次层上。
                    if (readReferenceLayer && !reference.LayerId.IsNull && reference.LayerId.IsValid)
                    {
                        var batch = (LayerTableRecord)tx.GetObject(reference.LayerId, OpenMode.ForRead);
                        bool oldContainer = batch.Name == "0" ||
                            string.Equals(batch.Name, CloudSettings.ReferenceLayer, StringComparison.OrdinalIgnoreCase);
                        record.referenceCloudLayer = candidate.Layer == "0" || !oldContainer ? batch.Name : candidate.Layer;
                    }
                    return record;
                }
            }
            return null;
        }

        internal static CloudRecord ReadLooseOutline(Polyline outline, Transaction tx) =>
            Read(outline, tx, BlockOutlineKey) ?? Read(outline, tx);

        internal static CloudRecord Read(DBObject cloud, Transaction tx, string key = Key)
        {
            TypedValue[] data = ReadValues(cloud, key, tx);
            if (data == null || data.Length < 8 ||
                !(data[0].Value is double minimum) || !(data[1].Value is double maximum) ||
                !(data[2].Value is double height) || !(data[3].Value is double scale) ||
                !(data[4].Value is short calligraphy) || !(data[5].Value is short mark) ||
                !(data[6].Value is string revision) || !(data[7].Value is string style))
                return null;

            TypedValue[] date = ReadValues(cloud, DrawnDateKey, tx);
            var settings = new CloudSettings
            {
                Minimum = minimum,
                Maximum = maximum,
                Height = height,
                DrawingScale = scale,
                Calligraphy = calligraphy != 0,
                Mark = mark != 0,
                Revision = revision,
                RevisionSecondLine = ReadText(cloud, RevisionSecondLineKey, tx) ?? string.Empty,
                DrawnDate = DateTime.TryParseExact(date?.FirstOrDefault().Value as string, "yyyy-MM-dd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out DateTime drawnDate) ? drawnDate : (DateTime?)null,
                Style = style
            };
            if (!settings.IsValid)
                return null;

            ObjectId datePart = settings.DrawnDate.HasValue && date?.Length == 2 && date[1].Value is ObjectId id &&
                OwnedPart(id, cloud, tx, OpenMode.ForRead) is MText ? id : ObjectId.Null;
            if (key == BlockPathKey)
                return ReadPath(data, settings, datePart);
            if (data.Length is not (12 or 15) || data.Skip(8).Take(4).Any(value => !(value.Value is int)))
                return null;
            int[] corners = data.Skip(8).Take(4).Select(value => (int)value.Value).ToArray();
            return new CloudRecord(settings, corners, PartIds(data, 12, datePart));
        }

        private static CloudRecord ReadPath(TypedValue[] data, CloudSettings settings, ObjectId datePart)
        {
            const int header = 17;
            if (data.Length < header || !(data[8].Value is short mode) ||
                (mode != (short)CloudMode.Circle && mode != (short)CloudMode.Pick) ||
                !(data[9].Value is double nx) || !(data[10].Value is double ny) || !(data[11].Value is double nz) ||
                !(data[12].Value is double elevation) || !(data[13].Value is double radius) ||
                !(data[14].Value is int pointCount) || !(data[15].Value is int breakCount) || !(data[16].Value is int markCount) ||
                pointCount < 1 || pointCount > 65536 || breakCount < 0 || breakCount > pointCount ||
                markCount is not (0 or 3) || data.Length != header + pointCount * 2 + breakCount + markCount ||
                !Finite(nx) || !Finite(ny) || !Finite(nz) || !Finite(elevation) || !Finite(radius) || radius < 0)
                return null;

            var normal = new Vector3d(nx, ny, nz);
            if (Math.Abs(normal.Length - 1) > 1e-6 ||
                (radius > 0 ? pointCount != 1 || breakCount != 0 : pointCount < 3 || mode == (short)CloudMode.Circle))
                return null;

            int offset = header;
            var points = new Point2d[pointCount];
            for (int index = 0; index < pointCount; index++)
            {
                if (!(data[offset++].Value is double x) || !(data[offset++].Value is double y) || !Finite(x) || !Finite(y))
                    return null;
                points[index] = new Point2d(x, y);
            }
            var breaks = new int[breakCount];
            for (int index = 0; index < breakCount; index++)
            {
                if (!(data[offset++].Value is int value) || value < 0 || value >= pointCount ||
                    (index == 0 ? value != 0 : value <= breaks[index - 1]))
                    return null;
                breaks[index] = value;
            }
            settings.Mode = (CloudMode)mode;
            var boundary = new CloudBoundary(normal, elevation, points, breaks, radius);
            return new CloudRecord(settings, Array.Empty<int>(), PartIds(data, offset, datePart), boundary);
        }

        private static bool Finite(double value) => !double.IsNaN(value) && !double.IsInfinity(value);

        private static ObjectId[] PartIds(TypedValue[] data, int offset, ObjectId datePart)
        {
            var parts = data.Skip(offset).Select(value => value.Value is ObjectId id ? id : ObjectId.Null);
            if (data.Length > offset && !datePart.IsNull)
                parts = parts.Concat(new[] { datePart });
            return parts.ToArray();
        }

        internal bool TryReadMark(Polyline cloud, Transaction tx, out Line leader, out Polyline frame)
        {
            leader = null;
            frame = null;
            if (MarkParts.Length < 3)
                return false;
            leader = OwnedPart(MarkParts[0], cloud, tx, OpenMode.ForRead) as Line;
            frame = OwnedPart(MarkParts[1], cloud, tx, OpenMode.ForRead) as Polyline;
            return leader != null && frame != null && frame.NumberOfVertices >= 3 &&
                OwnedPart(MarkParts[2], cloud, tx, OpenMode.ForRead) is DBText or MText;
        }

        internal CloudSettings ReadCurrentSettings(Polyline cloud, Transaction tx)
        {
            ReadLayers(cloud, tx);
            Settings.Mark = TryReadMark(cloud, tx, out _, out _);
            if (Settings.Mark)
            {
                var text = OwnedPart(MarkParts[2], cloud, tx, OpenMode.ForRead);
                ObjectId styleId = text is MText mtext ? mtext.TextStyleId : ((DBText)text).TextStyleId;
                if (!styleId.IsNull)
                    Settings.Style = ((TextStyleTableRecord)tx.GetObject(styleId, OpenMode.ForRead)).Name;
            }
            return Settings;
        }

        private void ReadLayers(Polyline cloud, Transaction tx)
        {
            Settings.CloudLayer = referenceCloudLayer ?? cloud.Layer;
            if (MarkParts.Length >= 3 && OwnedPart(MarkParts[0], cloud, tx, OpenMode.ForRead) is Line leader)
            {
                Settings.MarkLayer = leader.Layer;
                return;
            }

            string name = ReadText(cloud, PendingMarkLayerKey, tx);
            if (!string.IsNullOrWhiteSpace(name))
                Settings.MarkLayer = name;
        }

        internal void WriteBlockOutline(Polyline cloud, Transaction tx)
        {
            var data = new List<TypedValue>
            {
                new TypedValue((int)DxfCode.Real, Settings.Minimum),
                new TypedValue((int)DxfCode.Real, Settings.Maximum),
                new TypedValue((int)DxfCode.Real, Settings.Height),
                new TypedValue((int)DxfCode.Real, Settings.DrawingScale),
                new TypedValue((int)DxfCode.Int16, (short)(Settings.Calligraphy ? 1 : 0)),
                new TypedValue((int)DxfCode.Int16, (short)(Settings.Mark ? 1 : 0)),
                new TypedValue((int)DxfCode.Text, Settings.Revision),
                new TypedValue((int)DxfCode.Text, Settings.Style)
            };
            if (Boundary == null)
                data.AddRange(Corners.Select(index => new TypedValue((int)DxfCode.Int32, index)));
            else
            {
                data.Add(new TypedValue((int)DxfCode.Int16, (short)Settings.Mode));
                data.AddRange(new[] { Boundary.Normal.X, Boundary.Normal.Y, Boundary.Normal.Z, Boundary.Elevation, Boundary.Radius }
                    .Select(value => new TypedValue((int)DxfCode.Real, value)));
                data.AddRange(new[] { Boundary.Points.Length, Boundary.BreakIndices.Length, Math.Min(3, MarkParts.Length) }
                    .Select(value => new TypedValue((int)DxfCode.Int32, value)));
                foreach (Point2d point in Boundary.Points)
                {
                    data.Add(new TypedValue((int)DxfCode.Real, point.X));
                    data.Add(new TypedValue((int)DxfCode.Real, point.Y));
                }
                data.AddRange(Boundary.BreakIndices.Select(index => new TypedValue((int)DxfCode.Int32, index)));
            }
            data.AddRange(MarkParts.Take(3).Select(id => new TypedValue((int)DxfCode.SoftPointerId, id)));
            WriteValues(cloud, Boundary == null ? BlockOutlineKey : BlockPathKey, tx, data.ToArray());
            if (!string.IsNullOrEmpty(Settings.RevisionSecondLine))
                WriteValues(cloud, RevisionSecondLineKey, tx, new[] { new TypedValue((int)DxfCode.Text, Settings.RevisionSecondLine) });
            if (Settings.DrawnDate.HasValue)
            {
                // 保留原有版次记录的布局，把日期文本的引用与日期值存放在一起。
                var date = new List<TypedValue> {
                    new TypedValue((int)DxfCode.Text, Settings.DrawnDate.Value.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture))
                };
                if (MarkParts.Length > 3)
                    date.Add(new TypedValue((int)DxfCode.SoftPointerId, MarkParts[3]));
                WriteValues(cloud, DrawnDateKey, tx, date.ToArray());
            }
            // 还没有引线图元时保存预定图层，补放版次时可以恢复。
            if (MarkParts.Length == 0 && Settings.MarkLayer != CloudSettings.DefaultMarkLayer)
                WritePendingMarkLayer(cloud, Settings.MarkLayer, tx);
        }

        internal static void WritePendingMarkLayer(Polyline cloud, string name, Transaction tx) =>
            WriteValues(cloud, PendingMarkLayerKey, tx, new[] { new TypedValue((int)DxfCode.Text, name) });

        internal static void PromoteLegacyOutline(Polyline cloud, Transaction tx)
        {
            var dictionary = (DBDictionary)tx.GetObject(cloud.ExtensionDictionary, OpenMode.ForRead);
            if (!dictionary.Contains(Key))
                return;

            if (dictionary.Contains(BlockOutlineKey))
                throw new System.InvalidOperationException("同一条云线存在两份关联记录。");
            dictionary = (DBDictionary)tx.GetObject(cloud.ExtensionDictionary, OpenMode.ForWrite);
            dictionary.SetName(Key, BlockOutlineKey);
        }

        internal static void LinkMarkPart(Entity entity, ObjectId cloud, Transaction tx) =>
            WriteValues(entity, ParentKey, tx, new[] { new TypedValue((int)DxfCode.SoftPointerId, cloud) });

        internal static void MarkBatchReference(BlockReference reference, Transaction tx)
        {
            if (ReadValues(reference, BatchReferenceKey, tx) == null)
            {
                tx.GetObject(reference.ObjectId, OpenMode.ForWrite);
                WriteValues(reference, BatchReferenceKey, tx, new[] { new TypedValue((int)DxfCode.Int16, (short)1) });
            }
        }

        internal static Entity OwnedPart(ObjectId candidate, DBObject cloud, Transaction tx, OpenMode mode)
        {
            if (candidate.IsNull || !candidate.IsValid || candidate.IsErased || candidate.Database != cloud.Database)
                return null;
            var entity = tx.GetObject(candidate, OpenMode.ForRead) as Entity;
            if (entity == null || entity.OwnerId != cloud.OwnerId)
                return null;
            TypedValue[] owner = ReadValues(entity, ParentKey, tx);
            if (owner == null || owner.Length != 1 || !(owner[0].Value is ObjectId id) || id != cloud.ObjectId)
                return null;
            return mode == OpenMode.ForRead ? entity : (Entity)tx.GetObject(candidate, mode);
        }

        private static string ReadText(DBObject owner, string name, Transaction tx)
        {
            TypedValue[] values = ReadValues(owner, name, tx);
            return values?.Length == 1 ? values[0].Value as string : null;
        }

        internal static TypedValue[] ReadValues(DBObject owner, string name, Transaction tx)
        {
            if (owner.ExtensionDictionary.IsNull)
                return null;
            var dictionary = (DBDictionary)tx.GetObject(owner.ExtensionDictionary, OpenMode.ForRead);
#if YCLOUD_STRETCH_TEST
            // 独立测试 DLL 也能识别之前用 YUITEST 画的云线。
            if (!dictionary.Contains(name))
                name = name.Replace("YCLOUD_", "YCLOUDTEST_");
#endif
            if (!dictionary.Contains(name))
                return null;
            if (!(tx.GetObject(dictionary.GetAt(name), OpenMode.ForRead) is Xrecord record))
                return null;
            using (ResultBuffer data = record.Data)
                return data?.AsArray();
        }

        internal static void WriteValues(DBObject owner, string name, Transaction tx, TypedValue[] values)
        {
            if (owner.ExtensionDictionary.IsNull)
                owner.CreateExtensionDictionary();
            var dictionary = (DBDictionary)tx.GetObject(owner.ExtensionDictionary, OpenMode.ForWrite);
            Xrecord record;
            if (dictionary.Contains(name))
            {
                record = (Xrecord)tx.GetObject(dictionary.GetAt(name), OpenMode.ForWrite);
            }
            else
            {
                record = new Xrecord { XlateReferences = true };
                dictionary.SetAt(name, record);
                tx.AddNewlyCreatedDBObject(record, true);
            }
            using (var data = new ResultBuffer(values))
                record.Data = data;
        }
    }
}
