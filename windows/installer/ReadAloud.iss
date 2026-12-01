; ReadAloud setup (Inno Setup 6). Per-user install, no admin rights needed.
; Built by windows\scripts\build-installer.ps1, which stages the files and runs:
;   ISCC /DArch=arm64|x64 /DAppVersion=1.1.1 /DSourceDir=<stage> /DOutputDir=<dist> /DIconFile=<ico> ReadAloud.iss
; <stage> holds app\ (self-contained dotnet publish for win-<Arch>) and models\ (voice models +
; espeak-ng for that arch).

#ifndef Arch
  #define Arch "arm64"
#endif
#ifndef AppVersion
  #define AppVersion "1.1.1"
#endif
#ifndef SourceDir
  #error SourceDir must be defined (staged folder with app\ and models\)
#endif
#ifndef OutputDir
  #define OutputDir "."
#endif
#ifndef IconFile
  #define IconFile "..\src\ReadAloud\ReadAloud.ico"
#endif

#if Arch == "arm64"
  #define ArchAllowed "arm64"
  #define ArchLabel "Windows on ARM64"
#elif Arch == "x64"
  ; x64compatible also allows ARM64 PCs, which run x64 apps under emulation
  #define ArchAllowed "x64compatible"
  #define ArchLabel "Windows x64"
#else
  #error Arch must be arm64 or x64
#endif

[Setup]
AppId={{6F0B8E57-5C2A-4D41-9B0E-3A2F7C1D8E21}
AppName=ReadAloud
AppVersion={#AppVersion}
AppVerName=ReadAloud {#AppVersion} ({#ArchLabel})
AppPublisher=HP_TTS
AppPublisherURL=https://github.com/HosseinParahi/HP_TTS
AppSupportURL=https://github.com/HosseinParahi/HP_TTS/issues
AppUpdatesURL=https://github.com/HosseinParahi/HP_TTS/releases
VersionInfoVersion={#AppVersion}
VersionInfoDescription=ReadAloud setup
PrivilegesRequired=lowest
ArchitecturesAllowed={#ArchAllowed}
ArchitecturesInstallIn64BitMode={#ArchAllowed}
DefaultDirName={localappdata}\Programs\ReadAloud
DisableProgramGroupPage=yes
DisableReadyPage=no
OutputDir={#OutputDir}
OutputBaseFilename=ReadAloud-Setup-{#AppVersion}-win-{#Arch}
SetupIconFile={#IconFile}
UninstallDisplayIcon={app}\ReadAloud.exe
UninstallDisplayName=ReadAloud
WizardStyle=modern
Compression=lzma2
SolidCompression=yes
; ReadAloud is closed by [Code] below (taskkill by exe name), not by Restart Manager.
CloseApplications=no

[Tasks]
Name: "startup"; Description: "Start ReadAloud when I sign in to Windows"; Flags: unchecked

[Files]
Source: "{#SourceDir}\app\*"; DestDir: "{app}"; Flags: recursesubdirs ignoreversion
Source: "{#SourceDir}\models\*"; DestDir: "{app}\models"; Flags: recursesubdirs ignoreversion

[Icons]
Name: "{userprograms}\ReadAloud"; Filename: "{app}\ReadAloud.exe"; WorkingDir: "{app}"; Comment: "Read selected text aloud (Ctrl+Alt+R)"

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "ReadAloud"; ValueData: """{app}\ReadAloud.exe"""; Tasks: startup; Flags: uninsdeletevalue

[Run]
Filename: "{app}\ReadAloud.exe"; Description: "Start ReadAloud now"; Flags: nowait postinstall skipifsilent

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
// Close a running ReadAloud (only processes named ReadAloud.exe) so its files can be replaced/removed.
procedure CloseReadAloud();
var
  ResultCode: Integer;
begin
  Exec(ExpandConstant('{sys}\taskkill.exe'), '/F /IM ReadAloud.exe', '', SW_HIDE, ewWaitUntilTerminated, ResultCode);
  Sleep(500);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  CloseReadAloud();
  Result := '';
end;

function InitializeUninstall(): Boolean;
begin
  CloseReadAloud();
  Result := True;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  RunValue, Data: String;
  RemoveSettings: Boolean;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    // Start-at-sign-in can also be switched on from the app's Settings window: remove it if it
    // points at this install.
    if RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ReadAloud', RunValue) then
      if Pos(Lowercase(ExpandConstant('{app}')), Lowercase(RunValue)) > 0 then
        RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'ReadAloud');

    // Settings and log in %APPDATA%\ReadAloud: ask (interactive); silent uninstall removes them
    // only with /REMOVESETTINGS=1.
    Data := ExpandConstant('{userappdata}\ReadAloud');
    if DirExists(Data) then
    begin
      if UninstallSilent() then
        RemoveSettings := ExpandConstant('{param:REMOVESETTINGS|0}') = '1'
      else
        RemoveSettings := MsgBox('Also remove your ReadAloud settings and log?' + #13#10 + Data,
          mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES;
      if RemoveSettings then
        DelTree(Data, True, True, True);
    end;
  end;
end;
