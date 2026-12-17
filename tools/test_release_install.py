"""Exercise fresh and in-use upgrades with an isolated Inno installer.

Date: 2026-11-12
Installation paths, registry roots, the fake CAD process and locked files are fixtures.
"""
from pathlib import Path
import argparse
import ctypes
import os
import shutil
import subprocess
import tempfile
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
EXPECTED = ROOT / "Zyf.autoCAD/bin/Release/net47"
VERSION = ET.parse(ROOT / "Zyf.autoCAD/ZYF.autoCAD.csproj").findtext("./PropertyGroup/InformationalVersion")
NO_WINDOW = subprocess.CREATE_NO_WINDOW


def run(args, expected=0, timeout=90):
    result = subprocess.run(args, capture_output=True, timeout=timeout, creationflags=NO_WINDOW)
    if result.returncode != expected:
        raise AssertionError(f"Command returned {result.returncode}, expected {expected}: {result.stdout!r} {result.stderr!r}")
    return result


def files(root):
    return {p.relative_to(root).as_posix(): p.read_bytes() for p in root.rglob("*") if p.is_file()}


def fixture(case, compiler, registry_root=None, fail_switch=False):
    case.mkdir(parents=True)
    install = case / "install 中文 space"
    plugins = case / "plugins"
    plugins.mkdir()
    registry_root = registry_root or ("Software\\ZYFTools\\Tests\\" + str(uuid.uuid4()) + "\\AutoCAD")
    fixture_id = str(uuid.uuid4())
    script = (ROOT / "installer/ZYFTools.iss").read_text(encoding="utf-8-sig")
    replacements = {
        '#define ProjectRoot "G:\\rust\\CADTools"': f'#define ProjectRoot "{ROOT}"',
        'AppId={{D33FF8C5-66B0-4F5C-A4C0-1094E75BE7A5}': 'AppId={{' + fixture_id + '}',
        'SetupMutex=ZYFTools-Installer-D33FF8C5-66B0-4F5C-A4C0-1094E75BE7A5': 'SetupMutex=ZYFTools-Test-' + fixture_id,
        'DefaultDirName={autopf}\\ZYFTools': f'DefaultDirName={install}',
        'OutputDir={#ProjectRoot}\\dist': f'OutputDir={case}',
        'PrivilegesRequired=admin': 'PrivilegesRequired=lowest\nCreateUninstallRegKey=no\nUsePreviousAppDir=no',
        "ExpandConstant('{commonappdata}\\Autodesk\\ApplicationPlugins')": f"'{plugins}'",
        "'Software\\Autodesk\\AutoCAD'": f"'{registry_root}'",
        "'acad.exe'": "'cadtools-release-fixture-acad.exe'",
        "'09 CAD开图自动选字体.exe'": "'cadtools-release-fixture-font.exe'",
    }
    for old, new in replacements.items():
        assert old in script, old
        script = script.replace(old, new)
    if fail_switch:
        target = "RunHiddenCommand('/C mklink /J \"' + StandardBundlePath() + '\" \"' + InstalledBundlePath() + '\"');"
        assert target in script
        script = script.replace(target, "False; { Simulate junction creation failure after backing up old entry. }")
    source = case / "fixture.iss"
    source.write_text(script, encoding="utf-8-sig")
    run([compiler, "/Q", "/Ffixture", str(source)])
    command = [str(case / "fixture.exe"), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART", f"/DIR={install}"]
    return install, plugins, command


def active_slot(bundle):
    manifest = ET.parse(bundle / "PackageContents.xml").getroot()
    assert manifest.attrib["NameChs"] == "张裕锋工具集"
    main = manifest.find("./Components/ComponentEntry[@AppName='ZYFtool']")
    cloud = manifest.find("./Components/ComponentEntry[@AppName='ZYFTools.YCloud']")
    assert manifest.attrib["AppVersion"] == VERSION + ".0" and main.attrib["Version"] == VERSION
    relative = main.attrib["ModuleName"].replace("\\", "/")
    module = (bundle / relative).resolve()
    assert module.is_relative_to((bundle / "Contents").resolve())
    assert module.name.lower() == "zyf.autocad.dll" and module.is_file()
    assert cloud.attrib["Version"] == "0.4.2" and cloud.attrib["LoadOnAutoCADStartup"].lower() == "true"
    cloud_module = (bundle / cloud.attrib["ModuleName"]).resolve()
    assert cloud_module == module.with_name("YCloud.dll") and cloud_module.is_file()
    link = manifest.find("./Components/ComponentEntry[@AppName='ZYFTools.BlockLink']")
    assert link.attrib["PerDocument"].lower() == "true"
    assert link.attrib["LoadOnAutoCADStartup"].lower() == "true"
    script = (bundle / link.attrib["ModuleName"]).resolve()
    assert script == module.parent / "Tools" / "BPLINK.lsp"
    assert script.read_bytes() == (ROOT / "Zyf.autoCAD/Tools/BPLINK.lsp").read_bytes()
    return module.parent


def lock_read_only(path, share=1):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CreateFileW.argtypes = [ctypes.c_wchar_p, ctypes.c_uint32, ctypes.c_uint32,
                                   ctypes.c_void_p, ctypes.c_uint32, ctypes.c_uint32, ctypes.c_void_p]
    kernel.CreateFileW.restype = ctypes.c_void_p
    handle = kernel.CreateFileW(str(path), 0x80000000, share, None, 3, 0x80, None)
    if handle == ctypes.c_void_p(-1).value:
        raise ctypes.WinError(ctypes.get_last_error())
    return handle


def unlock(handle):
    kernel = ctypes.WinDLL("kernel32", use_last_error=True)
    kernel.CloseHandle.argtypes = [ctypes.c_void_p]
    if not kernel.CloseHandle(handle):
        raise ctypes.WinError(ctypes.get_last_error())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--compiler", default="F:/Inno Setup 6/ISCC.exe")
    options = parser.parse_args()
    base = Path(tempfile.mkdtemp(prefix="release-install-", dir=ROOT / "Zyf.autoCAD/obj"))
    expected = files(EXPECTED)

    fresh_install, fresh_plugins, fresh_setup = fixture(base / "fresh", options.compiler)
    run(fresh_setup)
    fresh_bundle = fresh_install / "ZYF.bundle"
    fresh_slot = active_slot(fresh_bundle)
    assert files(fresh_slot) == expected and (fresh_plugins / "ZYF.bundle").is_junction()
    print("PASS: fresh installation publishes a UTF-8 manifest pointing at complete versioned files")

    install, plugins, setup = fixture(base / "upgrade", options.compiler)
    bundle = install / "ZYF.bundle"
    old_root = bundle / "Contents"
    (old_root / "Tools").mkdir(parents=True)
    old_dll = old_root / "ZYF.autoCAD.dll"
    old_dll.write_bytes(b"old version locked by CAD")
    (old_root / "Tools/old-tool.lsp").write_bytes(b"old tool")
    (old_root / "Tools/FSNDataBase").write_bytes(b"custom frame database")
    (old_root / "Tools/cad开图自动选字体.txt").write_bytes(b"custom font setting")
    old_manifest = ET.parse(ROOT / "Zyf.autoCAD/PackageContents.xml")
    old_components = old_manifest.find("Components")
    old_main = old_components.find("ComponentEntry[@AppName='ZYFtool']")
    old_components.remove(old_components.find("ComponentEntry[@AppName='ZYFTools.YCloud']"))
    old_manifest.getroot().set("AppVersion", "1.3.7.0")
    old_main.set("Version", "1.3.7")
    old_manifest.write(bundle / "PackageContents.xml", encoding="utf-8", xml_declaration=True)
    run(["cmd.exe", "/D", "/C", "mklink", "/J", str(plugins / "ZYF.bundle"), str(bundle)])
    original = files(old_root)
    profile = base / "upgrade/profile/Emergency-Lighting/CADTools/config"
    profile.mkdir(parents=True)
    (profile / "drawing.eld").write_bytes(b"existing drawing configuration")

    source = base / "upgrade/Sleeper.cs"
    source.write_text("class Program { static void Main() { System.Threading.Thread.Sleep(90000); } }", encoding="utf-8")
    fake_cad = base / "upgrade/cadtools-release-fixture-acad.exe"
    run(["C:/Windows/Microsoft.NET/Framework64/v4.0.30319/csc.exe", "/nologo", "/target:winexe", f"/out:{fake_cad}", str(source)])
    process = subprocess.Popen([str(fake_cad)], creationflags=NO_WINDOW)
    handles = []
    try:
        handles.append(lock_read_only(old_dll))
        run(setup)
        assert process.poll() is None and files(old_root) == original | files_for_slots(old_root)
        assert old_dll.read_bytes() == b"old version locked by CAD"
        first_slot = active_slot(bundle)
        upgraded_expected = dict(expected)
        upgraded_expected["Tools/FSNDataBase"] = b"custom frame database"
        upgraded_expected["Tools/cad开图自动选字体.txt"] = b"custom font setting"
        assert files(first_slot) == upgraded_expected and (plugins / "ZYF.bundle").is_junction()
        assert (plugins / "ZYF.bundle/Contents/ZYF.autoCAD.dll").read_bytes() == old_dll.read_bytes()
        assert (profile / "drawing.eld").read_bytes() == b"existing drawing configuration"
        print("PASS: an in-use legacy DLL and fake CAD remain untouched; existing tool data is preserved")

        probe = base / "upgrade/tool-paths.ps1"
        probe.write_text('''param($Assembly, $ExpectedTools)
$ErrorActionPreference = 'Stop'
$type = [Reflection.Assembly]::LoadFrom($Assembly).GetType('ZYF.autoCAD.Services.ToolPaths', $true)
$flags = [Reflection.BindingFlags]'Static,NonPublic'
$directory = $type.GetMethod('Directory', $flags).Invoke($null, @())
$maa = $type.GetMethod('LispFile', $flags).Invoke($null, @([string]'06 文字复制(maa).lsp'))
if ($directory -ne $ExpectedTools -or -not [IO.File]::Exists($maa)) { throw "Incorrect tool path: $maa" }
''', encoding="utf-8-sig")
        run(["C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass",
             "-File", str(probe), str(first_slot / "ZYF.autoCAD.dll"), str(first_slot / "Tools")])
        commands = (ROOT / "Zyf.autoCAD/MyCommand.cs").read_text(encoding="utf-8")
        assert commands.count("ToolPaths.LispFile(") == 9 and commands.count("ToolPaths.Directory()") == 2
        assert "ApplicationPlugins/ZYF.bundle/Contents/Tools" not in commands
        print("PASS: versioned tool paths resolve the installed MAA and font-helper directory")

        handles.append(lock_read_only(first_slot / "ZYF.autoCAD.dll"))
        run(setup)
        second_slot = active_slot(bundle)
        assert second_slot != first_slot and files(first_slot) == upgraded_expected and files(second_slot) == upgraded_expected
        assert process.poll() is None
        print("PASS: repeat installation creates a distinct slot even when the current DLL is locked")

        before_manifest = (bundle / "PackageContents.xml").read_bytes()
        locked_config = lock_read_only(second_slot / "Tools/cad开图自动选字体.txt", share=0)
        try:
            result = subprocess.run(setup, capture_output=True, timeout=90, creationflags=NO_WINDOW)
            assert result.returncode != 0
            assert (bundle / "PackageContents.xml").read_bytes() == before_manifest
            assert active_slot(bundle) == second_slot and process.poll() is None
        finally:
            unlock(locked_config)
        assert (second_slot / "Tools/cad开图自动选字体.txt").read_bytes() == b"custom font setting"
        print("PASS: a locked user setting prevents activation without changing the old version")

        handles.append(lock_read_only(bundle / "PackageContents.xml"))
        result = subprocess.run(setup, capture_output=True, timeout=90, creationflags=NO_WINDOW)
        assert result.returncode != 0, (result.returncode, result.stdout, result.stderr)
        assert (bundle / "PackageContents.xml").read_bytes() == before_manifest
        assert active_slot(bundle) == second_slot and process.poll() is None
        print("PASS: a locked manifest prevents activation and keeps the previous active version")
    finally:
        for handle in reversed(handles):
            unlock(handle)
        if process.poll() is None:
            process.terminate()
            process.wait(timeout=10)

    conflict_install, conflict_plugins, conflict_setup = fixture(base / "conflict", options.compiler)
    foreign = base / "conflict/foreign/ZYF.bundle"
    foreign.mkdir(parents=True)
    (foreign / "keep.txt").write_bytes(b"keep foreign bundle")
    run(["cmd.exe", "/D", "/C", "mklink", "/J", str(conflict_plugins / "ZYF.bundle"), str(foreign)])
    result = subprocess.run(conflict_setup, capture_output=True, timeout=90, creationflags=NO_WINDOW)
    assert result.returncode != 0
    assert (foreign / "keep.txt").read_bytes() == b"keep foreign bundle"
    assert (conflict_plugins / "ZYF.bundle").is_junction()
    assert not (conflict_install / "ZYF.bundle/PackageContents.xml").exists()
    print("PASS: an unrelated standard bundle is preserved and the conflicting install is rejected")
    # Exercise the user's exact flow: install, choose a new directory, retain settings.
    move_install, move_plugins, move_setup = fixture(base / "relocate", options.compiler)
    run(move_setup)
    old_bundle = move_install / "ZYF.bundle"
    old_slot = active_slot(old_bundle)
    (old_slot / "Tools/FSNDataBase").write_bytes(b"relocated custom frames")
    (old_slot / "Tools/cad开图自动选字体.txt").write_bytes(b"relocated custom fonts")
    old_files = files(old_bundle)
    moved_install = base / "relocate/new 中文 install"
    move_command = move_setup[:-1] + [f"/DIR={moved_install}"]
    # A settings-copy error must leave the old entry active.
    locked = lock_read_only(old_slot / "Tools/FSNDataBase", share=0)
    try:
        result = subprocess.run(move_command, capture_output=True, timeout=90, creationflags=NO_WINDOW)
        assert result.returncode != 0
        assert (move_plugins / "ZYF.bundle").resolve() == old_bundle.resolve()
    finally:
        unlock(locked)
    assert files(old_bundle) == old_files
    run(move_command)
    moved_bundle = moved_install / "ZYF.bundle"
    moved_slot = active_slot(moved_bundle)
    assert (move_plugins / "ZYF.bundle").resolve() == moved_bundle.resolve()
    assert files(old_bundle) == old_files
    assert (moved_slot / "Tools/FSNDataBase").read_bytes() == b"relocated custom frames"
    assert (moved_slot / "Tools/cad开图自动选字体.txt").read_bytes() == b"relocated custom fonts"
    backups = list(move_plugins.glob("ZYF.previous-*"))
    assert len(backups) == 1 and backups[0].is_junction()
    assert backups[0].resolve() == old_bundle.resolve()
    # An uninstaller generated by this fix must not remove a relocated entry.
    run([str(old_bundle / "unins000.exe"), "/VERYSILENT", "/SUPPRESSMSGBOXES", "/NORESTART"])
    assert (move_plugins / "ZYF.bundle").resolve() == moved_bundle.resolve()
    assert active_slot(moved_bundle) == moved_slot
    print("PASS: relocation preserves old files/settings; copy failure and old-directory uninstall keep the active entry")

    failed_install, failed_plugins, failed_setup = fixture(base / "switch-failure", options.compiler, fail_switch=True)
    previous = base / "switch-failure/previous/ZYF.bundle"
    (previous / "Contents/Tools").mkdir(parents=True)
    (previous / "PackageContents.xml").write_bytes((ROOT / "Zyf.autoCAD/PackageContents.xml").read_bytes())
    (previous / "Contents/Tools/FSNDataBase").write_bytes(b"rollback settings")
    run(["cmd.exe", "/D", "/C", "mklink", "/J", str(failed_plugins / "ZYF.bundle"), str(previous)])
    before = files(previous)
    result = subprocess.run(failed_setup, capture_output=True, timeout=90, creationflags=NO_WINDOW)
    assert result.returncode == 100
    assert (failed_plugins / "ZYF.bundle").resolve() == previous.resolve()
    assert files(previous) == before and not list(failed_plugins.glob("ZYF.previous-*"))
    print("PASS: failed junction creation restores the original entry and leaves old files untouched")

    dead_install, dead_plugins, dead_setup = fixture(base / "dangling", options.compiler)
    missing = base / "dangling/missing old location/ZYF.bundle"
    run(["cmd.exe", "/D", "/C", "mklink", "/J", str(dead_plugins / "ZYF.bundle"), str(missing)])
    run(dead_setup)
    assert (dead_plugins / "ZYF.bundle").resolve() == (dead_install / "ZYF.bundle").resolve()
    backups = list(dead_plugins.glob("ZYF.previous-*"))
    assert len(backups) == 1 and backups[0].is_junction() and not missing.exists()
    print("PASS: dangling old junction is retained as a backup and replaced with a working entry")

    real_install, real_plugins, real_setup = fixture(base / "real-directory", options.compiler)
    real_bundle = real_plugins / "ZYF.bundle"
    real_bundle.mkdir()
    (real_bundle / "PackageContents.xml").write_bytes((ROOT / "Zyf.autoCAD/PackageContents.xml").read_bytes())
    before = files(real_bundle)
    result = subprocess.run(real_setup, capture_output=True, timeout=90, creationflags=NO_WINDOW)
    assert result.returncode != 0 and files(real_bundle) == before and not real_bundle.is_junction()
    print("PASS: a real standard bundle directory is preserved even when it has our product manifest")
    print(f"Evidence: {base}")


def files_for_slots(contents):
    """Only the test's newly installed version folders may be added to Contents."""
    return {name: data for name, data in files(contents).items() if name.startswith(VERSION + "-")}


if __name__ == "__main__":
    main()
