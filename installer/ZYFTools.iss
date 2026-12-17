#define AppName "张裕锋工具集"
#define AppVersion "1.3.17"
#define AppPublisher "张裕锋"
#define ProjectRoot "G:\rust\CADTools"
#define BuildOutput ProjectRoot + "\Zyf.autoCAD\bin\Release\net47"

[Setup]
AppId={{D33FF8C5-66B0-4F5C-A4C0-1094E75BE7A5}
AppName={#AppName}
AppVersion={#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={autopf}\ZYFTools
UninstallFilesDir={app}\ZYF.bundle
; 日期：2026-10-20。修复包单独生成卸载记录，避免继续追加已损坏的 .dat。
#ifdef RepairUninstallLog
UninstallLogMode=new
#endif
DisableDirPage=no
DisableProgramGroupPage=yes
OutputDir={#ProjectRoot}\dist
OutputBaseFilename=zyf-cad-toolkit-{#AppVersion}
Compression=lzma
SolidCompression=yes
PrivilegesRequired=admin
UninstallDisplayName={#AppName}
UninstallLogging=yes
CloseApplications=no
RestartApplications=no
SetupMutex=ZYFTools-Installer-D33FF8C5-66B0-4F5C-A4C0-1094E75BE7A5

[Languages]
Name: "default"; MessagesFile: "compiler:Default.isl"

[Messages]
FinishedLabelNoIcons=安装完成。请在方便时保存图纸并重启所有 AutoCAD 窗口，以加载新版本。
FinishedLabel=安装完成。请在方便时保存图纸并重启所有 AutoCAD 窗口，以加载新版本。

[Files]
Source: "{#ProjectRoot}\Zyf.autoCAD\PackageContents.xml"; Flags: dontcopy
Source: "{#BuildOutput}\*"; DestDir: "{app}\ZYF.bundle\Contents\{code:GetInstallSlot}"; Flags: ignoreversion recursesubdirs createallsubdirs

[UninstallDelete]
Type: filesandordirs; Name: "{app}\ZYF.bundle"
Type: dirifempty; Name: "{app}"

[Code]
type
  TAttributeTagInfo = record
    Attributes: LongWord;
    ReparseTag: LongWord;
  end;

var
  InstallSlot: String;
  ActivationFailure: String;
  RemoveOwnedJunction: Boolean;

function GetCurrentProcessId(): LongWord;
  external 'GetCurrentProcessId@kernel32.dll stdcall';

function GetFileAttributes(Path: string): LongWord;
  external 'GetFileAttributesW@kernel32.dll stdcall';

function RemoveDirectory(Path: string): Boolean;
  external 'RemoveDirectoryW@kernel32.dll stdcall';

function MoveFileEx(ExistingFileName, NewFileName: string; Flags: LongWord): Boolean;
  external 'MoveFileExW@kernel32.dll stdcall';

{ 日期：2026-11-12。只迁移目录联接，不接管普通目录或其他重解析点。 }
function OpenDirectory(Path: String; Access, Share: LongWord; Security: Integer;
  Creation, Flags: LongWord; Template: Integer): Integer;
  external 'CreateFileW@kernel32.dll stdcall';
function ReadAttributeTag(Handle: Integer; InfoClass: Integer;
  var Info: TAttributeTagInfo; Size: LongWord): Boolean;
  external 'GetFileInformationByHandleEx@kernel32.dll stdcall';
function DirectoryError(): LongWord;
  external 'GetLastError@kernel32.dll stdcall';
function CloseDirectory(Handle: Integer): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';

function GetInstallSlot(Param: String): String;
begin
  Result := InstallSlot;
end;

function StandardPluginsPath(): string;
begin
  Result := ExpandConstant('{commonappdata}\Autodesk\ApplicationPlugins');
end;

function StandardBundlePath(): string;
begin
  Result := StandardPluginsPath() + '\ZYF.bundle';
end;

function InstalledBundlePath(): string;
begin
  Result := ExpandConstant('{app}\ZYF.bundle');
end;

function AutoCadRegistryPath(): string;
begin
  Result := 'Software\Autodesk\AutoCAD';
end;

{ 日期：2026-11-05。登记固定 bundle 根目录，覆盖后续安装的版本子目录。 }
function NormalizeTrustedPath(Value: String): String;
begin
  Result := RemoveQuotes(Trim(Value));
  StringChangeEx(Result, '/', '\', True);
  Result := RemoveBackslashUnlessRoot(Result);
end;

function AppendTrustedBundle(Paths, BundlePath: String): String;
var
  Remaining, Entry, RequiredPath: String;
  SeparatorAt: Integer;
begin
  Result := Paths;
  if (Pos(';', BundlePath) > 0) or (Pos('"', BundlePath) > 0) then
    RaiseException('安装路径包含无法登记为受信任目录的分号或引号。');
  RequiredPath := AddBackslash(BundlePath) + '...';
  Remaining := Paths;
  while Remaining <> '' do
  begin
    SeparatorAt := Pos(';', Remaining);
    if SeparatorAt = 0 then
    begin
      Entry := Remaining;
      Remaining := '';
    end
    else
    begin
      Entry := Copy(Remaining, 1, SeparatorAt - 1);
      Delete(Remaining, 1, SeparatorAt);
    end;
    if CompareText(NormalizeTrustedPath(Entry), NormalizeTrustedPath(RequiredPath)) = 0 then
      Exit;
  end;
  if (Result <> '') and (Copy(Result, Length(Result), 1) <> ';') then
    Result := Result + ';';
  Result := Result + '"' + RequiredPath + '"';
end;

procedure RegisterTrustedProfile(RootKey: Integer; ProfileKey: String);
var
  VariablesKey, Paths, UpdatedPaths, SavedPaths: String;
  ValueNames: TArrayOfString;
  ValueIndex: Integer;
begin
  VariablesKey := ProfileKey + '\Variables';
  if not RegQueryStringValue(RootKey, VariablesKey, 'TRUSTEDPATHS', Paths) then
  begin
    { 不覆盖无法读取或非字符串的已有值，也不触碰 SECURELOAD。 }
    if not RegGetValueNames(RootKey, VariablesKey, ValueNames) then
    begin
      Log('Unable to read TRUSTEDPATHS; profile left unchanged: ' + ProfileKey);
      Exit;
    end;
    for ValueIndex := 0 to GetArrayLength(ValueNames) - 1 do
      if CompareText(ValueNames[ValueIndex], 'TRUSTEDPATHS') = 0 then
      begin
        Log('Unsupported TRUSTEDPATHS value; profile left unchanged: ' + ProfileKey);
        Exit;
      end;
    Paths := '';
  end;
  UpdatedPaths := AppendTrustedBundle(Paths, StandardBundlePath());
  UpdatedPaths := AppendTrustedBundle(UpdatedPaths, InstalledBundlePath());
  if UpdatedPaths = Paths then
    Exit;
  if not RegWriteStringValue(RootKey, VariablesKey, 'TRUSTEDPATHS', UpdatedPaths) then
    Log('Unable to register trusted bundle paths; AutoCAD startup will retry: ' + ProfileKey)
  else if not RegQueryStringValue(RootKey, VariablesKey, 'TRUSTEDPATHS', SavedPaths) or
    (SavedPaths <> UpdatedPaths) then
    Log('Unable to verify trusted bundle paths; AutoCAD startup will retry: ' + ProfileKey)
  else
    Log('Registered trusted bundle paths for profile: ' + ProfileKey);
end;

procedure RegisterAutoCadTrustedPathsAtRoot(RootKey: Integer);
var
  Versions, Products, Profiles: TArrayOfString;
  VersionIndex, ProductIndex, ProfileIndex: Integer;
  VersionKey, ProfilesKey: String;
begin
  if not RegGetSubkeyNames(RootKey, AutoCadRegistryPath(), Versions) then
    Exit;
  for VersionIndex := 0 to GetArrayLength(Versions) - 1 do
  begin
    VersionKey := AutoCadRegistryPath() + '\' + Versions[VersionIndex];
    if RegGetSubkeyNames(RootKey, VersionKey, Products) then
      for ProductIndex := 0 to GetArrayLength(Products) - 1 do
      begin
        ProfilesKey := VersionKey + '\' + Products[ProductIndex] + '\Profiles';
        if RegGetSubkeyNames(RootKey, ProfilesKey, Profiles) then
          for ProfileIndex := 0 to GetArrayLength(Profiles) - 1 do
            RegisterTrustedProfile(RootKey, ProfilesKey + '\' + Profiles[ProfileIndex]);
      end;
  end;
end;

procedure RegisterAutoCadTrustedPaths();
begin
  { 只更新安装账户已有的配置；实际 CAD 用户和新配置由插件启动时补齐。 }
  try
    RegisterAutoCadTrustedPathsAtRoot(HKEY_CURRENT_USER_32);
    if IsWin64 then
      RegisterAutoCadTrustedPathsAtRoot(HKEY_CURRENT_USER_64);
  except
    Log('Unable to configure AutoCAD trusted locations; startup will retry: ' + GetExceptionMessage());
  end;
end;

function RunHiddenCommand(Parameters: string): Boolean;
var
  ResultCode: Integer;
begin
  Result := Exec(ExpandConstant('{cmd}'), Parameters, '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  if Result then
    Result := ResultCode = 0;
end;

function IsProcessRunning(ProcessName: string): Boolean;
var
  ResultCode: Integer;
begin
  if not Exec(ExpandConstant('{cmd}'), '/D /C tasklist /FO CSV /NH /FI "IMAGENAME eq ' + ProcessName + '" | find /I "' + ProcessName + '" >nul', '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    RaiseException('无法检查运行中的程序，请稍后重试。');
  if (ResultCode <> 0) and (ResultCode <> 1) then
    RaiseException('检查运行中的程序失败，请稍后重试。');
  Result := ResultCode = 0;
end;

procedure KillProcess(ProcessName: string);
var
  ResultCode: Integer;
begin
  if not Exec(ExpandConstant('{cmd}'), '/C taskkill /F /IM "' + ProcessName + '"', '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
    RaiseException('无法关闭字体辅助程序，请手动关闭后重试。');
  if IsProcessRunning(ProcessName) then
    RaiseException('字体辅助程序仍在运行，请手动关闭后重试。');
end;

function StandardBundleIsInstalledBundle(): Boolean;
var
  MarkerName, MarkerPath: String;
begin
  Result := False;
  if CompareText(ExpandFileName(StandardBundlePath()), ExpandFileName(InstalledBundlePath())) = 0 then
  begin
    Result := True;
    Exit;
  end;
  if not DirExists(InstalledBundlePath()) then
    Exit;
  MarkerName := '.zyftools-location-' + InstallSlot + '.tmp';
  MarkerPath := InstalledBundlePath() + '\' + MarkerName;
  if FileExists(MarkerPath) or DirExists(MarkerPath) then
    RaiseException('安装目录检查文件已存在，请重新运行安装程序。');
  if not SaveStringToFile(MarkerPath, 'ZYFTools location check', False) then
    RaiseException('无法检查原安装目录，请检查安装路径权限。');
  try
    Result := FileExists(StandardBundlePath() + '\' + MarkerName);
  finally
    if not DeleteFile(MarkerPath) then
      Log('Unable to remove location-check file: ' + MarkerPath);
  end;
end;

function IsDirectoryJunction(Path: String): Boolean;
var
  Handle: Integer;
  Info: TAttributeTagInfo;
begin
  Result := False;
  Handle := OpenDirectory(Path, 0, 7, 0, 3, $02000000 or $00200000, 0);
  if Handle = -1 then
    Exit;
  try
    if ReadAttributeTag(Handle, 9, Info, 8) then
      Result := ((Info.Attributes and $10) <> 0) and (Info.ReparseTag = $A0000003);
  finally
    CloseDirectory(Handle);
  end;
end;

function CanMigrateStandardBundle(): Boolean;
var
  Manifest: AnsiString;
  Handle: Integer;
  Error: LongWord;
begin
  Result := False;
  if not IsDirectoryJunction(StandardBundlePath()) then
    Exit;
  { 失效的目录联接只备份入口，不操作原目标。有效目标必须有本产品标识。 }
  { DirExists 对失效联接也可能返回 True；实际打开目标区分丢失和无权限。 }
  Handle := OpenDirectory(StandardBundlePath(), 0, 7, 0, 3, $02000000, 0);
  if Handle = -1 then
  begin
    Error := DirectoryError();
    Result := (Error = 2) or (Error = 3);
    Exit;
  end;
  CloseDirectory(Handle);
  if LoadStringFromFile(StandardBundlePath() + '\PackageContents.xml', Manifest) then
    Result := Pos('ProductCode="D33FF8C5-66B0-4F5C-A4C0-1094E75BE7A5"', String(Manifest)) > 0;
end;

function CreateBundleJunction(): Boolean;
var
  BackupPath: String;
begin
  Result := False;
  BackupPath := '';
  if GetFileAttributes(StandardBundlePath()) <> $FFFFFFFF then
  begin
    if StandardBundleIsInstalledBundle() then
    begin
      Result := True;
      Exit;
    end;
    if not CanMigrateStandardBundle() then
      Exit;
    BackupPath := StandardPluginsPath() + '\ZYF.previous-' + InstallSlot;
    if GetFileAttributes(BackupPath) <> $FFFFFFFF then
      RaiseException('旧插件入口备份路径已存在，未切换入口。');
    { 重命名联接本身；不递归删除，也不移动其指向的旧文件。 }
    if not MoveFileEx(StandardBundlePath(), BackupPath, $8) then
      RaiseException('无法备份旧插件入口，旧入口和旧文件已保留。');
    Log('Previous bundle junction retained at: ' + BackupPath);
  end;

  Result :=
    RunHiddenCommand('/C if not exist "' + StandardPluginsPath() + '" mkdir "' + StandardPluginsPath() + '"') and
    RunHiddenCommand('/C mklink /J "' + StandardBundlePath() + '" "' + InstalledBundlePath() + '"');
  if not Result and (BackupPath <> '') then
    if not MoveFileEx(BackupPath, StandardBundlePath(), $8) then
      RaiseException('新入口创建失败，旧入口自动恢复失败。旧文件仍保留，入口备份为：' + BackupPath);
end;

function InitializeSetup(): Boolean;
begin
  { 每次安装使用独立目录，正在运行的 CAD 保留原来的程序集和工具文件。 }
  InstallSlot := '{#AppVersion}-' + GetDateTimeString('yyyymmddhhnnsszzz', '-', '-') + '-' + IntToStr(GetCurrentProcessId());
  Result := True;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  SlotPath: String;
begin
  Result := '';
  if (GetFileAttributes(StandardBundlePath()) <> $FFFFFFFF) and
    not StandardBundleIsInstalledBundle() and not CanMigrateStandardBundle() then
  begin
    Result := 'AutoCAD 插件入口不是可安全迁移的工具集目录联接。请检查：' + StandardBundlePath() + '。原文件未修改，请联系维护人员处理。';
    Exit;
  end;
  SlotPath := InstalledBundlePath() + '\Contents\' + InstallSlot;
  if FileExists(SlotPath) or DirExists(SlotPath) then
    Result := '本次版本目录已存在，请重新运行安装程序。';
end;

function PreviousToolDirectory(): String;
var
  Lines: TArrayOfString;
  I, StartAt, EndAt, Found: Integer;
  Line, Tail, ModuleName, ModulePath, ContentsPath, ManifestPath, BundlePath: String;
begin
  Result := '';
  BundlePath := InstalledBundlePath();
  if (GetFileAttributes(StandardBundlePath()) <> $FFFFFFFF) and
    not StandardBundleIsInstalledBundle() and CanMigrateStandardBundle() then
    BundlePath := StandardBundlePath();
  ManifestPath := BundlePath + '\PackageContents.xml';
  if not FileExists(ManifestPath) then
  begin
    if DirExists(BundlePath + '\Contents\Tools') then
      Result := BundlePath + '\Contents\Tools';
    Exit;
  end;
  if not LoadStringsFromFile(ManifestPath, Lines) then
    RaiseException('无法读取原版本加载清单，旧版设置未被修改。');
  Found := 0;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    Line := Lines[I];
    StartAt := Pos('ModuleName="', Line);
    if StartAt > 0 then
    begin
      Tail := Copy(Line, StartAt + Length('ModuleName="'), Length(Line));
      EndAt := Pos('"', Tail);
      if EndAt = 0 then
        RaiseException('原版本加载清单中的程序集路径不完整。');
      ModuleName := Copy(Tail, 1, EndAt - 1);
      if CompareText(ExtractFileName(ModuleName), 'ZYF.AutoCAD.dll') = 0 then
      begin
        Found := Found + 1;
        ModulePath := ExpandFileName(BundlePath + '\' + ModuleName);
        ContentsPath := AddBackslash(ExpandFileName(BundlePath + '\Contents'));
        if CompareText(Copy(ModulePath, 1, Length(ContentsPath)), ContentsPath) <> 0 then
          RaiseException('原版本程序集路径不在工具集目录内，旧版设置未被修改。');
        Result := AddBackslash(ExtractFilePath(ModulePath)) + 'Tools';
      end;
    end;
  end;
  if Found <> 1 then
    RaiseException('无法从原版本加载清单唯一确定工具目录，旧版设置未被修改。');
end;

procedure PreservePreviousToolData();
var
  PreviousTools, NewTools, SourcePath, DestinationPath: String;
  I: Integer;
  Names: TArrayOfString;
begin
  PreviousTools := PreviousToolDirectory();
  if PreviousTools = '' then
    Exit;
  NewTools := InstalledBundlePath() + '\Contents\' + InstallSlot + '\Tools';
  SetArrayLength(Names, 2);
  Names[0] := 'FSNDataBase';
  Names[1] := 'cad开图自动选字体.txt';
  for I := 0 to GetArrayLength(Names) - 1 do
  begin
    SourcePath := AddBackslash(PreviousTools) + Names[I];
    DestinationPath := AddBackslash(NewTools) + Names[I];
    if FileExists(SourcePath) and not FileCopy(SourcePath, DestinationPath, False) then
      RaiseException('无法复制原有工具配置：' + SourcePath + '。原文件已保留，新版尚未激活。');
  end;
end;

procedure PublishBundleManifest();
var
  Lines: TArrayOfString;
  I, MainReplacements, CloudReplacements, LinkReplacements: Integer;
  TemporaryPath, ManifestPath: String;
begin
  ExtractTemporaryFile('PackageContents.xml');
  if not LoadStringsFromFile(ExpandConstant('{tmp}\PackageContents.xml'), Lines) then
    RaiseException('无法读取插件加载清单。');
  MainReplacements := 0;
  CloudReplacements := 0;
  LinkReplacements := 0;
  for I := 0 to GetArrayLength(Lines) - 1 do
  begin
    MainReplacements := MainReplacements + StringChangeEx(Lines[I], '.\Contents\ZYF.AutoCAD.dll',
      '.\Contents\' + InstallSlot + '\ZYF.AutoCAD.dll', True);
    LinkReplacements := LinkReplacements + StringChangeEx(Lines[I], './Contents/Tools/BPLINK.lsp',
      './Contents/' + InstallSlot + '/Tools/BPLINK.lsp', True);
    CloudReplacements := CloudReplacements + StringChangeEx(Lines[I], './Contents/YCloud.dll',
      './Contents/' + InstallSlot + '/YCloud.dll', True);
  end;
  if (MainReplacements <> 1) or (CloudReplacements <> 1) or (LinkReplacements <> 1) then
    RaiseException('插件加载清单中的程序集路径不符合预期。');
  if not FileExists(InstalledBundlePath() + '\Contents\' + InstallSlot + '\YCloud.dll') then
    RaiseException('安装目录缺少云线模块 YCloud.dll。请使用完整安装包重试。');
  if not FileExists(InstalledBundlePath() + '\Contents\' + InstallSlot + '\Tools\BPLINK.lsp') then
    RaiseException('安装目录缺少图块连线脚本 BPLINK.lsp。');
  ManifestPath := InstalledBundlePath() + '\PackageContents.xml';
  TemporaryPath := InstalledBundlePath() + '\PackageContents-' + InstallSlot + '.tmp';
  if FileExists(TemporaryPath) or DirExists(TemporaryPath) then
    RaiseException('临时加载清单已存在，请重新运行安装程序。');
  try
    if not SaveStringsToUTF8FileWithoutBOM(TemporaryPath, Lines, False) then
      RaiseException('无法写入新的插件加载清单。');
    { 原子替换清单，旧版本文件仍可供已经打开的 CAD 使用。 }
    if not MoveFileEx(TemporaryPath, ManifestPath, $1 or $8) then
      RaiseException('无法更新插件加载清单；原有清单和旧版文件已保留。');
  finally
    if FileExists(TemporaryPath) then
      DeleteFile(TemporaryPath);
  end;
end;

function WaitForAutoCadClosed(): Boolean;
begin
  Result := False;
  while IsProcessRunning('acad.exe') do
  begin
    if UninstallSilent then
    begin
      Log('AutoCAD is running; uninstall cancelled without changes.');
      Exit;
    end;
    if MsgBox('卸载前请先保存图纸并关闭所有 AutoCAD 窗口。关闭后点击“重试”继续卸载；点击“取消”不会卸载软件。',
      mbInformation, MB_RETRYCANCEL or MB_DEFBUTTON2) <> IDRETRY then
      Exit;
  end;
  Result := True;
end;

function InitializeUninstall(): Boolean;
begin
  { 初始化和确认阶段不删除联接、不结束字体辅助程序。 }
  Result := WaitForAutoCadClosed();
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
  begin
    if not WaitForAutoCadClosed() then
      Abort;
    if IsProcessRunning('09 CAD开图自动选字体.exe') then
      KillProcess('09 CAD开图自动选字体.exe');
    { 文件删除前记住归属，删除后再移除联接，兼容从联接启动的卸载程序。 }
    RemoveOwnedJunction := IsDirectoryJunction(StandardBundlePath()) and
      StandardBundleIsInstalledBundle();
  end;
  if (CurUninstallStep = usPostUninstall) and RemoveOwnedJunction then
    if IsDirectoryJunction(StandardBundlePath()) then
      if not RemoveDirectory(StandardBundlePath()) then
        Log('Unable to remove the owned AutoCAD bundle junction: ' + StandardBundlePath());
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
  begin
    try
      PreservePreviousToolData();
      PublishBundleManifest();
      if not CreateBundleJunction() then
        RaiseException('无法安全使用 AutoCAD 标准插件路径，旧入口已保留或恢复。');
      RegisterAutoCadTrustedPaths();
    except
      ActivationFailure := GetExceptionMessage();
      Log('Activation failed: ' + ActivationFailure);
      if not WizardSilent() then
        MsgBox('新版文件已复制，但尚未激活；原有文件已保留。请重试或联系维护人员。' + #13#10#13#10 + ActivationFailure,
          mbError, MB_OK);
    end;
  end;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and (ActivationFailure <> '') then
  begin
    WizardForm.FinishedHeadingLabel.Caption := '新版本未激活';
    WizardForm.FinishedLabel.Caption := '新版文件已复制，但激活未完成。原有文件已保留，请重试或联系维护人员。';
  end;
end;

function GetCustomSetupExitCode(): Integer;
begin
  if ActivationFailure <> '' then
    Result := 100
  else
    Result := 0;
end;
