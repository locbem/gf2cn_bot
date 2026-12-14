; Bộ cài Windows, CI biên dịch bằng Inno Setup.
#ifndef MyAppVersion
  #define MyAppVersion "1.0.0"
#endif

[Setup]
AppName=GF2 Wiki
AppVersion={#MyAppVersion}
AppPublisher=locbem
DefaultDirName={autopf}\GF2Wiki
DefaultGroupName=GF2 Wiki
DisableProgramGroupPage=yes
OutputDir=..\build\installer
OutputBaseFilename=gf2-wiki-windows-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible

[Tasks]
Name: "desktopicon"; Description: "Tạo shortcut ngoài Desktop"; Flags: unchecked

[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{group}\GF2 Wiki"; Filename: "{app}\gf2_wiki.exe"
Name: "{autodesktop}\GF2 Wiki"; Filename: "{app}\gf2_wiki.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\gf2_wiki.exe"; Description: "Mở GF2 Wiki"; Flags: nowait postinstall skipifsilent
