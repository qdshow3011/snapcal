; SnapCal Windows installer (Inno Setup 6).
; Version comes from the workflow, which reads pubspec.yaml and passes
;   iscc /DMyAppVersion=<x.y.z> /DMyAppBuild=<n> windows\installer\snapcal.iss
; The fallback below is only for manual local compiles; keep it in
; step with pubspec.yaml if you ever compile by hand.
#ifndef MyAppVersion
  #define MyAppVersion "1.1.0"
#endif
#ifndef MyAppBuild
  #define MyAppBuild "2"
#endif

#define MyAppName "拍卡记 SnapCal"
#define MyAppExeName "SnapCal.exe"
#define MyAppPublisher "SnapCal"

[Setup]
AppId={{8F3A2C41-6D7B-4E5A-9C1F-2B4D6E8A0C31}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
VersionInfoVersion={#MyAppVersion}.0
VersionInfoProductName={#MyAppName}
VersionInfoDescription={#MyAppName} 安装程序
DefaultDirName={autopf}\SnapCal
DefaultGroupName={#MyAppName}
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputBaseFilename=SnapCal-Windows-{#MyAppVersion}-Setup
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
LanguageDetectionMethod=uilanguage
ShowLanguageDialog=no
CloseApplications=yes

[Languages]
; Chinese first = default UI language. The workflow downloads the
; community ChineseSimplified.isl next to this file and defines
; CHINESE_LANG; without it the installer falls back to English.
#ifdef CHINESE_LANG
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
#endif
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"
Name: "{group}\卸载 {#MyAppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
