using System;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;

namespace YCloud
{
    // 标注拖动时预览和落点共用这一结果，图纸里的框与文字仅做平移。
    internal readonly struct RevisionPlacement
    {
        internal readonly Point3d Start, End;
        internal readonly Vector3d MarkOffset, DateOffset;

        private RevisionPlacement(Point3d start, Point3d end, Vector3d markOffset, Vector3d dateOffset)
        {
            Start = start;
            End = end;
            MarkOffset = markOffset;
            DateOffset = dateOffset;
        }

        internal static RevisionPlacement Plan(Polyline cloud, int[] corners, Polyline frame, MText date, Vector3d offset)
        {
            Point3d center = Anchor(frame) + offset;
            Point3d start = OutlineConnection(cloud, corners, center);
            Matrix3d toPlane = Matrix3d.WorldToPlane(frame.Normal);
            Matrix3d fromPlane = Matrix3d.PlaneToWorld(frame.Normal);
            Point3d centerInPlane = center.TransformBy(toPlane);
            Point3d startInPlane = start.TransformBy(toPlane);
            Vector2d direction = new Vector2d(startInPlane.X - centerInPlane.X, startInPlane.Y - centerInPlane.Y);
            if (direction.Length <= 1e-10)
                direction = new Vector2d(0, 1);
            var origin = new Point2d(centerInPlane.X, centerInPlane.Y);
            var vertices = new Point2d[frame.NumberOfVertices];
            double top = double.NegativeInfinity, right = double.NegativeInfinity, left = double.PositiveInfinity;
            for (int i = 0; i < vertices.Length; i++)
            {
                Point3d vertex = (frame.GetPoint3dAt(i) + offset).TransformBy(toPlane);
                vertices[i] = new Point2d(vertex.X, vertex.Y);
                top = Math.Max(top, vertex.Y);
                left = Math.Min(left, vertex.X);
                right = Math.Max(right, vertex.X);
            }

            Point2d edge = FrameConnection(origin, direction, vertices);
            var end = new Point3d(edge.X, edge.Y, centerInPlane.Z).TransformBy(fromPlane);
            Vector3d dateOffset = offset;
            if (date != null)
            {
                double width = date.ActualWidth;
                // 日期位于文字框上方，从靠引线的框边向框内排。
                double dateLeft = startInPlane.X <= centerInPlane.X ? left : right - width;
                double anchor = date.Attachment == AttachmentPoint.BottomRight ? 1 :
                    date.Attachment == AttachmentPoint.BottomCenter ? 0.5 : 0;
                var location = new Point3d(dateLeft + anchor * width, top + date.TextHeight / 3, centerInPlane.Z);
                dateOffset = location.TransformBy(fromPlane) - date.Location;
            }
            return new RevisionPlacement(start, end, offset, dateOffset);
        }

        internal static Point3d Anchor(Polyline frame)
        {
            Point3d first = frame.GetPoint3dAt(0);
            Vector3d diagonal = frame.GetPoint3dAt(2) - first;
            if (frame.NumberOfVertices == 4)
                return first + diagonal / 2;
            // 旧三角标记的拖动点为重心。
            return first + ((frame.GetPoint3dAt(1) - first) + diagonal) / 3;
        }

        private static Point3d OutlineConnection(Polyline cloud, int[] corners, Point3d target)
        {
            if (corners.Length == 0)
                return cloud.GetClosestPointTo(target, false);

            // 矩形保留原有角点连接方式，每次根据标注的新位置选最近角点。
            Point3d nearest = cloud.GetPoint3dAt(corners[0]);
            double distance = (nearest - target).LengthSqrd;
            for (int i = 1; i < corners.Length; i++)
            {
                Point3d next = cloud.GetPoint3dAt(corners[i]);
                double nextDistance = (next - target).LengthSqrd;
                if (nextDistance < distance)
                {
                    nearest = next;
                    distance = nextDistance;
                }
            }
            return nearest;
        }

        private static Point2d FrameConnection(Point2d center, Vector2d direction, Point2d[] vertices)
        {
            double nearest = double.PositiveInfinity;
            for (int i = 0; i < vertices.Length; i++)
            {
                Vector2d edge = vertices[(i + 1) % vertices.Length] - vertices[i];
                Vector2d toEdge = vertices[i] - center;
                double determinant = Cross(direction, edge);
                if (Math.Abs(determinant) <= direction.Length * edge.Length * 1e-12)
                    continue;
                double ray = Cross(toEdge, edge) / determinant;
                double segment = Cross(toEdge, direction) / determinant;
                if (ray >= 0 && segment >= -1e-10 && segment <= 1 + 1e-10)
                    nearest = Math.Min(ray, nearest);
            }
            if (double.IsPositiveInfinity(nearest))
                throw new InvalidOperationException("无法确定引线与版次边框的连接点。");
            return center + direction * nearest;
        }

        private static double Cross(Vector2d a, Vector2d b) => a.X * b.Y - a.Y * b.X;
    }
}
