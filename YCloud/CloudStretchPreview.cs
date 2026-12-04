using System;
using System.Collections.Generic;
using System.Linq;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using Autodesk.AutoCAD.GraphicsInterface;
using Autodesk.AutoCAD.Runtime;
using Polyline = Autodesk.AutoCAD.DatabaseServices.Polyline;

namespace YCloud
{
    internal sealed class CloudStretchPreview : DrawableOverrule
    {
        // 每个拖动副本独立持有预览图元。CAD 销毁副本时一同释放，取消不会修改 DWG。
        private readonly Dictionary<IntPtr, Dictionary<ObjectId, Entity>> samples =
            new Dictionary<IntPtr, Dictionary<ObjectId, Entity>>();

        internal CloudStretchPreview() => SetCustomFilter();

        public override bool IsApplicable(RXObject subject) =>
            subject is BlockReference reference && reference.ObjectId.IsNull;

        internal void Move(BlockReference clone, BlockTableRecord source, Transaction tx, ObjectId[] mark, Vector3d offset)
        {
            lock (samples)
            {
                if (!samples.TryGetValue(clone.UnmanagedObject, out var members))
                {
                    members = new Dictionary<ObjectId, Entity>();
                    try
                    {
                        foreach (ObjectId id in source)
                        {
                            if (id.ObjectClass.DxfName != "ATTDEF")
                                members.Add(id, (Entity)tx.GetObject(id, OpenMode.ForRead).Clone());
                        }
                        clone.Goodbye += OnGoodbye;
                        samples.Add(clone.UnmanagedObject, members);
                    }
                    catch
                    {
                        DisposeMembers(members);
                        throw;
                    }
                }
                CloudStretchOverrule.MoveMark((Line)members[mark[0]], (Polyline)members[mark[1]],
                    mark.Skip(2).Select(id => members[id]), offset);
            }
        }

        public override bool WorldDraw(Drawable drawable, WorldDraw draw)
        {
            lock (samples)
            {
                if (samples.TryGetValue(drawable.UnmanagedObject, out var members))
                {
                    var geometry = draw.Geometry;
                    if (!geometry.PushModelTransform(((BlockReference)drawable).BlockTransform))
                        return false;
                    try
                    {
                        foreach (Entity member in members.Values)
                            geometry.Draw(member);
                    }
                    finally
                    {
                        geometry.PopModelTransform();
                    }
                    return true;
                }
            }
            return base.WorldDraw(drawable, draw);
        }

        private void OnGoodbye(object sender, EventArgs args)
        {
            IntPtr key = ((DBObject)sender).UnmanagedObject;
            lock (samples)
            {
                if (samples.TryGetValue(key, out var members))
                {
                    samples.Remove(key);
                    DisposeMembers(members);
                }
            }
        }

        internal void Clear()
        {
            lock (samples)
            {
                foreach (var members in samples.Values)
                    DisposeMembers(members);
                samples.Clear();
            }
        }

        private static void DisposeMembers(Dictionary<ObjectId, Entity> members)
        {
            foreach (Entity member in members.Values)
                member.Dispose();
        }
    }
}
