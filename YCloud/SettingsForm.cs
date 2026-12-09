using System;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;

namespace YCloud
{
    internal sealed class SettingsForm : Form
    {
        private readonly NumericUpDown height = Number("字高", 1, 0.1m, 86);
        private readonly NumericUpDown scale = Number("比例", 0, 1m, 70);
        private readonly RadioButton calligraphy = ModeOption("手绘");
        private readonly CheckBox mark = new CheckBox { Text = "修改版次", AutoSize = true, Margin = new Padding(3, 1, 3, 1) };
        private readonly TextBox revision = new TextBox { MaxLength = CloudSettings.RevisionLineLimit, AccessibleName = "版次" };
        private readonly TextBox revisionSecondLine = new TextBox { MaxLength = CloudSettings.RevisionLineLimit, AccessibleName = "版次第二行" };
        private readonly ComboBox style = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly TextBox cloudLayer = new TextBox { MaxLength = CloudSettings.LayerNameLimit, AccessibleName = "云线图层" };
        private readonly TextBox markLayer = new TextBox { MaxLength = CloudSettings.LayerNameLimit, AccessibleName = "引线图层" };
        private readonly TextBox overallLayer = new TextBox { MaxLength = CloudSettings.LayerNameLimit, AccessibleName = "整体图层" };
        private readonly bool editing;
        private readonly double originalMinimum;
        private readonly double originalMaximum;

        internal CloudMode Mode { get; private set; }
        internal event EventHandler ModeChanged;
        internal event EventHandler PreviewSettingsChanged;

        internal SettingsForm(CloudSettings settings, string[] styles, string currentStyle, bool edit,
            Func<CloudSettings, string> validate = null)
        {
            editing = edit;
            originalMinimum = settings.Minimum;
            originalMaximum = settings.Maximum;
            Mode = settings.Mode;
            string version = typeof(SettingsForm).Assembly.GetName().Version.ToString(3);
            Text = edit ? $"编辑修订云线 {version}" : string.Empty;
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = SystemFonts.MessageBoxFont;
            FormBorderStyle = FormBorderStyle.FixedToolWindow;
            StartPosition = FormStartPosition.CenterParent;
            ShowInTaskbar = false;
            ClientSize = new Size(520, edit ? 258 : 210);

            var grid = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 2,
                RowCount = edit ? 2 : 1,
                Padding = new Padding(8, edit ? 8 : 0, 8, 8)
            };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 46));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 54));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            if (edit)
                grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(grid);

            var outline = AddSection(grid, "云线轮廓", 0, 7);
            var normal = ModeOption("普通");
            var modes = new FlowLayoutPanel
            {
                AutoSize = true,
                Anchor = AnchorStyles.Left,
                WrapContents = false,
                Margin = new Padding(3, 0, 3, 0)
            };
            modes.Controls.Add(normal);
            modes.Controls.Add(calligraphy);
            outline.Controls.Add(modes, 0, 0);
            outline.SetColumnSpan(modes, 2);
            AddLayerField(outline, 1, cloudLayer);
            AddLayerField(outline, 3, markLayer);
            AddLayerField(outline, 5, overallLayer);

            var annotation = AddSection(grid, "版次标注", 1, 5);
            AddField(annotation, 0, mark, revision);
            AddField(annotation, 1, FieldLabel("第二行"), revisionSecondLine);
            AddField(annotation, 2, FieldLabel("文字样式"), style);
            var sizes = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Anchor = AnchorStyles.Left,
                Margin = Padding.Empty };
            sizes.Controls.Add(FieldLabel("比例 1∶"));
            sizes.Controls.Add(scale);
            sizes.Controls.Add(FieldLabel("字高"));
            sizes.Controls.Add(height);
            foreach (Control control in sizes.Controls)
                control.Margin = control is Label ? new Padding(3, 4, 2, 1) : new Padding(0, 0, 5, 0);
            annotation.Controls.Add(sizes, 0, 3);
            annotation.SetColumnSpan(sizes, 2);

            scale.Value = (decimal)settings.DrawingScale;
            height.Value = (decimal)settings.Height;
            normal.Checked = !settings.Calligraphy;
            calligraphy.Checked = settings.Calligraphy;
            revision.Text = settings.Revision;
            revisionSecondLine.Text = settings.RevisionSecondLine;
            cloudLayer.Text = settings.CloudLayer;
            markLayer.Text = settings.MarkLayer;
            overallLayer.Text = settings.OverallLayer;
            style.Items.AddRange(styles);
            int existingStyle = Array.FindIndex(styles, name =>
                string.Equals(name, settings.Style, StringComparison.OrdinalIgnoreCase));
            style.SelectedItem = existingStyle >= 0 ? styles[existingStyle] : currentStyle;
            mark.CheckedChanged += (_, __) => UpdateMarkFields();
            mark.Checked = settings.Mark;
            UpdateMarkFields();

            if (!edit)
            {
                void NotifyPreview(object sender, EventArgs args) => PreviewSettingsChanged?.Invoke(this, EventArgs.Empty);
                mark.CheckedChanged += NotifyPreview;
                revision.TextChanged += NotifyPreview;
                revisionSecondLine.TextChanged += NotifyPreview;
                style.SelectedIndexChanged += NotifyPreview;
                height.TextChanged += NotifyPreview;
                scale.TextChanged += NotifyPreview;
                calligraphy.CheckedChanged += NotifyPreview;

                var selector = new FlowLayoutPanel
                {
                    AutoSize = true,
                    AutoSizeMode = AutoSizeMode.GrowAndShrink,
                    Anchor = AnchorStyles.Left,
                    WrapContents = false,
                    Margin = Padding.Empty
                };
                AddModeButton(selector, "矩形云线", CloudMode.Rectangle);
                AddModeButton(selector, "圆形云线", CloudMode.Circle);
                AddModeButton(selector, "拾取生成", CloudMode.Pick);
                annotation.Controls.Add(selector, 0, 4);
                annotation.SetColumnSpan(selector, 2);
            }
            else
            {
                var accept = new Button { Text = "应用", AutoSize = true };
                var cancel = new Button { Text = "取消", AutoSize = true, DialogResult = DialogResult.Cancel };
                var buttons = new FlowLayoutPanel { Anchor = AnchorStyles.Right, AutoSize = true, WrapContents = false };
                buttons.Controls.Add(accept);
                buttons.Controls.Add(cancel);
                grid.Controls.Add(buttons, 0, 1);
                grid.SetColumnSpan(buttons, 2);
                AcceptButton = accept;
                CancelButton = cancel;
                accept.Click += (_, __) =>
                {
                    CloudSettings values = ReadSettings();
                    string error = validate == null ? values.GetInputError() : validate(values);
                    if (error == null)
                        DialogResult = DialogResult.OK;
                    else
                        MessageBox.Show(this, error, Text);
                };
            }
        }

        internal CloudSettings ReadSettings() => ReadSettings((double)scale.Value, (double)height.Value);

        // 读取正在输入的文本。NumericUpDown.Value 可能在输入尚未结束时自动格式化编辑框。
        internal bool TryReadPreviewSettings(out CloudSettings settings)
        {
            settings = null;
            if (!TryReadNumber(scale, out double scaleValue) || !TryReadNumber(height, out double heightValue))
                return false;
            settings = ReadSettings(scaleValue, heightValue);
            return true;
        }

        private static bool TryReadNumber(NumericUpDown input, out double value)
        {
            value = 0;
            if (!decimal.TryParse(input.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out decimal number) ||
                number < input.Minimum || number > input.Maximum || decimal.Round(number, input.DecimalPlaces) != number)
                return false;
            value = (double)number;
            return true;
        }

        private CloudSettings ReadSettings(double scaleValue, double heightValue)
        {
            var settings = new CloudSettings
            {
                Mode = Mode,
                Minimum = originalMinimum,
                Maximum = originalMaximum,
                Height = heightValue,
                DrawingScale = scaleValue,
                Calligraphy = calligraphy.Checked,
                Mark = mark.Checked,
                Revision = revision.Text.Trim(),
                RevisionSecondLine = revisionSecondLine.Text.Trim(),
                Style = (string)style.SelectedItem ?? "Standard",
                CloudLayer = cloudLayer.Text.Trim(),
                MarkLayer = markLayer.Text.Trim(),
                OverallLayer = overallLayer.Text.Trim()
            };
            if (!editing)
                settings.UseAutomaticArcs();
            return settings;
        }

        private void AddModeButton(FlowLayoutPanel selector, string text, CloudMode mode)
        {
            var button = new RadioButton
            {
                Appearance = Appearance.Button,
                Text = text,
                TextAlign = ContentAlignment.MiddleCenter,
                AutoSize = true,
                Padding = new Padding(1, 0, 1, 0),
                Margin = new Padding(2, 1, 2, 1),
                Checked = Mode == mode
            };
            button.CheckedChanged += (_, __) =>
            {
                if (!button.Checked || Mode == mode)
                    return;

                Mode = mode;
                ModeChanged?.Invoke(this, EventArgs.Empty);
            };
            selector.Controls.Add(button);
        }

        private void UpdateMarkFields()
        {
            revision.Enabled = revisionSecondLine.Enabled = style.Enabled = height.Enabled = mark.Checked;
        }

        private static NumericUpDown Number(string label, int decimalPlaces, decimal increment, int width) => new NumericUpDown
        {
            AccessibleName = label,
            Minimum = 0.001m,
            Maximum = (decimal)CloudSettings.Limit,
            DecimalPlaces = decimalPlaces,
            Increment = increment,
            TextAlign = HorizontalAlignment.Left,
            Width = width
        };

        private static void AddLayerField(TableLayoutPanel grid, int row, TextBox input)
        {
            var label = FieldLabel(input.AccessibleName);
            label.Anchor = AnchorStyles.Left | AnchorStyles.Bottom;
            label.Margin = new Padding(3, 0, 3, 0);
            input.Anchor = AnchorStyles.Left | AnchorStyles.Right | AnchorStyles.Top;
            input.Margin = new Padding(3, 1, 3, 2);
            grid.Controls.Add(label, 0, row);
            grid.Controls.Add(input, 0, row + 1);
            grid.SetColumnSpan(label, 2);
            grid.SetColumnSpan(input, 2);
        }

        private static TableLayoutPanel AddSection(TableLayoutPanel grid, string title, int column, int rows)
        {
            var group = new GroupBox { Text = title, Dock = DockStyle.Fill, Padding = new Padding(6, 3, 6, 4) };
            var fields = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = rows };
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int index = 0; index < fields.RowCount; index++)
                fields.RowStyles.Add(new RowStyle(SizeType.Percent, 100f / fields.RowCount));
            grid.Controls.Add(group, column, 0);
            group.Controls.Add(fields);
            return fields;
        }

        private static Label FieldLabel(string text) => new Label { Text = text, AutoSize = true };

        private static RadioButton ModeOption(string text) => new RadioButton
        {
            Text = text,
            AutoSize = true,
            Margin = new Padding(3, 0, 8, 0)
        };

        private static void AddField(TableLayoutPanel grid, int row, Control label, Control control)
        {
            label.Anchor = AnchorStyles.Left;
            control.Anchor = AnchorStyles.Left | AnchorStyles.Right;
            grid.Controls.Add(label, 0, row);
            grid.Controls.Add(control, 1, row);
        }
    }
}
