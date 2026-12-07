using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Diagnostics;
using Autodesk.AutoCAD.DatabaseServices;

namespace YCloud
{
    internal static class StretchDiagnostics
    {
        private static readonly Dictionary<string, DateTime> last = new Dictionary<string, DateTime>();
#if YCLOUD_STRETCH_FIX_TEST
        private static readonly Dictionary<Database, HashSet<string>> tracing = new Dictionary<Database, HashSet<string>>();
#endif
        internal static bool Catchable(Exception e) => !(e is AccessViolationException || e is SEHException ||
            e is StackOverflowException || e is OutOfMemoryException);

        // WorldDraw 可能每秒调用许多次。只在出错时写本机日志，不在显示回调中访问编辑器。
        internal static void Log(string stage, Exception error)
        {
            try
            {
                lock (last)
                {
                    string key = stage + "/" + error.GetType().Name + "/" + error.HResult;
                    var now = DateTime.UtcNow;
                    if (last.TryGetValue(key, out var earlier) && now - earlier < TimeSpan.FromMinutes(1)) return;
                    last[key] = now;
                    Write(stage + " " + error);
                }
            }
            catch (Exception e) when (Catchable(e)) { /* 日志不可写时不影响 CAD。 */ }
        }

        [Conditional("YCLOUD_STRETCH_FIX_TEST")]
        internal static void Begin(Database db)
        {
#if YCLOUD_STRETCH_FIX_TEST
            lock (last) { tracing[db] = new HashSet<string>(); Write("STRETCH begin"); }
#endif
        }

        // 测试版每条命令、每个阶段只记录一次。不记录图名、文字或几何坐标。
        [Conditional("YCLOUD_STRETCH_FIX_TEST")]
        internal static void Phase(Database db, string stage)
        {
#if YCLOUD_STRETCH_FIX_TEST
            lock (last)
                if (tracing.TryGetValue(db, out var seen) && seen.Add(stage)) Write(stage);
#endif
        }

        [Conditional("YCLOUD_STRETCH_FIX_TEST")]
        internal static void End(Database db)
        {
#if YCLOUD_STRETCH_FIX_TEST
            lock (last) if (tracing.Remove(db)) Write("STRETCH end");
#endif
        }

        private static void Write(string message)
        {
            try
            {
                string path = Path.Combine(Path.GetTempPath(), "YCloud-STRETCH.log");
                var text = $"{DateTime.Now:yyyy-MM-dd HH:mm:ss.fff} {CloudNames.Draw} {message}{Environment.NewLine}";
                if (File.Exists(path) && new FileInfo(path).Length > 256 * 1024)
                    File.WriteAllText(path, text);
                else File.AppendAllText(path, text);
            }
            catch (Exception e) when (Catchable(e)) { /* 测试日志同样不应中断命令。 */ }
        }
    }
}
