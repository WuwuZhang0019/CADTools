using System;
using System.Globalization;

namespace YCloud
{
    internal static class CloudPropertyValues
    {
        internal static readonly string[] Tags =
            { "轮廓样式", "比例", "云线图层", "引线图层", "整体图层", "修改版次", "版次", "第二行", "文字样式", "字高" };
        internal static bool IsCloudTag(string tag) => Array.IndexOf(Tags, tag) >= 0;

        internal static string Value(CloudSettings settings, string tag)
        {
            switch (tag)
            {
                case "轮廓样式": return settings.Calligraphy ? "手绘" : "普通";
                case "比例": return settings.DrawingScale.ToString("0.###############", CultureInfo.InvariantCulture);
                case "云线图层": return settings.CloudLayer;
                case "引线图层": return settings.MarkLayer;
                case "整体图层": return settings.OverallLayer;
                case "修改版次": return settings.Mark ? "是" : "否";
                case "版次": return settings.Revision;
                case "第二行": return settings.RevisionSecondLine;
                case "文字样式": return settings.Style;
                case "字高": return settings.Height.ToString("0.0##############", CultureInfo.InvariantCulture);
                default: throw new ArgumentOutOfRangeException(nameof(tag));
            }
        }

        internal static void SetValue(CloudSettings settings, string tag, string text)
        {
            string value = text.Trim();
            switch (tag)
            {
                case "轮廓样式":
                    if (value != "普通" && value != "手绘")
                        throw new ArgumentException("轮廓样式可填写“普通”或“手绘”。");
                    settings.Calligraphy = value == "手绘";
                    break;
                case "修改版次":
                    if (value != "是" && value != "否")
                        throw new ArgumentException("修改版次可填写“是”或“否”。");
                    settings.Mark = value == "是";
                    break;
                case "比例": settings.DrawingScale = Number(value, 0); break;
                case "字高": settings.Height = Number(value, 1); break;
                case "云线图层": settings.CloudLayer = value; break;
                case "引线图层": settings.MarkLayer = value; break;
                case "整体图层": settings.OverallLayer = value; break;
                case "版次": settings.Revision = value; break;
                case "第二行": settings.RevisionSecondLine = value; break;
                case "文字样式": settings.Style = value; break;
                default: throw new ArgumentOutOfRangeException(nameof(tag));
            }
        }

        private static double Number(string value, int decimals)
        {
            const NumberStyles format = NumberStyles.AllowDecimalPoint | NumberStyles.AllowLeadingSign;
            if ((!double.TryParse(value, format, CultureInfo.InvariantCulture, out double number) &&
                 !double.TryParse(value, format, CultureInfo.CurrentCulture, out number)) ||
                !(number > 0 && number <= CloudSettings.Limit) || number != Math.Round(number, decimals))
                throw new ArgumentException(decimals == 0 ? "比例须填 1 至 100000 的整数。" :
                    "字高须在 0.1 至 100000 之间，最多保留一位小数。");
            return number;
        }
    }
}
