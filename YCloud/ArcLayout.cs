using System;

namespace YCloud
{
    internal static class ArcLayout
    {
        private const double Angle = 100 * Math.PI / 180;
        private static readonly double ArcToChord = Angle / (2 * Math.Sin(Angle / 2));
        internal static readonly double Bulge = Math.Tan(Angle / 4);

        internal static double Count(double length, double minimum, double maximum)
        {
            double arcLength = length * ArcToChord;
            double lower = Math.Max(1, Math.Ceiling(arcLength / maximum));
            double upper = Math.Floor(arcLength / minimum);
            double target = Math.Max(1, Math.Round(arcLength / ((minimum + maximum) / 2)));
            return lower <= upper ? Math.Min(upper, Math.Max(lower, target)) : target;
        }
    }
}
