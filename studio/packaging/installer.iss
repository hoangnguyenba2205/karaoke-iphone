[Setup]
AppId={{8F0B5C1E-6C1B-4B7D-9C55-2A7B0E6D41A3}
AppName=Karaoke Studio
AppVersion=0.2.0
AppPublisher=Karaoke
DefaultDirName={autopf}\Karaoke Studio
DisableProgramGroupPage=yes
DisableDirPage=auto
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
OutputDir=..\dist
OutputBaseFilename=KaraokeStudio-Setup
SetupIconFile=icon.ico
UninstallDisplayIcon={app}\KaraokeStudio.exe
Compression=lzma2/normal
SolidCompression=yes
LZMANumBlockThreads=4
WizardStyle=modern
CloseApplications=force

[Files]
Source: "..\dist\KaraokeStudio\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion

[InstallDelete]
Type: filesandordirs; Name: "{app}\_internal"

[Icons]
Name: "{autoprograms}\Karaoke Studio"; Filename: "{app}\KaraokeStudio.exe"
Name: "{autodesktop}\Karaoke Studio"; Filename: "{app}\KaraokeStudio.exe"

[Run]
; Chỉ mở cho các máy trong cùng mạng nhà, để iPhone gửi và tải bài được.
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Karaoke Studio"""; Flags: runhidden
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall add rule name=""Karaoke Studio"" dir=in action=allow protocol=TCP localport=8765 remoteip=localsubnet program=""{app}\KaraokeStudio.exe"""; Flags: runhidden
Filename: "{app}\KaraokeStudio.exe"; Description: "Mở Karaoke Studio"; Flags: postinstall nowait runasoriginaluser

[UninstallRun]
Filename: "{sys}\netsh.exe"; Parameters: "advfirewall firewall delete rule name=""Karaoke Studio"""; Flags: runhidden; RunOnceId: "Firewall"
