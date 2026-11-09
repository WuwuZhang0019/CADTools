using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using ZYF.autoCAD.Services;

namespace ZYF.autoCAD.UI
{
    public class AboutForm : Form
    {
        public AboutForm()
        {
            Text = "关于张裕锋工具集";
            StartPosition = FormStartPosition.CenterScreen;
            MinimizeBox = false;
            MaximizeBox = false;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            ClientSize = new Size(500, 360);

            var title = new Label
            {
                AutoSize = false,
                Font = new Font(Font.FontFamily, 14f, FontStyle.Bold),
                Location = new Point(18, 18),
                Size = new Size(450, 32),
                Text = "张裕锋工具集"
            };

            var summary = new LinkLabel
            {
                AutoSize = false,
                Location = new Point(18, 58),
                Size = new Size(462, 210),
                LinkArea = new LinkArea(0, 0)
            };

            UpdateSummary(summary);
            summary.LinkClicked += (sender, args) =>
            {
                try
                {
                    string directory = Path.GetDirectoryName(typeof(AboutForm).Assembly.Location);
                    if (!Directory.Exists(directory))
                    {
                        MessageBox.Show(this, "插件所在文件夹不存在。", "打开文件夹", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                        return;
                    }

                    Process.Start(new ProcessStartInfo
                    {
                        FileName = directory,
                        UseShellExecute = true
                    });
                }
                catch (Exception ex)
                {
                    MessageBox.Show(this, $"无法打开插件所在文件夹：{ex.Message}", "打开文件夹", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            };

            var checkButton = new Button
            {
                Location = new Point(74, 296),
                Size = new Size(90, 32),
                Text = "下载更新"
            };
            checkButton.Click += (sender, args) =>
            {
                Cursor oldCursor = Cursor.Current;
                try
                {
                    Cursor.Current = Cursors.WaitCursor;
                    UpdateCheckResult result = UpdateService.CheckForUpdatesAsync(isManual: true).GetAwaiter().GetResult();
                    UpdateSummary(summary);
                    UpdateService.ShowManualResult(result);
                }
                finally
                {
                    Cursor.Current = oldCursor;
                }
            };

            var websiteButton = new Button
            {
                Location = new Point(176, 296),
                Size = new Size(90, 32),
                Text = "打开官网"
            };
            websiteButton.Click += (sender, args) => UpdateService.OpenUrl(UpdateService.HomepageUrl);

            var uninstallButton = new Button
            {
                Location = new Point(278, 296),
                Size = new Size(90, 32),
                Text = "卸载软件"
            };
            uninstallButton.Click += (sender, args) =>
            {
                if (UninstallService.LaunchUninstaller(this)) Close();
            };

            var closeButton = new Button
            {
                Location = new Point(390, 296),
                Size = new Size(90, 32),
                Text = "关闭"
            };
            closeButton.Click += (sender, args) => Close();

            Controls.Add(title);
            Controls.Add(summary);
            Controls.Add(checkButton);
            Controls.Add(websiteButton);
            Controls.Add(uninstallButton);
            Controls.Add(closeButton);
        }

        private static void UpdateSummary(LinkLabel summary)
        {
            summary.Text = BuildSummaryText();
            summary.Links.Clear();
            string assemblyPath = typeof(AboutForm).Assembly.Location;
            int start = summary.Text.IndexOf(assemblyPath, StringComparison.Ordinal);
            if (!string.IsNullOrEmpty(assemblyPath) && start >= 0)
            {
                summary.Links.Add(start, assemblyPath.Length);
            }
        }

        private static string BuildSummaryText()
        {
            string acadVersion = ReadAutoCadVersion();
            Assembly assembly = typeof(AboutForm).Assembly;

            string latestVersionStr = "最新版本：点击【下载更新】获取";
            string releaseDateStr = "发布时间：--";

            var cached = UpdateService.CachedResult;
            if (cached != null)
            {
                if (cached.Status == UpdateCheckStatus.Failed)
                {
                    latestVersionStr = "最新版本：获取失败";
                }
                else if (cached.Status == UpdateCheckStatus.Latest)
                {
                    latestVersionStr = "最新版本：已是最新版本";
                }
                else if (cached.Manifest != null)
                {
                    latestVersionStr = $"最新版本：{cached.Manifest.LatestVersion}";
                    if (!string.IsNullOrWhiteSpace(cached.Manifest.ReleaseDate))
                    {
                        releaseDateStr = $"发布时间：{cached.Manifest.ReleaseDate}";
                    }
                }
            }

            return string.Join(Environment.NewLine, new[]
            {
                $"当前版本：{UpdateService.GetLocalVersion()}",
                latestVersionStr,
                releaseDateStr,
                $"官网：{UpdateService.HomepageUrl}",
                "作者：张裕锋",
                "版权所有 © 张裕锋",
                string.Empty,
                $"AutoCAD 版本：{acadVersion}",
                $"插件加载路径：{assembly.Location}",
                $".NET 运行时版本：{Environment.Version}"
            });
        }

        private static string ReadAutoCadVersion()
        {
            try
            {
                object value = Autodesk.AutoCAD.ApplicationServices.Core.Application.GetSystemVariable("ACADVER");
                return Convert.ToString(value) ?? "未知";
            }
            catch
            {
                return "未知";
            }
        }
    }
}
