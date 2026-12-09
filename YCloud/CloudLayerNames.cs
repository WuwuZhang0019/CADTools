using System;
using System.Globalization;

namespace YCloud
{
    // 一批包含轮廓层、标注层和块参照层。旧批次的块参照与轮廓可共用一层。
    internal sealed class CloudLayerNames
    {
        internal const string DefaultCloud = "DIM_MODI-P", DefaultMark = "DIM_MODI-Y";
        internal const int Limit = 255;
        internal readonly string Cloud, Mark, Overall, RequestedCloud, RequestedMark, RequestedOverall;
        internal CloudLayerNames(string cloud, string mark, string requestedCloud, string requestedMark,
            string overall = null, string requestedOverall = null)
        {
            Cloud = cloud;
            Mark = mark;
            RequestedCloud = requestedCloud;
            RequestedMark = requestedMark;
            Overall = overall ?? cloud;
            RequestedOverall = requestedOverall ?? requestedCloud;
        }

        private static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
        private bool Matches(string cloud, string mark, string overall) =>
            (Same(cloud, Cloud) || Same(cloud, RequestedCloud)) &&
            (Same(mark, Mark) || Same(mark, RequestedMark)) &&
            (Same(overall, Overall) || Same(overall, RequestedOverall));

        internal static string ForDate(string name, DateTime date) =>
            WithSuffix(WithoutDate(name, out _), "-" + date.ToString("yyyyMMdd", CultureInfo.InvariantCulture));

        private static string WithoutDate(string name, out string suffix)
        {
            int index = name.Length - 9;
            if (index > 0 && name[index] == '-' &&
                DateTime.TryParseExact(name.Substring(index + 1), "yyyyMMdd", CultureInfo.InvariantCulture,
                    DateTimeStyles.None, out _))
            {
                suffix = name.Substring(index);
                return name.Substring(0, index);
            }
            suffix = string.Empty;
            return name;
        }

        private static string WithSuffix(string stem, string suffix)
        {
            int length = Math.Min(stem.Length, Limit - suffix.Length);
            if (length > 0 && char.IsHighSurrogate(stem[length - 1])) length--;
            return stem.Substring(0, length) + suffix;
        }

        internal static CloudLayerNames Resolve(string cloud, string mark, Func<string, CloudLayerNames> bound,
            Func<string, bool> exists, Func<string, bool> alreadyUsed = null, string overall = null)
        {
            if (string.IsNullOrEmpty(overall)) overall = cloud;
            bool sharedOverall = Same(cloud, overall);
            var c = bound(cloud);
            var m = bound(mark);
            var o = sharedOverall ? c : bound(overall);
            if (c != null && c.Matches(cloud, mark, overall)) return c;
            if (m != null && m.Matches(cloud, mark, overall)) return m;
            if (o != null && o.Matches(cloud, mark, overall)) return o;

            // 只改一个默认名时，不占用其余批次的默认层。共用自定义名时也给新批次分配独立的另一层。
            bool defaultCloud = Same(WithoutDate(cloud, out _), DefaultCloud);
            bool defaultMark = Same(WithoutDate(mark, out _), DefaultMark);
            bool deriveCloud = c != null || (defaultCloud && !defaultMark) || alreadyUsed?.Invoke(cloud) == true;
            bool deriveMark = m != null || (defaultMark && !defaultCloud) || alreadyUsed?.Invoke(mark) == true;
            string FreeName(string nameBase, string role, string occupied1 = null, string occupied2 = null)
            {
                string stem = WithoutDate(nameBase, out string date);
                for (int i = 1; ; i++)
                {
                    string suffix = role + (i == 1 ? "" : "-" + i.ToString(CultureInfo.InvariantCulture));
                    string name = WithSuffix(stem, suffix + date);
                    if (Same(name, cloud) || Same(name, mark) || Same(name, overall) ||
                        Same(name, occupied1) || Same(name, occupied2)) continue;
                    if (!exists(name) || bound(name)?.Matches(cloud, mark, overall) == true) return name;
                }
            }
            string cloudName = deriveCloud ? FreeName(mark, "-P") : cloud;
            string markName = deriveMark ? FreeName(cloud, "-Y", cloudName) : mark;
            string overallName = overall;
            if (sharedOverall)
                overallName = cloudName;
            else if (o != null || alreadyUsed?.Invoke(overall) == true)
                overallName = FreeName(overall, "-组", cloudName, markName);
            // 派生层可能已被 CAD 重命名；保留记录中的整批关联。
            var found = bound(cloudName) ?? bound(markName) ?? bound(overallName);
            if (found != null && found.Matches(cloud, mark, overall)) return found;
            return new CloudLayerNames(cloudName, markName, cloud, mark, overallName, overall);
        }
    }
}
