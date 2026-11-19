using System;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;

namespace YCloud
{
    internal static class CloudGeometry
    {
        private const double Tolerance = 1e-8;
        private const int MaximumVertices = 16000;

        internal static bool HasRectangleArea(Point3d first, Point3d second) =>
            Math.Abs(first.X - second.X) > Tolerance && Math.Abs(first.Y - second.Y) > Tolerance;

        internal static Point2d[] RectangularCorners(Point3d first, Point3d second)
        {
            double left = Math.Min(first.X, second.X);
            double bottom = Math.Min(first.Y, second.Y);
            double right = Math.Max(first.X, second.X);
            double top = Math.Max(first.Y, second.Y);
            return new[]
            {
                new Point2d(left, bottom), new Point2d(right, bottom),
                new Point2d(right, top), new Point2d(left, top)
            };
        }

        internal static Polyline CopyOutline(Polyline source)
        {
            var result = new Polyline(source.NumberOfVertices);
            try
            {
                result.SetDatabaseDefaults(source.Database);
                result.SetPropertiesFrom(source);
                result.Normal = source.Normal;
                result.Elevation = source.Elevation;
                result.Thickness = source.Thickness;
                for (int index = 0; index < source.NumberOfVertices; ++index)
                {
                    result.AddVertexAt(index, source.GetPoint2dAt(index), source.GetBulgeAt(index),
                        source.GetStartWidthAt(index), source.GetEndWidthAt(index));
                }
                result.Closed = source.Closed;
                return result;
            }
            catch
            {
                result.Dispose();
                throw;
            }
        }

        internal static bool SetOutline(Polyline cloud, Point2d[] corners, CloudSettings settings, out int[] indices)
        {
            var counts = new int[corners.Length];
            indices = new int[corners.Length];
            int total = 0;
            for (int index = 0; index < corners.Length; ++index)
            {
                double side = corners[index].GetDistanceTo(corners[(index + 1) % corners.Length]);
                if (side <= Tolerance)
                    return false;

                double count = ArcLayout.Count(side / settings.DrawingScale, settings.Minimum, settings.Maximum);
                if (count > MaximumVertices - total)
                    return false;

                indices[index] = total;
                counts[index] = (int)count;
                total += counts[index];
            }

            cloud.Closed = false;
            // 保留一个现有顶点，避免把数据库中的多段线暂时清成空对象。
            while (cloud.NumberOfVertices > 1)
                cloud.RemoveVertexAt(cloud.NumberOfVertices - 1);
            double winding = (corners[1] - corners[0]).X * (corners[2] - corners[1]).Y -
                (corners[1] - corners[0]).Y * (corners[2] - corners[1]).X;
            double bulge = Math.Sign(winding) * ArcLayout.Bulge;
            for (int side = 0; side < corners.Length; ++side)
            {
                Point2d start = corners[side];
                Vector2d chord = (corners[(side + 1) % corners.Length] - start) / counts[side];
                double wide = settings.Calligraphy ? chord.Length * 0.075 : 0;
                double narrow = settings.Calligraphy ? chord.Length * 0.012 : 0;
                for (int step = 0; step < counts[side]; ++step)
                {
                    int vertex = indices[side] + step;
                    Point2d point = start + chord * step;
                    if (vertex == 0 && cloud.NumberOfVertices == 1)
                    {
                        cloud.SetPointAt(0, point);
                        cloud.SetBulgeAt(0, bulge);
                        cloud.SetStartWidthAt(0, narrow);
                        cloud.SetEndWidthAt(0, wide);
                    }
                    else
                    {
                        cloud.AddVertexAt(vertex, point, bulge, narrow, wide);
                    }
                }
            }
            cloud.Closed = true;
            return true;
        }
    }

    internal sealed class RevisionMark : IDisposable
    {
        internal readonly Line Leader = new Line();
        internal readonly Polyline Outline = new Polyline(3);
        internal readonly DBText Text = new DBText();
        internal Entity[] Entities => new Entity[] { Leader, Outline, Text };

        internal RevisionMark(Database database, Polyline cloud, int[] corners, Point3d point,
            CloudSettings settings, ObjectId style)
        {
            var toPlane = Matrix3d.WorldToPlane(cloud.Normal);
            var toWorld = Matrix3d.PlaneToWorld(cloud.Normal);
            Point3d cursor = point.TransformBy(toPlane);
            var center = new Point3d(cursor.X, cursor.Y, cloud.Elevation);
            double height = settings.Height * settings.DrawingScale;
            double halfWidth = height * Math.Max(1.1, 0.46 * settings.Revision.Length + 0.5);
            double triangleHeight = 2.2 * height;
            double bottom = center.Y - triangleHeight / 3;
            var apex = new Point3d(center.X, bottom + triangleHeight, center.Z);

            foreach (Entity entity in Entities)
                entity.SetDatabaseDefaults(database);

            Leader.EndPoint = apex.TransformBy(toWorld);
            Leader.StartPoint = corners.Length == 0
                ? NearestVertex(cloud, cloud.NumberOfVertices, null, Leader.EndPoint)
                : NearestVertex(cloud, corners.Length, corners, center.TransformBy(toWorld));
            Outline.AddVertexAt(0, new Point2d(center.X - halfWidth, bottom), 0, 0, 0);
            Outline.AddVertexAt(1, new Point2d(center.X + halfWidth, bottom), 0, 0, 0);
            Outline.AddVertexAt(2, new Point2d(apex.X, apex.Y), 0, 0, 0);
            Outline.Closed = true;
            Outline.Elevation = center.Z;
            Outline.TransformBy(toWorld);

            Text.TextString = settings.Revision;
            Text.TextStyleId = style;
            Text.Height = height;
            Text.Position = new Point3d(center.X, bottom + 0.18 * height, center.Z);
            Text.Justify = AttachmentPoint.BaseCenter;
            Text.AlignmentPoint = Text.Position;
            Text.TransformBy(toWorld);
            Text.AdjustAlignment(database);
        }

        internal static Point3d GetAnchor(Polyline outline)
        {
            Point3d first = outline.GetPoint3dAt(0);
            return first + ((outline.GetPoint3dAt(1) - first) + (outline.GetPoint3dAt(2) - first)) / 3;
        }

        private static Point3d NearestVertex(Polyline cloud, int count, int[] indices, Point3d target)
        {
            Point3d nearest = cloud.GetPoint3dAt(indices?[0] ?? 0);
            double distance = nearest.DistanceTo(target);
            for (int index = 1; index < count; index++)
            {
                Point3d point = cloud.GetPoint3dAt(indices?[index] ?? index);
                double nextDistance = point.DistanceTo(target);
                if (nextDistance < distance)
                {
                    nearest = point;
                    distance = nextDistance;
                }
            }
            return nearest;
        }

        public void Dispose()
        {
            Leader.Dispose();
            Outline.Dispose();
            Text.Dispose();
        }
    }
}
