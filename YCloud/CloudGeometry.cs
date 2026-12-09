using System;
using System.Globalization;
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
        internal Entity[] Entities { get; }

        internal RevisionMark(Database database, Polyline cloud, int[] corners, Point3d point,
            CloudSettings settings, ObjectId style)
        {
            var toPlane = Matrix3d.WorldToPlane(cloud.Normal);
            var toWorld = Matrix3d.PlaneToWorld(cloud.Normal);
            Point3d cursor = point.TransformBy(toPlane);
            var center = new Point3d(cursor.X, cursor.Y, cloud.Elevation);
            double height = settings.Height * settings.DrawingScale;
            var leader = new Line();
            var frame = new Polyline(4);
            var text = new MText();
            var date = settings.DrawnDate.HasValue ? new MText() : null;
            Entities = date == null ? new Entity[] { leader, frame, text } : new Entity[] { leader, frame, text, date };
            try
            {
                foreach (Entity entity in Entities)
                    entity.SetDatabaseDefaults(database);

                text.TextStyleId = style;
                text.TextHeight = height;
                text.Width = 0; // 保留用户指定的分行，不按列宽自动折行。
                text.Attachment = AttachmentPoint.MiddleCenter;
                text.Location = center;
                string contents = EscapeText(settings.Revision);
                if (!string.IsNullOrWhiteSpace(settings.RevisionSecondLine))
                    contents += @"\P" + EscapeText(settings.RevisionSecondLine);
                text.Contents = contents;

                double halfWidth = Math.Max(height, text.ActualWidth) / 2 + 0.35 * height;
                double halfHeight = Math.Max(height, text.ActualHeight) / 2 + 0.25 * height;
                var halfSize = new Vector3d(halfWidth, halfHeight, 0);
                Point2d[] vertices = CloudGeometry.RectangularCorners(center - halfSize, center + halfSize);
                for (int index = 0; index < vertices.Length; index++)
                    frame.AddVertexAt(index, vertices[index], 0, 0, 0);
                frame.Closed = true;
                frame.Elevation = center.Z;
                frame.TransformBy(toWorld);
                text.TransformBy(toWorld);

                if (date != null)
                {
                    date.TextStyleId = style;
                    date.TextHeight = height * 0.75;
                    date.Width = 0;
                    date.Attachment = AttachmentPoint.BottomLeft;
                    date.Contents = settings.DrawnDate.Value.ToString("yyyy.M.d", CultureInfo.InvariantCulture);
                    date.TransformBy(toWorld);
                }
                var placement = RevisionPlacement.Plan(cloud, corners, frame, date, default);
                leader.StartPoint = placement.Start;
                leader.EndPoint = placement.End;
                if (date != null)
                    date.Location += placement.DateOffset;
            }
            catch
            {
                Dispose();
                throw;
            }
        }

        private static string EscapeText(string line) =>
            line.Replace(@"\", @"\\").Replace("{", @"\{").Replace("}", @"\}");

        public void Dispose()
        {
            foreach (Entity entity in Entities)
                entity.Dispose();
        }
    }
}
