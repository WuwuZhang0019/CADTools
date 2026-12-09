using System;
using System.Linq;
using Autodesk.AutoCAD.ApplicationServices;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;
using CadApp = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace YCloud
{
    internal sealed class CloudGripOverrule : CloudStretchOverrule
    {
        internal const string EditCommandName = CloudNames.Grip;
        private static GripEditRequest pending;

        public override void GetGripPoints(Entity entity, GripDataCollection grips, double viewUnitSize,
            int gripSize, Vector3d viewDirection, GetGripPointsFlags flags)
        {
            var shape = ReadGripShape(entity);
            if (shape == null || (!shape.HasOutlineGrips && !shape.RevisionAnchor.HasValue))
            {
                base.GetGripPoints(entity, grips, viewUnitSize, gripSize, viewDirection, flags);
                return;
            }

            // 在块参照上生成整组夹点，跳过块内图元的默认顶点夹点。
            bool pointsOnly = (flags & GetGripPointsFlags.GripPointsOnly) != 0;
            if (shape.HasOutlineGrips)
                for (int index = 0; index < RectangleGripFrame.RectangleGripCount; index++)
                    grips.Add(new CloudGripPoint(index, shape.WorldGrip(index), pointsOnly));
            if (shape.RevisionAnchor.HasValue)
                grips.Add(new CloudGripPoint(RectangleGripFrame.RevisionGrip, shape.WorldGrip(RectangleGripFrame.RevisionGrip), pointsOnly));
            if (shape.LeaderEnd.HasValue)
                grips.Add(new CloudGripPoint(RectangleGripFrame.LeaderEndGrip, shape.WorldGrip(RectangleGripFrame.LeaderEndGrip), pointsOnly));
        }

        public override void GetGripPoints(Entity entity, Point3dCollection points, IntegerCollection snapModes,
            IntegerCollection geometryIds)
        {
            var shape = ReadGripShape(entity);
            if (!(entity is BlockReference reference) || shape == null || !shape.RevisionAnchor.HasValue)
            {
                base.GetGripPoints(entity, points, snapModes, geometryIds);
                return;
            }

            // 普通夹点接口的索引与 STRETCH 的前三个点一致。
            points.Add(reference.Position);
            points.Add(shape.WorldGrip(RectangleGripFrame.RevisionGrip));
            points.Add(shape.WorldGrip(RectangleGripFrame.LeaderEndGrip));
        }

        public override void MoveGripPointsAt(Entity entity, IntegerCollection indices, Vector3d offset)
        {
            if (!indices.Cast<int>().Any(i => i > 0) || !TryMoveCloudStretch(entity, indices, offset))
                base.MoveGripPointsAt(entity, indices, offset);
        }

        private static CloudGripShape ReadGripShape(Entity entity)
        {
            if (!(entity is BlockReference reference) || reference.ObjectId.IsNull)
                return null;
            try
            {
                using (var tx = reference.Database.TransactionManager.StartOpenCloseTransaction())
                    return CloudGripShape.Read(reference, tx, out _, readReferenceLayer: false);
            }
            catch (System.Exception e) when (StretchDiagnostics.Catchable(e))
            {
                StretchDiagnostics.Log("grip-points", e);
                return null;
            }
        }

        internal static GripEditRequest TakeRequest(Document document)
        {
            GripEditRequest request = pending;
            pending = null;
            return request?.Document == document ? request : null;
        }

        private sealed class CloudGripPoint : GripData
        {
            private readonly int index;

            internal CloudGripPoint(int index, Point3d point, bool pointsOnly)
            {
                this.index = index;
                GripPoint = point;
                TriggerGrip = !pointsOnly;
            }

            public override ReturnValue OnHotGrip(ObjectId entityId, Context contextFlags)
            {
                var document = CadApp.DocumentManager.MdiActiveDocument;
                if (document == null || entityId.IsNull || !entityId.IsValid || entityId.IsErased ||
                    entityId.Database != document.Database)
                    return ReturnValue.Failure;

                try
                {
                    // 夹点回调期间不写数据库，也不嵌套启动点选。
                    pending = new GripEditRequest(document, entityId, index);
                    document.SendStringToExecute(EditCommandName + " ", false, false, false);
                    return ReturnValue.GripHotToWarm;
                }
                catch (Autodesk.AutoCAD.Runtime.Exception)
                {
                    pending = null;
                    return ReturnValue.Failure;
                }
            }
        }
    }

    internal sealed class GripEditRequest
    {
        internal Document Document { get; }
        internal ObjectId Reference { get; }
        internal int Index { get; }

        internal GripEditRequest(Document document, ObjectId reference, int index)
        {
            Document = document;
            Reference = reference;
            Index = index;
        }
    }

    internal sealed class CloudGripShape
    {
        internal CloudRecord Record { get; }
        internal RectangleGripFrame Frame { get; }
        internal bool HasOutlineGrips { get; }
        internal Matrix3d BlockToWorld { get; }
        internal Point3d? RevisionAnchor { get; }
        internal Point3d? LeaderEnd { get; }
        private readonly Matrix3d planeToBlock;
        private readonly Matrix3d blockToPlane;
        private readonly double elevation;

        private CloudGripShape(CloudRecord record, RectangleGripFrame frame, bool hasOutlineGrips, BlockReference reference,
            Polyline outline, Point3d? anchor, Point3d? leaderEnd)
        {
            Record = record;
            Frame = frame;
            HasOutlineGrips = hasOutlineGrips;
            BlockToWorld = reference.BlockTransform;
            planeToBlock = Matrix3d.PlaneToWorld(outline.Normal);
            blockToPlane = planeToBlock.Inverse();
            elevation = outline.Elevation;
            RevisionAnchor = anchor;
            LeaderEnd = leaderEnd;
        }

        internal static CloudGripShape Read(BlockReference reference, Transaction tx, out Polyline outline,
            bool readReferenceLayer = true)
        {
            CloudRecord record = CloudRecord.ReadSelection(reference, tx, out outline, readReferenceLayer);
            int vertexCount = outline?.NumberOfVertices ?? 0;
            if (record == null || vertexCount < 3 || !outline.Closed)
                return null;

            RectangleGripFrame frame = default;
            bool hasOutlineGrips = record.Boundary != null
                ? RectangleGripFrame.TryCreate(OutlineBounds(outline), out frame)
                : record.Corners.Length == 4 && record.Corners.All(index => index >= 0 && index < vertexCount) &&
                    RectangleGripFrame.TryCreate(record.Corners.Select(outline.GetPoint2dAt).ToArray(), out frame);

            Point3d? anchor = null, leaderEnd = null;
            if (record.TryReadMark(outline, tx, out Line leader, out Polyline markFrame))
            {
                anchor = RevisionPlacement.Anchor(markFrame);
                leaderEnd = leader.EndPoint;
            }
            return new CloudGripShape(record, frame, hasOutlineGrips, reference, outline, anchor, leaderEnd);
        }

        private static Point2d[] OutlineBounds(Polyline outline)
        {
            Point2d first = outline.GetPoint2dAt(0);
            double minX = first.X;
            double maxX = first.X;
            double minY = first.Y;
            double maxY = first.Y;
            for (int index = 1; index < outline.NumberOfVertices; index++)
            {
                Point2d point = outline.GetPoint2dAt(index);
                minX = Math.Min(minX, point.X);
                maxX = Math.Max(maxX, point.X);
                minY = Math.Min(minY, point.Y);
                maxY = Math.Max(maxY, point.Y);
            }
            return new[]
            {
                new Point2d(minX, minY), new Point2d(maxX, minY),
                new Point2d(maxX, maxY), new Point2d(minX, maxY)
            };
        }

        internal Point3d WorldGrip(int index)
        {
            Point3d blockPoint = index == RectangleGripFrame.LeaderEndGrip ? LeaderEnd.Value :
                index == RectangleGripFrame.RevisionGrip ? RevisionAnchor.Value : InBlock(Frame.GripPoint(index));
            return blockPoint.TransformBy(BlockToWorld);
        }

        internal Point2d InOutlinePlane(Point3d blockPoint)
        {
            Point3d planePoint = blockPoint.TransformBy(blockToPlane);
            return new Point2d(planePoint.X, planePoint.Y);
        }

        internal CloudBoundary ResizeBoundary(int index, Point2d target)
        {
            CloudBoundary boundary = Record.Boundary;
            bool isCircle = boundary.Radius > 0;
            Point2d center = isCircle ? boundary.Points[0] : Frame.GripPoint(RectangleGripFrame.CenterGrip);
            double gripDistance = Frame.GripPoint(index).GetDistanceTo(center);
            double targetDistance = target.GetDistanceTo(center);
            if (!(gripDistance > 0 && targetDistance > 1e-8) || double.IsInfinity(targetDistance))
                return null;

            double factor = targetDistance / gripDistance;
            if (isCircle)
                return new CloudBoundary(boundary.Normal, boundary.Elevation, boundary.Points,
                    boundary.BreakIndices, boundary.Radius * factor);

            Point2d[] points = boundary.Points.Select(point => center + (point - center) * factor).ToArray();
            return new CloudBoundary(boundary.Normal, boundary.Elevation, points, boundary.BreakIndices);
        }

        private Point3d InBlock(Point2d planePoint) =>
            new Point3d(planePoint.X, planePoint.Y, elevation).TransformBy(planeToBlock);
    }
}
