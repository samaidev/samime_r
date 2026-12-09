; wrapper.iss — SamAI 通用 Windows 包装器
; 所有参数经 ISCC /D 注入：
;   /DMyAppName=... /DAppId=... /DExeName=... /DMyAppVersion=...
;   /DOutputBaseFilename=... /DCnMessages=<isl> [/DExeDesc=...]
; 载荷放在本文件同级的 stage\ 目录（递归整包安装到 {app}）。

#ifndef MyAppName
#define MyAppName "SamAI App"
#endif
#ifndef AppId
#define AppId "SAMAI-APP-2026"
#endif
#ifndef ExeName
#define ExeName "app.exe"
#endif
#ifndef MyAppVersion
#define MyAppVersion "0.0.0"
#endif
; 可选：安装完成后执行 {app} 里的脚本（例如 samime 的 install.ps1 做 TSF 注册）
#ifndef PostInstallArgs
#define PostInstallArgs "-SkipBuild"
#endif
#ifndef OutputBaseFilename
#define OutputBaseFilename "setup-{#MyAppVersion}"
#endif
; [ico] 载荷里带了产品自己的 .ico 时才传 /DIcoName=xxx.ico（可缺省）：
; 快捷方式 + 卸载项图标都用它。此前不传 → 快捷方式回落 exe 图标，
; 而 Go 产物多半没链图标资源，桌面就显示成通用白框（SamIME 踩坑）。
; 没传时不定义 IcoName，下面用 #ifdef 分支保持旧行为。

[Setup]
AppId={#AppId}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=samai.cc
AppPublisherURL=https://samai.cc
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
OutputDir=dist
OutputBaseFilename={#OutputBaseFilename}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
#ifdef IcoName
UninstallDisplayIcon={app}\{#IcoName}
#else
UninstallDisplayIcon={app}\{#ExeName}
#endif
ArchitecturesInstallIn64BitMode=x64compatible
ArchitecturesAllowed=x64compatible
SetupLogging=yes

#ifdef CnMessages
[Languages]
Name: "chinesesimp"; MessagesFile: "{#CnMessages}"
Name: "english"; MessagesFile: "compiler:Default.isl"
#else
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "stage\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion

#ifdef IcoName
[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#ExeName}"; IconFilename: "{app}\{#IcoName}"; IconIndex: 0
Name: "{group}\卸载 {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#ExeName}"; IconFilename: "{app}\{#IcoName}"; IconIndex: 0; Tasks: desktopicon
#else
[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#ExeName}"
Name: "{group}\卸载 {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#ExeName}"; Tasks: desktopicon
#endif

[Run]
Filename: "{app}\{#ExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
#ifdef PostInstallScript
Filename: "{sys}\WindowsPowerShell\v1.0\powershell.exe"; Parameters: "-NoProfile -ExecutionPolicy Bypass -File ""{app}\{#PostInstallScript}"" {#PostInstallArgs}"; Flags: runhidden waituntilterminated; StatusMsg: "{#MyAppName}: registering components..."
#endif

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
function InitializeSetup(): Boolean;
var
  ResultCode: Integer;
begin
  { 安装前先结束正在运行的同名程序：否则覆盖 exe 时 Inno 会报
    "DeleteFile failed; code 5"，静默安装直接以 exit 5 失败。 }
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM {#ExeName}', '',
       SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(800);
  Result := True;
end;
