; Inno Setup installer script for Rentgen (Windows x64).
; Pass /DAppVersion=1.0.0 /DSourceDir=... /DOutputDir=... /DOutputBaseFilename=...

#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir "..\..\dist-windows"
#endif
#ifndef OutputBaseFilename
  #define OutputBaseFilename "rentgen-windows-x64-setup"
#endif

[Setup]
AppId={{9F2B7C44-7A3D-4B5D-9E88-2E1C8B4C6D11}
AppName=Rentgen
AppVersion={#AppVersion}
AppPublisher=Rentgen
AppPublisherURL=https://github.com/XuliGan4eg2006/rentgen
DefaultDirName={autopf}\Rentgen
DefaultGroupName=Rentgen
AllowNoIcons=yes
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\rentgen.exe
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
CloseApplications=yes
RestartApplications=no

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Rentgen"; Filename: "{app}\rentgen.exe"
Name: "{group}\{cm:UninstallProgram,Rentgen}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\Rentgen"; Filename: "{app}\rentgen.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\rentgen.exe"; Description: "{cm:LaunchProgram,Rentgen}"; Flags: nowait postinstall skipifsilent
