using System;
using System.Globalization;
using System.Linq;
using Microsoft.Win32;

namespace YCloud
{
    internal enum CloudMode : short { Rectangle, Circle, Pick }

    internal sealed class CloudSettings
    {
        private const string RegistryPath = CloudNames.RegistryPath;
        private const string RegistryValue = "RectangleSettingsV1";
        private const double AutomaticArcLength = 100;
        internal const double Limit = 100000;
        internal const int LayerNameLimit = 255;
        internal const int RevisionLineLimit = 64;
        internal const string ReferenceLayer = "DIM_MODI-YCLOUD";
        internal const string DefaultCloudLayer = "DIM_MODI-P";
        internal const string DefaultMarkLayer = "DIM_MODI-Y";
        internal double Minimum = 5;
        internal double Maximum = 15;
        internal double Height = 20;
        internal double DrawingScale = 20;
        internal CloudMode Mode;
        internal bool Calligraphy;
        internal bool Mark = true;
        internal string Revision = "1";
        internal string RevisionSecondLine = string.Empty;
        // 图纸属性，随单条云线保存。
        internal DateTime? DrawnDate;
        internal string Style = "_TCH_LABEL";
        internal string CloudLayer = DefaultCloudLayer;
        internal string MarkLayer = DefaultMarkLayer;

        internal bool IsValid => GetInputError() == null;
        internal CloudSettings Copy() => (CloudSettings)MemberwiseClone();

        internal string GetInputError()
        {
            if (!InRange(Minimum) || !InRange(Maximum) || Minimum > Maximum || !InRange(Height) ||
                !InRange(DrawingScale) || (Mark && string.IsNullOrWhiteSpace(Revision)) ||
                (Revision?.Length ?? 0) > RevisionLineLimit || (RevisionSecondLine?.Length ?? 0) > RevisionLineLimit ||
                string.IsNullOrWhiteSpace(Style))
                return "请检查比例、字高和版次。";
            if (string.IsNullOrWhiteSpace(CloudLayer) || string.IsNullOrWhiteSpace(MarkLayer) ||
                CloudLayer.Length > LayerNameLimit || MarkLayer.Length > LayerNameLimit)
                return "请为云线和引线分别填写有效的图层名。";
            if (string.Equals(CloudLayer, MarkLayer, StringComparison.OrdinalIgnoreCase))
                return "云线和引线需要使用不同的图层名，以便分别控制打印。";
            if (IsContainerLayer(CloudLayer) || IsContainerLayer(MarkLayer))
                return $"图层 0 和 {ReferenceLayer} 用于块参照及其图层继承，请另填云线和引线的图层名。";
            return null;
        }

        private static bool IsContainerLayer(string name) =>
            name == "0" || string.Equals(name, ReferenceLayer, StringComparison.OrdinalIgnoreCase);

        private static bool InRange(double value) => value >= 0.001 && value <= Limit;

        internal void UseAutomaticArcs()
        {
            Minimum = Maximum = AutomaticArcLength;
        }

        internal static CloudSettings Read()
        {
            try
            {
                using (var key = Registry.CurrentUser.OpenSubKey(RegistryPath))
                {
                    if (!(key?.GetValue(RegistryValue) is string[] data) || data.Length is not (8 or 9 or 11 or 12))
                        return new CloudSettings();
                    var result = new CloudSettings
                    {
                        Minimum = Parse(data[0]),
                        Maximum = Parse(data[1]),
                        Height = Parse(data[2]),
                        DrawingScale = Parse(data[3]),
                        Calligraphy = data[4] == "1",
                        Mark = data[5] == "1",
                        Revision = data[6],
                        Style = data[7],
                        Mode = data.Length >= 9 && Enum.TryParse(data[8], out CloudMode mode) && Enum.IsDefined(typeof(CloudMode), mode)
                            ? mode : CloudMode.Rectangle,
                        CloudLayer = data.Length >= 11 ? data[9] : DefaultCloudLayer,
                        MarkLayer = data.Length >= 11 ? data[10] : DefaultMarkLayer,
                        RevisionSecondLine = data.Length == 12 ? data[11] : string.Empty
                    };
                    if (string.Equals(result.CloudLayer, "YCLOUD-PRINT", StringComparison.OrdinalIgnoreCase) &&
                        !string.Equals(result.MarkLayer, DefaultCloudLayer, StringComparison.OrdinalIgnoreCase))
                        result.CloudLayer = DefaultCloudLayer;
                    if ((string.Equals(result.MarkLayer, "YCLOUD-NOPLOT", StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(result.MarkLayer, "DIM_MODI", StringComparison.OrdinalIgnoreCase)) &&
                        !string.Equals(result.CloudLayer, DefaultMarkLayer, StringComparison.OrdinalIgnoreCase))
                        result.MarkLayer = DefaultMarkLayer;
                    return result.IsValid ? result : new CloudSettings();
                }
            }
            catch (Exception error) when (error is FormatException || error is OverflowException ||
                error is UnauthorizedAccessException || error is System.Security.SecurityException ||
                error is System.IO.IOException)
            {
                return new CloudSettings();
            }
        }

        internal void Save()
        {
            string[] data = new[]
            {
                Format(Minimum), Format(Maximum), Format(Height), Format(DrawingScale),
                Calligraphy ? "1" : "0", Mark ? "1" : "0", Revision, Style, Mode.ToString(), CloudLayer, MarkLayer
            };
            if (!string.IsNullOrEmpty(RevisionSecondLine))
                data = data.Concat(new[] { RevisionSecondLine }).ToArray();
            using (var key = Registry.CurrentUser.CreateSubKey(RegistryPath))
            {
                if (key.GetValue(RegistryValue) is string[] previous && data.SequenceEqual(previous))
                    return;
                key.SetValue(RegistryValue, data, RegistryValueKind.MultiString);
            }
        }

        private static string Format(double value) => value.ToString("R", CultureInfo.InvariantCulture);
        private static double Parse(string value) => double.Parse(value, CultureInfo.InvariantCulture);
    }
}
