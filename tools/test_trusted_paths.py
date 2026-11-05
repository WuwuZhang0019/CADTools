"""Verify trusted locations with an isolated installer and a simulated CAD API.

Date: 2026-11-05
No real AutoCAD profiles or installed plugin files are modified.
"""
from pathlib import Path
import argparse
import subprocess
import tempfile
import uuid
import winreg

from test_release_install import ROOT, fixture, lock_read_only, run, unlock


HARNESS = r'''
using System;
using System.IO;
using ZYF.autoCAD.Services;
using Cad = Autodesk.AutoCAD.ApplicationServices.Core.Application;

namespace Autodesk.AutoCAD.ApplicationServices.Core
{
    // Simulated API only; this executable does not start or validate AutoCAD.
    public static class Application
    {
        public static string Paths;
        public static int Writes;
        public static bool Locked, ReadFails, ReportFails;
        public static Manager DocumentManager = new Manager();
        public static object GetSystemVariable(string name)
        {
            if (name != "TRUSTEDPATHS") throw new Exception("Unexpected variable read: " + name);
            if (ReadFails) throw new InvalidOperationException("Profile not ready");
            return Paths;
        }
        public static void SetSystemVariable(string name, object value)
        {
            if (name != "TRUSTEDPATHS") throw new Exception("Unexpected variable write: " + name);
            if (Locked) throw new UnauthorizedAccessException("Policy locked");
            Paths = (string)value;
            Writes++;
        }
    }
    public class Manager { public Document MdiActiveDocument = new Document(); }
    public class Document { public Editor Editor = new Editor(); }
    public class Editor
    {
        public void WriteMessage(string value)
        {
            if (Application.ReportFails) throw new InvalidOperationException("Editor not ready");
        }
    }
}

class Probe
{
    static void Check(bool value, string message) { if (!value) throw new Exception(message); }
    static void Main()
    {
        string standard = @"C:\ProgramData\Autodesk\ApplicationPlugins\ZYF.bundle";
        string custom = @"D:\自定义 中文目录\ZYFTools\ZYF.bundle";
        string original = @"C:\SOFTWARE\TANGENT\SYS;""C:\Fonts with spaces""";
        string expected = original + ";\"" + standard + "\\...\";\"" + custom + "\\...\"";
        string merged = TrustedPathsService.AppendBundlePaths(original, standard, custom);
        Check(merged == expected, "Existing entries or scoped recursive bundle paths changed");
        Check(TrustedPathsService.AppendBundlePaths(merged, standard, custom) == merged,
            "Repeated startup added duplicate entries");
        string existing = "\"" + standard.ToUpperInvariant().Replace('\\', '/') + "/.../\";";
        Check(TrustedPathsService.AppendBundlePaths(existing, standard) == existing,
            "Case, quotes, slash normalization or trailing separators caused duplicates");
        Environment.SetEnvironmentVariable("CADTOOLS_TRUST_FIXTURE", standard);
        existing = @"""%CADTOOLS_TRUST_FIXTURE%\...""";
        Check(TrustedPathsService.AppendBundlePaths(existing, standard) == existing,
            "An existing environment-variable path was duplicated");
        Check(TrustedPathsService.AppendBundlePaths(null, standard) == "\"" + standard + "\\...\"",
            "Empty profile did not receive a bundle path");
        foreach (string invalid in new[] { @"C:\", @"C:\ProgramData\Autodesk\ApplicationPlugins",
            @"D:\bad;path\ZYF.bundle", @"D:\bad""path\ZYF.bundle" })
        {
            bool rejected = false;
            try { TrustedPathsService.AppendBundlePaths(original, invalid); }
            catch (ArgumentException) { rejected = true; }
            Check(rejected, "Invalid or overly broad trust root was accepted: " + invalid);
        }
        Console.WriteLine("PASS: merge preserves existing entries, scopes trust, and deduplicates recursive paths");

        string assembly = typeof(Probe).Assembly.Location;
        string bundle = UninstallService.FindBundlePath(assembly);
        string realBundle = UninstallService.FindBundlePath(UninstallService.ResolveFilePath(assembly));
        Cad.Paths = original;
        Check(TrustedPathsService.EnsureCurrentProfile(), "Startup registration failed");
        Check(Cad.Paths == TrustedPathsService.AppendBundlePaths(original, bundle, realBundle),
            "Startup did not trust the loaded and physical bundle roots");
        Check(Cad.Writes == 1, "Startup wrote unexpected variables");
        Check(TrustedPathsService.EnsureCurrentProfile() && Cad.Writes == 1,
            "An already registered profile was rewritten");
        Cad.Paths = @"C:\Other CAD profile";
        Check(TrustedPathsService.EnsureCurrentProfile() && Cad.Writes == 2,
            "A second actual CAD profile was skipped");
        Console.WriteLine("PASS: simulated CAD startup registers the active profile and remains idempotent");

        Cad.Paths = original;
        Cad.Locked = true;
        Cad.ReportFails = true;
        Check(!TrustedPathsService.EnsureCurrentProfile() && Cad.Paths == original,
            "Locked configuration was overwritten or escaped the startup guard");
        Cad.Locked = false;
        Cad.ReadFails = true;
        Check(!TrustedPathsService.EnsureCurrentProfile() && Cad.Paths == original,
            "Unavailable configuration caused a write");
        Cad.ReadFails = false;
        Check(TrustedPathsService.EnsureCurrentProfile(), "Startup did not retry after configuration became ready");
        Console.WriteLine("PASS: locked or unavailable profiles preserve settings and can retry without a ready editor");
    }
}
'''


def test_startup(base):
    case = base / "startup"
    case.mkdir()
    output = case / "install 中文" / "ZYF.bundle" / "Contents" / "test-version"
    project = case / "Probe.csproj"
    services = ROOT / "Zyf.autoCAD/Services"
    project.write_text(f'''<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net47</TargetFramework><OutputType>Exe</OutputType>
    <LangVersion>latest</LangVersion><EnableDefaultCompileItems>false</EnableDefaultCompileItems>
    <AppendTargetFrameworkToOutputPath>false</AppendTargetFrameworkToOutputPath>
    <OutputPath>{output}</OutputPath>
  </PropertyGroup>
  <ItemGroup>
    <Reference Include="System.Windows.Forms" />
    <Compile Include="Harness.cs" />
    <Compile Include="{services / 'TrustedPathsService.cs'}" />
    <Compile Include="{services / 'UninstallService.cs'}" />
  </ItemGroup>
</Project>
''', encoding="utf-8")
    (case / "Harness.cs").write_text(HARNESS, encoding="utf-8")
    run(["dotnet", "build", str(project), "-c", "Release", "--ignore-failed-sources"], timeout=90)
    print(run([str(output / "Probe.exe")]).stdout.decode("utf-8").strip())
    alias = case / "plugins" / "ZYF.bundle"
    alias.parent.mkdir()
    run(["cmd.exe", "/D", "/C", "mklink", "/J", str(alias), str(output.parents[1])])
    print(run([str(alias / "Contents/test-version/Probe.exe")]).stdout.decode("utf-8").strip())
    print("PASS: startup service also runs through an actual directory junction (simulated CAD API)")


def read_value(path, name="TRUSTEDPATHS"):
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path, 0, winreg.KEY_READ | winreg.KEY_WOW64_64KEY) as key:
        return winreg.QueryValueEx(key, name)


def set_value(path, value, kind=winreg.REG_SZ, name="TRUSTEDPATHS"):
    with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, path, 0, winreg.KEY_WRITE | winreg.KEY_WOW64_64KEY) as key:
        winreg.SetValueEx(key, name, 0, kind, value)


def delete_fixture_registry(path):
    assert path.startswith("Software\\ZYFTools\\Tests\\"), path
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, path, 0,
                            winreg.KEY_READ | winreg.KEY_WRITE | winreg.KEY_WOW64_64KEY) as key:
            children = []
            index = 0
            while True:
                try:
                    children.append(winreg.EnumKey(key, index))
                    index += 1
                except OSError:
                    break
        for child in children:
            delete_fixture_registry(path + "\\" + child)
        winreg.DeleteKeyEx(winreg.HKEY_CURRENT_USER, path, winreg.KEY_WOW64_64KEY)
    except FileNotFoundError:
        pass


def test_installer(base, compiler):
    registry_fixture = "Software\\ZYFTools\\Tests\\" + str(uuid.uuid4())
    registry_root = registry_fixture + "\\AutoCAD"
    install, plugins, setup = fixture(base / "installer", compiler, registry_root)
    expected_roots = (str(plugins / "ZYF.bundle"), str(install / "ZYF.bundle"))
    profiles = [registry_root + suffix + "\\Variables" for suffix in (
        "\\R23.1\\ACAD-3001:804\\Profiles\\TElec20v7",
        "\\R24.0\\ACAD-4101:409\\Profiles\\<<Unnamed Profile>>",
        "\\R24.0\\ACAD-4101:804\\Profiles\\Already registered",
        "\\R24.0\\ACAD-4101:804\\Profiles\\Unsupported value",
    )]
    original = r'C:\SOFTWARE\TANGENT\SYS;"C:\Fonts with spaces"'
    existing = ";".join('"' + root.upper().replace("\\", "/") + '/.../"' for root in expected_roots)
    try:
        set_value(profiles[0], original)
        set_value(profiles[0], 1, winreg.REG_DWORD, "SECURELOAD")
        set_value(profiles[1], 2, winreg.REG_DWORD, "SECURELOAD")
        set_value(profiles[2], existing)
        set_value(profiles[3], b"preserve unsupported value", winreg.REG_BINARY)
        run(setup)
        expected = original + ";" + ";".join('"' + root + "\\...\"" for root in expected_roots)
        assert read_value(profiles[0]) == (expected, winreg.REG_SZ), (read_value(profiles[0]), expected)
        assert read_value(profiles[1])[0] == expected[len(original) + 1:]
        assert read_value(profiles[2]) == (existing, winreg.REG_SZ)
        assert read_value(profiles[3]) == (b"preserve unsupported value", winreg.REG_BINARY)
        assert read_value(profiles[0], "SECURELOAD") == (1, winreg.REG_DWORD)
        assert read_value(profiles[1], "SECURELOAD") == (2, winreg.REG_DWORD)
        print("PASS: real installer appends scoped paths across CAD versions, languages, and named profiles")
        before = [read_value(profile) for profile in profiles]
        run(setup)
        assert [read_value(profile) for profile in profiles] == before
        print("PASS: a repeat upgrade keeps fixed trust entries without duplicates or version timestamps")
        set_value(profiles[0], original)
        handle = lock_read_only(install / "ZYF.bundle/PackageContents.xml")
        try:
            result = subprocess.run(setup, capture_output=True, timeout=90,
                                    creationflags=subprocess.CREATE_NO_WINDOW)
            assert result.returncode != 0
            assert read_value(profiles[0]) == (original, winreg.REG_SZ)
        finally:
            unlock(handle)
        print("PASS: failed activation does not change trusted locations")
    finally:
        delete_fixture_registry(registry_fixture)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--compiler", default="F:/Inno Setup 6/ISCC.exe")
    options = parser.parse_args()
    scratch = ROOT / "Zyf.autoCAD/obj"
    scratch.mkdir(exist_ok=True)
    base = Path(tempfile.mkdtemp(prefix="trusted-paths-", dir=scratch))
    test_startup(base)
    test_installer(base, options.compiler)
    print(f"Evidence: {base}")


if __name__ == "__main__":
    main()
