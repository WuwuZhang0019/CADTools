using System;
using System.Globalization;

namespace YCloud
{
    // 一批包含一个可打印的轮廓层和一个不打印的标注层。同一对输入在同一图纸中应始终复用。
    internal sealed class CloudLayerNames
    {
        internal const string DefaultCloud = "DIM_MODI-P", DefaultMark = "DIM_MODI-Y";
        internal const int Limit = 255;
        internal readonly string Cloud, Mark, RequestedCloud, RequestedMark;
        internal CloudLayerNames(string cloud, string mark, string requestedCloud, string requestedMark)
        {
            Cloud = cloud;
            Mark = mark;
            RequestedCloud = requestedCloud;
            RequestedMark = requestedMark;
        }

        private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
        private bool Matches(string cloud, string mark) =>
            (Same(cloud, Cloud) || Same(cloud, RequestedCloud)) && (Same(mark, Mark) || Same(mark, RequestedMark));

        internal static CloudLayerNames Resolve(string cloud, string mark, Func<string, CloudLayerNames> bound,
            Func<string, bool> exists, Func<string, bool> alreadyUsed = null)
        {
            var c = bound(cloud);
            var m = bound(mark);
            if (c != null && c.Matches(cloud, mark)) return c;
            if (m != null && m.Matches(cloud, mark)) return m;

            // 只改一个默认名时，不占用其余批次的默认层。共用自定义名时也给新批次分配独立的另一层。
            bool deriveCloud = c != null || (Same(cloud, DefaultCloud) && !Same(mark, DefaultMark)) || alreadyUsed?.Invoke(cloud) == true;
            bool deriveMark = m != null || (Same(mark, DefaultMark) && !Same(cloud, DefaultCloud)) || alreadyUsed?.Invoke(mark) == true;
            string FreeName(string stem, string role)
            {
                for (int i = 1; ; i++)
                {
                    string suffix = role + (i == 1 ? "" : "-" + i.ToString(CultureInfo.InvariantCulture));
                    int length = Math.Min(stem.Length, Limit - suffix.Length);
                    if (length > 0 && char.IsHighSurrogate(stem[length - 1])) length--;
                    string name = stem.Substring(0, length) + suffix;
                    if (Same(name, cloud) || Same(name, mark)) continue;
                    if (!exists(name) || bound(name)?.Matches(cloud, mark) == true) return name;
                }
            }
            string cloudName = deriveCloud ? FreeName(mark, "-P") : cloud;
            string markName = deriveMark ? FreeName(cloud, "-Y") : mark;
            // 派生层的另一端可能已被 CAD 重命名；保留记录中的配对，不重绑旧层。
            var found = bound(cloudName) ?? bound(markName);
            if (found != null && found.Matches(cloud, mark)) return found;
            return new CloudLayerNames(cloudName, markName, cloud, mark);
        }
    }
}
