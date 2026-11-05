using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using CadApplication = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace ZYF.autoCAD.Services
{
    // 日期：2026-11-05。补齐实际 CAD 用户的配置，避免运行中的 CAD 覆盖安装器写入的值。
    internal static class TrustedPathsService
    {
        internal static bool EnsureCurrentProfile()
        {
            try
            {
                string assemblyPath = typeof(TrustedPathsService).Assembly.Location;
                string bundlePath = UninstallService.FindBundlePath(assemblyPath);
                string realBundlePath = UninstallService.FindBundlePath(UninstallService.ResolveFilePath(assemblyPath));
                string paths = Convert.ToString(CadApplication.GetSystemVariable("TRUSTEDPATHS"));
                string updated = AppendBundlePaths(paths, bundlePath, realBundlePath);
                if (!string.Equals(paths, updated, StringComparison.Ordinal))
                    CadApplication.SetSystemVariable("TRUSTEDPATHS", updated);
                return true;
            }
            catch (Exception ex)
            {
                // 管理员锁定配置或初始化尚未就绪时保留原值，不影响菜单和命令注册。
                string message = "工具集受信任路径未能自动配置：" + ex.Message;
                Debug.WriteLine(message);
                try
                {
                    CadApplication.DocumentManager.MdiActiveDocument?.Editor.WriteMessage("\n" + message);
                }
                catch (Exception reportException)
                {
                    Debug.WriteLine(reportException.Message);
                }
                return false;
            }
        }

        internal static string AppendBundlePaths(string paths, params string[] bundlePaths)
        {
            string result = paths ?? string.Empty;
            var knownPaths = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (string entry in result.Split(';'))
                knownPaths.Add(Normalize(entry));

            foreach (string bundlePath in bundlePaths)
            {
                string root = Path.GetFullPath(bundlePath).TrimEnd('\\', '/');
                if (!string.Equals(Path.GetFileName(root), "ZYF.bundle", StringComparison.OrdinalIgnoreCase)
                    || root.IndexOfAny(new[] { ';', '"' }) >= 0)
                    throw new ArgumentException("受信任路径必须是工具集自身的 ZYF.bundle 目录。");
                string requiredPath = root + "\\...";
                if (!knownPaths.Add(Normalize(requiredPath))) continue;
                if (result.Length > 0 && !result.EndsWith(";", StringComparison.Ordinal)) result += ";";
                result += "\"" + requiredPath + "\"";
            }
            return result;
        }

        private static string Normalize(string path)
        {
            return Environment.ExpandEnvironmentVariables(path.Trim().Trim('"'))
                .Replace('/', '\\').TrimEnd('\\');
        }
    }
}
