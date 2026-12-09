using System;
using Autodesk.AutoCAD.Geometry;

namespace YCloud
{
    internal readonly struct RectangleGripFrame
    {
        internal const int RectangleGripCount = 9;
        internal const int CenterGrip = 4;
        internal const int RevisionGrip = 9;
        internal const int LeaderEndGrip = 10;
        private const double EdgeTolerance = 1e-8;
        private const double RectangularTolerance = 1e-7;

        private readonly Point2d origin;
        private readonly Vector2d horizontal;
        private readonly Vector2d vertical;
        private readonly double width;
        private readonly double height;

        private RectangleGripFrame(Point2d origin, Vector2d horizontal, Vector2d vertical, double width, double height)
        {
            this.origin = origin;
            this.horizontal = horizontal;
            this.vertical = vertical;
            this.width = width;
            this.height = height;
        }

        internal static bool TryCreate(Point2d[] corners, out RectangleGripFrame frame)
        {
            frame = default;
            Vector2d bottom = corners[1] - corners[0];
            Vector2d left = corners[3] - corners[0];
            double width = bottom.Length;
            double height = left.Length;
            if (!(width > EdgeTolerance && height > EdgeTolerance) || double.IsInfinity(width) || double.IsInfinity(height))
                return false;

            Vector2d horizontal = bottom / width;
            Vector2d vertical = left / height;
            if (Math.Abs(horizontal.DotProduct(vertical)) > RectangularTolerance ||
                (corners[0] + bottom + left).GetDistanceTo(corners[2]) > Math.Max(width, height) * RectangularTolerance)
                return false;

            // 以较长的边确定方向，避免大坐标下短边的舍入误差串入另一条轴。
            double orientation = Math.Sign(horizontal.X * vertical.Y - horizontal.Y * vertical.X);
            if (width >= height)
                vertical = new Vector2d(-horizontal.Y * orientation, horizontal.X * orientation);
            else
                horizontal = new Vector2d(vertical.Y * orientation, -vertical.X * orientation);

            frame = new RectangleGripFrame(corners[0], horizontal, vertical, width, height);
            return true;
        }

        internal Point2d GripPoint(int index) => At(width * (index % 3) / 2, height * (index / 3) / 2);

        internal Point2d[] Resize(int index, Point2d target)
        {
            Vector2d offset = target - origin;
            double x = offset.DotProduct(horizontal);
            double y = offset.DotProduct(vertical);
            int column = index % 3;
            int row = index / 3;
            double left = column == 0 ? x : 0;
            double right = column == 2 ? x : width;
            double bottom = row == 0 ? y : 0;
            double top = row == 2 ? y : height;
            if (left > right)
                (left, right) = (right, left);
            if (bottom > top)
                (bottom, top) = (top, bottom);
            return new[] { At(left, bottom), At(right, bottom), At(right, top), At(left, top) };
        }

        private Point2d At(double x, double y) => origin + horizontal * x + vertical * y;
    }
}
