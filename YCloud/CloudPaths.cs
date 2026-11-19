using System;
using System.Collections.Generic;
using Autodesk.AutoCAD.DatabaseServices;
using Autodesk.AutoCAD.Geometry;

namespace YCloud
{
    internal sealed class CloudBoundary
    {
        internal Vector3d Normal { get; }
        internal double Elevation { get; }
        // 圆形只保存圆心。其他边界保存不重复首尾的 OCS 采样点。
        internal Point2d[] Points { get; }
        internal int[] BreakIndices { get; }
        internal double Radius { get; }

        internal CloudBoundary(Vector3d normal, double elevation, Point2d[] points, int[] breakIndices, double radius = 0)
        {
            Normal = normal;
            Elevation = elevation;
            Points = points;
            BreakIndices = breakIndices;
            Radius = radius;
        }

        internal Point3d ToWorld(Point2d point) =>
            new Point3d(point.X, point.Y, Elevation).TransformBy(Matrix3d.PlaneToWorld(Normal));

        internal CloudBoundary TransformBy(Matrix3d transform)
        {
            Matrix3d oldToWorld = Matrix3d.PlaneToWorld(Normal);
            Vector3d x = Vector3d.XAxis.TransformBy(oldToWorld).TransformBy(transform);
            Vector3d y = Vector3d.YAxis.TransformBy(oldToWorld).TransformBy(transform);
            Vector3d normal = x.CrossProduct(y).GetNormal();
            Matrix3d project = Matrix3d.WorldToPlane(normal) * transform * oldToWorld;
            double elevation = new Point3d(0, 0, Elevation).TransformBy(project).Z;
            var points = new Point2d[Points.Length];
            for (int index = 0; index < points.Length; index++)
            {
                Point3d point = new Point3d(Points[index].X, Points[index].Y, Elevation).TransformBy(project);
                points[index] = new Point2d(point.X, point.Y);
            }
            if (Radius > 0 && (Math.Abs(x.Length - y.Length) > Math.Max(x.Length, y.Length) * 1e-8 ||
                Math.Abs(x.DotProduct(y)) > x.Length * y.Length * 1e-8))
                throw new ArgumentException("圆形边界需要保持等比变换。", nameof(transform));
            return new CloudBoundary(normal, elevation, points, BreakIndices, Radius * x.Length);
        }
    }

    internal static class CloudPaths
    {
        private const double EdgeTolerance = 1e-8;
        private const int MaximumVertices = 16000;

        internal static CloudBoundary CircleBoundary(Matrix3d plane, Point3d center, Point3d rim)
        {
            var first = new Point2d(center.X, center.Y);
            var second = new Point2d(rim.X, rim.Y);
            double radius = first.GetDistanceTo(second);
            return ReadCircle(center.TransformBy(plane), plane.CoordinateSystem3d.Zaxis.GetNormal(), radius);
        }

        internal static Polyline MakeCircle(Database database, CloudSettings settings, Matrix3d plane, Point3d center, Point3d rim) =>
            MakePicked(database, settings, CircleBoundary(plane, center, rim));

        internal static bool TryReadBoundary(Entity entity, out CloudBoundary boundary)
        {
            boundary = null;
            try
            {
                switch (entity)
                {
                    case Circle circle:
                        boundary = ReadCircle(circle.Center, circle.Normal, circle.Radius);
                        break;
                    case Polyline polyline when polyline.Closed:
                        boundary = ReadPolyline(polyline);
                        break;
                    case Polyline2d polyline when polyline.Closed &&
                        (polyline.PolyType == Poly2dType.SimplePoly || polyline.PolyType == Poly2dType.FitCurvePoly):
                        using (var converted = new Polyline())
                        {
                            converted.ConvertFrom(polyline, false);
                            boundary = ReadPolyline(converted);
                        }
                        break;
                    case Ellipse ellipse when ellipse.Closed:
                        boundary = ReadSmoothCurve(ellipse, ellipse.Normal, 512);
                        break;
                    case Spline spline when spline.Closed && spline.IsPlanar:
                        using (Plane plane = spline.GetPlane())
                            boundary = ReadSmoothCurve(spline, plane.Normal, Math.Max(512, Math.Min(spline.NumControlPoints, 512) * 8));
                        break;
                }
            }
            catch (Autodesk.AutoCAD.Runtime.Exception)
            {
                // 个别对象可能报告闭合，但 CAD 无法求取对应的轮廓点。
                return false;
            }
            return boundary != null;
        }

        internal static Polyline MakePicked(Database database, CloudSettings settings, CloudBoundary boundary)
        {
            if (boundary == null)
                return null;

            var outline = new Polyline();
            try
            {
                outline.SetDatabaseDefaults(database);
                if (TrySetOutline(outline, settings, boundary))
                    return outline;
            }
            catch
            {
                outline.Dispose();
                throw;
            }
            outline.Dispose();
            return null;
        }

        internal static bool TrySetOutline(Polyline cloud, CloudSettings settings, CloudBoundary boundary)
        {
            if (boundary == null)
                return false;

            int winding = 1;
            Point2d[] vertices = boundary.Radius > 0
                ? CircleVertices(boundary, settings)
                : PathVertices(boundary, settings, out winding);
            if (vertices == null)
                return false;

            var chordLengths = new double[vertices.Length];
            for (int index = 0; index < vertices.Length; index++)
            {
                double length = vertices[index].GetDistanceTo(vertices[(index + 1) % vertices.Length]);
                if (!IsUsableLength(length))
                    return false;
                chordLengths[index] = length;
            }

            cloud.Normal = boundary.Normal;
            cloud.Elevation = boundary.Elevation;
            cloud.Closed = false;
            int previousCount = cloud.NumberOfVertices;
            double bulge = winding * ArcLayout.Bulge;
            for (int index = 0; index < vertices.Length; index++)
            {
                double startWidth = settings.Calligraphy ? chordLengths[index] * 0.012 : 0;
                double endWidth = settings.Calligraphy ? chordLengths[index] * 0.075 : 0;
                if (index < previousCount)
                {
                    cloud.SetPointAt(index, vertices[index]);
                    cloud.SetBulgeAt(index, bulge);
                    cloud.SetStartWidthAt(index, startWidth);
                    cloud.SetEndWidthAt(index, endWidth);
                }
                else
                {
                    cloud.AddVertexAt(index, vertices[index], bulge, startWidth, endWidth);
                }
            }
            for (int index = previousCount - 1; index >= vertices.Length; index--)
                cloud.RemoveVertexAt(index);
            cloud.Closed = true;
            return true;
        }

        private static CloudBoundary ReadCircle(Point3d worldCenter, Vector3d normal, double radius)
        {
            if (!IsUsableLength(radius))
                return null;
            Point3d center = worldCenter.TransformBy(Matrix3d.WorldToPlane(normal));
            return new CloudBoundary(normal, center.Z, new[] { new Point2d(center.X, center.Y) }, Array.Empty<int>(), radius);
        }

        private static CloudBoundary ReadPolyline(Polyline polyline)
        {
            var points = new List<Point2d>();
            var breaks = new List<int>();
            int segmentCount = polyline.NumberOfVertices;
            for (int index = 0; index < segmentCount; index++)
            {
                Point2d first = polyline.GetPoint2dAt(index);
                Point2d next = polyline.GetPoint2dAt((index + 1) % segmentCount);
                if (!IsUsableLength(first.GetDistanceTo(next)))
                    continue;

                double bulge = polyline.GetBulgeAt(index);
                double halfSweep = 2 * Math.Atan(bulge);
                int samples = halfSweep == 0 ? 1 : Math.Max(2, (int)Math.Ceiling(Math.Abs(halfSweep) / (Math.PI / 96)));
                if (points.Count + samples > MaximumVertices)
                    return null;
                breaks.Add(points.Count);
                points.Add(first);
                if (samples == 1)
                    continue;
                // 在 OCS 中按弦的中点和垂线取圆弧点，闭合边也复用同一公式。
                Vector2d halfChord = (next - first) * 0.5;
                Point2d midpoint = first + halfChord;
                var left = new Vector2d(-halfChord.Y, halfChord.X);
                double sine = Math.Sin(halfSweep);
                for (int step = 1; step < samples; step++)
                {
                    double fraction = (double)step / samples;
                    double along = Math.Sin(halfSweep * (2 * fraction - 1)) / sine;
                    double across = -2 * Math.Sin(halfSweep * fraction) * Math.Sin(halfSweep * (1 - fraction)) / sine;
                    points.Add(midpoint + halfChord * along + left * across);
                }
            }
            return points.Count >= 3 ? new CloudBoundary(polyline.Normal, polyline.Elevation, points.ToArray(), breaks.ToArray()) : null;
        }

        private static CloudBoundary ReadSmoothCurve(Curve curve, Vector3d normal, int samples)
        {
            double length = curve.GetDistanceAtParameter(curve.EndParam);
            if (!IsUsableLength(length))
                return null;
            Matrix3d toPlane = Matrix3d.WorldToPlane(normal);
            double elevation = curve.StartPoint.TransformBy(toPlane).Z;
            var points = new Point2d[samples];
            for (int index = 0; index < points.Length; index++)
            {
                Point3d point = curve.GetPointAtDist(length * index / samples).TransformBy(toPlane);
                if (Math.Abs(point.Z - elevation) > Math.Max(EdgeTolerance, length * 1e-8))
                    return null;
                points[index] = new Point2d(point.X, point.Y);
            }
            return new CloudBoundary(normal, elevation, points, Array.Empty<int>());
        }

        private static Point2d[] CircleVertices(CloudBoundary boundary, CloudSettings settings)
        {
            double requested = Math.Max(4, ArcLayout.Count(2 * Math.PI * boundary.Radius / settings.DrawingScale,
                settings.Minimum, settings.Maximum));
            if (!(requested <= MaximumVertices))
                return null;
            var points = new Point2d[(int)requested];
            Point2d center = boundary.Points[0];
            for (int index = 0; index < points.Length; index++)
            {
                double angle = 2 * Math.PI * index / points.Length;
                points[index] = center + new Vector2d(Math.Cos(angle), Math.Sin(angle)) * boundary.Radius;
            }
            return points;
        }

        private static Point2d[] PathVertices(CloudBoundary boundary, CloudSettings settings, out int winding)
        {
            winding = 0;
            Point2d[] path = boundary.Points;
            if (path.Length < 3 || path.Length > MaximumVertices)
                return null;

            var cumulative = new double[path.Length + 1];
            double twiceArea = 0;
            for (int index = 0; index < path.Length; index++)
            {
                Point2d next = path[(index + 1) % path.Length];
                cumulative[index + 1] = cumulative[index] + path[index].GetDistanceTo(next);
                Vector2d first = path[index] - path[0];
                Vector2d second = next - path[0];
                twiceArea += first.X * second.Y - first.Y * second.X;
            }
            double perimeter = cumulative[path.Length];
            if (!IsUsableLength(perimeter) || !(Math.Abs(twiceArea) > EdgeTolerance * perimeter) || double.IsInfinity(twiceArea))
                return null;
            winding = Math.Sign(twiceArea);

            int[] breaks = boundary.BreakIndices.Length > 0 ? boundary.BreakIndices : new[] { 0 };
            var starts = new double[breaks.Length + 1];
            var counts = new int[breaks.Length];
            starts[breaks.Length] = perimeter;
            for (int index = 0; index < breaks.Length; index++)
            {
                int first = breaks[index];
                if (first < 0 || first >= path.Length || (index == 0 ? first != 0 : first <= breaks[index - 1]))
                    return null;
                starts[index] = cumulative[first];
            }

            int total = 0;
            int longest = 0;
            for (int index = 0; index < breaks.Length; index++)
            {
                double length = starts[index + 1] - starts[index];
                if (!IsUsableLength(length))
                    return null;
                if (length > starts[longest + 1] - starts[longest])
                    longest = index;
                double requested = ArcLayout.Count(length / settings.DrawingScale, settings.Minimum, settings.Maximum);
                if (!(requested <= MaximumVertices - total))
                    return null;
                counts[index] = (int)requested;
                total += counts[index];
            }
            if (total < 4 && breaks.Length < 3)
            {
                counts[longest] += 4 - total;
                total = 4;
            }

            var points = new Point2d[total];
            int segment = 0;
            int offset = 0;
            for (int index = 0; index < breaks.Length; index++)
            {
                double length = starts[index + 1] - starts[index];
                for (int step = 0; step < counts[index]; step++)
                {
                    double distance = starts[index] + length * step / counts[index];
                    while (segment + 1 < path.Length && cumulative[segment + 1] <= distance)
                        segment++;
                    double width = cumulative[segment + 1] - cumulative[segment];
                    if (!IsUsableLength(width))
                        return null;
                    Point2d first = path[segment];
                    Point2d next = path[(segment + 1) % path.Length];
                    points[offset++] = first + (next - first) * ((distance - cumulative[segment]) / width);
                }
            }
            return points;
        }

        private static bool IsUsableLength(double length) => length > EdgeTolerance && !double.IsInfinity(length);
    }
}
