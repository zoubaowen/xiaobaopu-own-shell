; 小宝噗（小宝科技）Windows installer. Based on GPL-3.0 open-source work; all application licenses ship in {app}.
#ifndef BundleDir
  #error BundleDir must point to the complete Windows release bundle.
#endif
#ifndef RepoRoot
  #error RepoRoot must point to the source checkout.
#endif
#ifndef OutputDir
  #error OutputDir must point to the installer output directory.
#endif
#ifndef AppVersion
  #define AppVersion "1.1.1"
#endif

[Setup]
AppId={{8F3C2A17-6D4B-4E95-9A61-2D7F0C5B8E34}
AppName=小宝噗 · 电脑版
AppVersion={#AppVersion}
AppVerName=小宝噗 · 电脑版 {#AppVersion}
AppPublisher=小宝科技
AppCopyright=Copyright (C) 2026 小宝科技. Original portions Copyright (C) 2026 ch6vip and fqapp desktop contributors. GPL-3.0.
DefaultDirName={localappdata}\Programs\XiaoBaoPu
DefaultGroupName=小宝噗
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
WizardStyle=modern
SetupIconFile={#RepoRoot}\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\fqapp.exe
UninstallDisplayName=小宝噗 · 电脑版
LicenseFile={#RepoRoot}\LICENSE
InfoAfterFile={#RepoRoot}\scripts\installer\安装说明.txt
OutputDir={#OutputDir}
OutputBaseFilename=fqapp-desktop-{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
SetupLogging=yes

[Languages]
Name: "chinesesimp"; MessagesFile: "ChineseSimplified.isl"

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; GroupDescription: "快捷方式："; Flags: unchecked

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Excludes: "*.pdb"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\小宝噗电脑版"; Filename: "{app}\fqapp.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\小宝噗电脑版"; Filename: "{app}\fqapp.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\fqapp.exe"; Description: "运行小宝噗电脑版"; Flags: nowait postinstall skipifsilent
