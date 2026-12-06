; Make4K installer (Inno Setup 6). Build it with tools/package.ps1, which
; passes the version from pubspec.yaml and the folder of the release build:
;   ISCC /DAppVersion=1.2.0 /DAppBuild=3 /DSourceDir=<Release folder> /DOutputDir=<dist> installer\make4k.iss
; Installs per user (no admin prompt) into %LOCALAPPDATA%\Programs\Make4K.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef AppBuild
  #define AppBuild "0"
#endif
#ifndef SourceDir
  #define SourceDir AddBackslash(SourcePath) + "..\build\windows\x64\runner\Release"
#endif
#ifndef OutputDir
  #define OutputDir AddBackslash(SourcePath) + "..\dist"
#endif

#if !FileExists(AddBackslash(SourceDir) + "make4k.exe")
  #error "make4k.exe not found in SourceDir: run flutter build windows --release first"
#endif

[Setup]
; Never change AppId: Windows uses it to recognise upgrades and the uninstaller.
AppId={{76554916-B721-46DA-BF9D-DB93568459C9}
AppName=Make4K
AppVersion={#AppVersion}
AppVerName=Make4K {#AppVersion}
AppPublisher=NerdyApps
AppPublisherURL=https://github.com/mkhafaga/make4k
AppSupportURL=https://github.com/mkhafaga/make4k/issues
AppCopyright=Copyright (c) 2026 mkhafaga (NerdyApps)
VersionInfoVersion={#AppVersion}.{#AppBuild}
VersionInfoProductName=Make4K
VersionInfoDescription=Make4K Setup

; Per-user install: no admin rights and no UAC prompt.
PrivilegesRequired=lowest
DefaultDirName={localappdata}\Programs\Make4K
DisableProgramGroupPage=yes
UsePreviousAppDir=yes

; 64-bit Windows 10 or later only (Flutter and the AI engine need both).
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0

LicenseFile={#SourcePath}..\LICENSE
SetupIconFile={#SourcePath}..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\make4k.exe
UninstallDisplayName=Make4K
WizardStyle=modern

; Close a running Make4K (and its AI helpers) before replacing its files.
CloseApplications=yes
RestartApplications=no

OutputDir={#OutputDir}
OutputBaseFilename=Make4K-{#AppVersion}-setup
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[InstallDelete]
; Upgrades: remove what the previous version installed, so files a newer
; version no longer ships (old models, renamed DLLs, Flutter assets) don't
; linger. Only the app's own folders and files, never the whole directory,
; and only when upgrading Make4K in the same folder: a fresh install may go
; into a folder that already holds other files with these names.
Type: filesandordirs; Name: "{app}\data"; Check: IsUpgradeInPlace
Type: filesandordirs; Name: "{app}\engine"; Check: IsUpgradeInPlace
Type: files; Name: "{app}\*.dll"; Check: IsUpgradeInPlace
Type: files; Name: "{app}\*.json"; Check: IsUpgradeInPlace

[Files]
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#SourcePath}..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Make4K"; Filename: "{app}\make4k.exe"
Name: "{autodesktop}\Make4K"; Filename: "{app}\make4k.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\make4k.exe"; Description: "{cm:LaunchProgram,Make4K}"; Flags: nowait postinstall skipifsilent

[Code]
const
  // Where Setup records this app's install (per user). Keep the GUID in step with AppId.
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{76554916-B721-46DA-BF9D-DB93568459C9}_is1';
  // Held by a running make4k.exe; keep in step with windows/runner/main.cpp.
  AppRunningMutex = 'Make4K.AppRunning';

// True when Make4K is already installed in the folder being installed to, so
// [InstallDelete] only ever clears a previous Make4K's own files.
function IsUpgradeInPlace(): Boolean;
var
  Previous: String;
begin
  Result := RegQueryStringValue(HKCU, UninstallKey, 'Inno Setup: App Path', Previous) and
    (CompareText(RemoveBackslashUnlessRoot(Previous), RemoveBackslashUnlessRoot(ExpandConstant('{app}'))) = 0) and
    FileExists(ExpandConstant('{app}\make4k.exe'));
end;

// The uninstaller doesn't close running apps the way Setup does (Restart
// Manager), so a running Make4K would keep its files locked and they'd be
// left behind with no uninstall entry. make4k.exe holds this mutex while it
// runs (windows/runner/main.cpp); ask to close it first. A silent uninstall
// stops instead (nonzero exit code) and removes nothing.
function InitializeUninstall(): Boolean;
begin
  Result := True;
  while Result and CheckForMutexes(AppRunningMutex) do
    if UninstallSilent() or (MsgBox('Make4K is running. Close it, then click OK to uninstall it.',
        mbError, MB_OKCANCEL) <> IDOK) then
      Result := False;
end;
