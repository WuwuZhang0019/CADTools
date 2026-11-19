using System;
using System.Drawing;
using System.Windows.Forms;

namespace YCloud
{
    internal sealed class SettingsForm : Form
    {
        private readonly NumericUpDown height = Number();
        private readonly NumericUpDown scale = Number();
        private readonly RadioButton calligraphy = ModeOption("手绘");
        private readonly CheckBox mark = new CheckBox { Text = "修改版次", AutoSize = true, Margin = new Padding(3, 1, 3, 1) };
        private readonly TextBox revision = new TextBox { MaxLength = 64 };
        private readonly ComboBox style = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly TextBox cloudLayer = new TextBox { MaxLength = CloudSettings.LayerNameLimit, AccessibleName = "云线图层" };
        private readonly TextBox markLayer = new TextBox { MaxLength = CloudSettings.LayerNameLimit, AccessibleName = "引线图层" };
        private readonly bool editing;
        private readonly double originalMinimum;
        private readonly double originalMaximum;

        internal CloudMode Mode { get; private set; }
        internal event EventHandler ModeChanged;

        internal SettingsForm(CloudSettings settings, string[] styles, string currentStyle, bool edit,
            Func<CloudSettings, string> validate = null)
        {
            editing = edit;
            originalMinimum = settings.Minimum;
            originalMaximum = settings.Maximum;
            Mode = settings.Mode;
            string version = typeof(SettingsForm).Assembly.GetName().Version.ToString(3);
            Text = edit ? $"编辑修订云线 {version}" : $"修订云线 {version}";
            AutoScaleDimensions = new SizeF(96, 96);
            AutoScaleMode = AutoScaleMode.Dpi;
            Font = SystemFonts.MessageBoxFont;
            FormBorderStyle = FormBorderStyle.FixedToolWindow;
            StartPosition = FormStartPosition.CenterParent;
            ShowInTaskbar = false;
            ClientSize = new Size(464, edit ? 195 : 225);

            var grid = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 2,
                RowCount = edit ? 2 : 3,
                Padding = new Padding(8)
            };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 49));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 51));
            int fieldsRow = edit ? 0 : 1;
            if (!edit)
                grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            grid.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            Controls.Add(grid);

            if (!edit)
            {
                var help = new Label { Text = ModeHint(Mode), AutoSize = true, Margin = new Padding(4, 6, 4, 2) };
                var selector = new FlowLayoutPanel
                {
                    AutoSize = true,
                    AutoSizeMode = AutoSizeMode.GrowAndShrink,
                    Anchor = AnchorStyles.Left,
                    WrapContents = false,
                    Margin = new Padding(0, 0, 0, 4)
                };
                AddModeButton(selector, "矩形云线", CloudMode.Rectangle, help);
                AddModeButton(selector, "圆形云线", CloudMode.Circle, help);
                AddModeButton(selector, "拾取生成", CloudMode.Pick, help);
                grid.Controls.Add(selector, 0, 0);
                grid.SetColumnSpan(selector, 2);
                grid.Controls.Add(help, 0, fieldsRow + 1);
                grid.SetColumnSpan(help, 2);
            }

            var outline = AddSection(grid, "云线轮廓", 0, fieldsRow);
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
            AddField(outline, 1, FieldLabel("出图比例 1∶"), scale);
            AddField(outline, 3, FieldLabel("云线图层"), cloudLayer);

            var annotation = AddSection(grid, "版次标注", 1, fieldsRow);
            AddField(annotation, 0, mark, revision);
            AddField(annotation, 1, FieldLabel("文字样式"), style);
            AddField(annotation, 2, FieldLabel("字高"), height);
            AddField(annotation, 3, FieldLabel("引线图层"), markLayer);
            revision.AccessibleName = "版次";

            scale.Value = (decimal)settings.DrawingScale;
            height.Value = (decimal)settings.Height;
            normal.Checked = !settings.Calligraphy;
            calligraphy.Checked = settings.Calligraphy;
            revision.Text = settings.Revision;
            cloudLayer.Text = settings.CloudLayer;
            markLayer.Text = settings.MarkLayer;
            style.Items.AddRange(styles);
            int existingStyle = Array.FindIndex(styles, name =>
                string.Equals(name, settings.Style, StringComparison.OrdinalIgnoreCase));
            style.SelectedItem = existingStyle >= 0 ? styles[existingStyle] : currentStyle;
            mark.CheckedChanged += (_, __) => UpdateMarkFields();
            mark.Checked = settings.Mark;
            UpdateMarkFields();

            if (edit)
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

        internal CloudSettings ReadSettings()
        {
            var settings = new CloudSettings
            {
                Mode = Mode,
                Minimum = originalMinimum,
                Maximum = originalMaximum,
                Height = (double)height.Value,
                DrawingScale = (double)scale.Value,
                Calligraphy = calligraphy.Checked,
                Mark = mark.Checked,
                Revision = revision.Text.Trim(),
                Style = (string)style.SelectedItem ?? "Standard",
                CloudLayer = cloudLayer.Text.Trim(),
                MarkLayer = markLayer.Text.Trim()
            };
            if (!editing)
                settings.UseAutomaticArcs();
            return settings;
        }

        private void AddModeButton(FlowLayoutPanel selector, string text, CloudMode mode, Label help)
        {
            var button = new RadioButton
            {
                Appearance = Appearance.Button,
                Text = text,
                TextAlign = ContentAlignment.MiddleCenter,
                AutoSize = true,
                Padding = new Padding(6, 0, 6, 0),
                Checked = Mode == mode
            };
            button.CheckedChanged += (_, __) =>
            {
                if (!button.Checked || Mode == mode)
                    return;

                Mode = mode;
                help.Text = ModeHint(mode);
                ModeChanged?.Invoke(this, EventArgs.Empty);
            };
            selector.Controls.Add(button);
        }

        private static string ModeHint(CloudMode mode)
        {
            switch (mode)
            {
                case CloudMode.Rectangle:
                    return "点两个对角绘制。按 Esc 结束。";
                case CloudMode.Circle:
                    return "点圆心，再确定半径。按 Esc 结束。";
                case CloudMode.Pick:
                    return "点选已有的闭合对象。按 Esc 结束。";
                default:
                    return "按 Esc 结束。";
            }
        }

        private void UpdateMarkFields()
        {
            revision.Enabled = style.Enabled = height.Enabled = mark.Checked;
        }

        private static NumericUpDown Number() => new NumericUpDown
        {
            Minimum = 0.001m,
            Maximum = (decimal)CloudSettings.Limit,
            DecimalPlaces = 3,
            Increment = 1,
            TextAlign = HorizontalAlignment.Right
        };

        private static TableLayoutPanel AddSection(TableLayoutPanel grid, string title, int column, int row)
        {
            var group = new GroupBox { Text = title, Dock = DockStyle.Fill, Padding = new Padding(6, 3, 6, 4) };
            var fields = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 4 };
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            fields.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int index = 0; index < fields.RowCount; index++)
                fields.RowStyles.Add(new RowStyle(SizeType.Percent, 100f / fields.RowCount));
            grid.Controls.Add(group, column, row);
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
