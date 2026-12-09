using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;
using Autodesk.AutoCAD.Runtime;

namespace YCloud
{
    internal sealed class CloudStretchPreview : DrawableOverrule
    {
        // CAD 每次采样都可能换一个临时参照。只保存块的位置、图元 ID 和本次位移。
        private readonly struct Placement : IEquatable<Placement>
        {
            internal readonly ObjectId Definition;
            internal readonly Database Database;
            internal readonly Matrix3d Transform;
            internal Placement(BlockReference block)
            {
                Definition = block.BlockTableRecord;
                Database = Definition.Database;
                Transform = block.BlockTransform;
            }
            public bool Equals(Placement other)
            {
                if (Definition != other.Definition) return false;
                for (int r = 0; r < 3; r++)
                    for (int c = 0; c < 4; c++)
                        if (Transform[r, c] != other.Transform[r, c]) return false;
                return true;
            }
            public override bool Equals(object other) => other is Placement p && Equals(p);
            public override int GetHashCode() => Definition.GetHashCode() ^ Transform[0, 3].GetHashCode()
                ^ Transform[1, 3].GetHashCode() ^ Transform[2, 3].GetHashCode();
        }

        private sealed class Sample
        {
            internal readonly ObjectId Outline;
            internal readonly ObjectId[] Mark;
            internal readonly RevisionPlacement Placement;
            internal Sample(ObjectId outline, ObjectId[] mark, RevisionPlacement placement)
            {
                Outline = outline;
                Mark = mark;
                Placement = placement;
            }
        }

        private readonly Dictionary<Placement, Sample> samples = new Dictionary<Placement, Sample>();
        internal CloudStretchPreview() => SetCustomFilter();

        public override bool IsApplicable(RXObject subject)
        {
            try { return subject is BlockReference block && block.ObjectId.IsNull && !block.BlockTableRecord.IsNull && !block.IsDynamicBlock; }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log("preview-filter", e);
                return false;
            }
        }

        internal void Set(BlockReference clone, ObjectId outline, ObjectId[] mark, RevisionPlacement placement)
        {
            var key = new Placement(clone);
            lock (samples) samples[key] = new Sample(outline, mark, placement);
        }

        internal void Remove(BlockReference clone)
        {
            var key = new Placement(clone);
            lock (samples) samples.Remove(key);
        }

        private Sample Find(BlockReference block)
        {
            var key = new Placement(block);
            lock (samples) return samples.TryGetValue(key, out var sample) ? sample : null;
        }

        internal void Clear(Database db = null)
        {
            lock (samples)
            {
                if (db == null) samples.Clear();
                else foreach (var key in samples.Keys.Where(p => p.Database == db).ToArray())
                    samples.Remove(key);
            }
        }

        public override bool WorldDraw(Drawable drawable, WorldDraw draw)
        {
            try
            {
                if (drawable is BlockReference block && block.ObjectId.IsNull && !block.BlockTableRecord.IsNull &&
                    Find(block) is Sample sample &&
                    DrawSample(block, sample, draw))
                    return true;
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log("preview-draw", e);
            }
            return base.WorldDraw(drawable, draw);
        }

        private static bool DrawSample(BlockReference block, Sample s, WorldDraw draw)
        {
            ObjectId owner = block.BlockTableRecord;
            StretchDiagnostics.Phase(owner.Database, "preview-draw-begin");
            using (var tx = owner.Database.TransactionManager.StartOpenCloseTransaction())
            {
                if (!DrawPlacement(block, tx, s.Outline, s.Mark, s.Placement, draw))
                    return false;
                StretchDiagnostics.Phase(owner.Database, "preview-draw-complete");
                return true;
            }
        }

        internal static bool DrawPlacement(BlockReference block, Transaction tx, ObjectId outlineId, ObjectId[] mark,
            RevisionPlacement placement, WorldDraw draw)
        {
            ObjectId owner = block.BlockTableRecord;
            Entity Read(ObjectId id) => id.IsValid && !id.IsErased && tx.GetObject(id, OpenMode.ForRead)
                is Entity entity && entity.OwnerId == owner ? entity : null;
            var outline = Read(outlineId);
            var leader = Read(mark[0]) as Line;
            var frame = Read(mark[1]);
            var label = Read(mark[2]);
            var date = mark.Length > 3 ? Read(mark[3]) : null;
            if (outline == null || leader == null || frame == null || label == null || (mark.Length > 3 && date == null))
                return false;

            var geometry = draw.Geometry;
            if (geometry == null || !geometry.PushModelTransform(block.BlockTransform)) return false;
            try
            {
                // DWG 持有交给图形缓存的实体。引线预览只提交两个端点。
                geometry.Draw(outline);
                var traits = draw.SubEntityTraits;
                var layer = traits.Layer;
                var color = traits.TrueColor;
                try
                {
                    traits.Layer = leader.LayerId;
                    traits.TrueColor = leader.EntityColor;
                    using (var ends = new Point3dCollection(new[] { placement.Start, placement.End }))
                        geometry.Polyline(ends, leader.Normal, IntPtr.Zero);
                }
                finally { traits.Layer = layer; traits.TrueColor = color; }

                if (!geometry.PushModelTransform(Matrix3d.Displacement(placement.MarkOffset))) return false;
                try { geometry.Draw(frame); geometry.Draw(label); }
                finally { geometry.PopModelTransform(); }

                if (date != null)
                {
                    if (!geometry.PushModelTransform(Matrix3d.Displacement(placement.DateOffset))) return false;
                    try { geometry.Draw(date); }
                    finally { geometry.PopModelTransform(); }
                }
            }
            finally { geometry.PopModelTransform(); }
            return true;
        }
    }
}
