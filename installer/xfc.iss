; XFileConverter installer for Windows (Inno Setup 7).
;
; Installs the portable Windows bundle (the default modules) into a new folder of the user's own,
; then, on the Installing page, uses the folder's xfc-cli:
;   1. modules list                 the first start fits the folder to its new place
;   2. modules check --exit-code    when newer versions exist, asks whether to download them
;                                   (modules update -y)
;   3. modules install ... -y       the modules picked on the Select Components page
;   4. modules list                 finishes updates of core, manager and CLI staged in step 2
; A failed step 2 or 3 (offline, for example) doesn't fail the installation: the Finished page says
; what to run later, and the exit code is 100 instead of 0.
;
; Build (the CI does it in .github/workflows/installer.yml):
;   python build/installer_modules.py --tsv dist/modules.tsv --out installer
;                                     the module list (modules.tsv: next to the bundles, by bundle.py)
;   ISCC /DAppVersion=0.x.y "/DBundleDir=<unpacked zip>\XFileConverter" installer\xfc.iss
;
; Command-line options of the installer, besides Inno Setup's own (/VERYSILENT, /DIR=, /COMPONENTS=,
; /TASKS=, /LOG=, ...):
;   /UPDATE=ask|yes|no    download newer versions after installing: ask (default), always, never
;
; Uninstalling deletes the whole folder (the manager adds files to it after the installation),
; which is why the installer only installs into a new or empty folder.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef BundleDir
  #define BundleDir "..\bundle\XFileConverter"
#endif

[Setup]
AppId=XFileConverter
AppName=XFileConverter
AppVersion={#AppVersion}
AppVerName=XFileConverter
AppPublisher=XFileConverter
AppPublisherURL=https://xfileconverter.github.io/
AppSupportURL=https://github.com/XFileConverter/xfc-distribution/issues
AppUpdatesURL=https://github.com/XFileConverter/xfc-distribution/releases
VersionInfoDescription=XFileConverter installer
SetupArchitecture=x64
; the folder updates itself, so it must be the user's own: no administrator, no Program Files
PrivilegesRequired=lowest
DefaultDirName={localappdata}\XFileConverter
DisableDirPage=no
UsePreviousAppDir=no
DirExistsWarning=no
DisableProgramGroupPage=yes
ChangesEnvironment=yes
UninstallDisplayName=XFileConverter
UninstallDisplayIcon={app}\xfc-cli.exe
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
SetupLogging=yes
OutputDir=..\dist-installer
OutputBaseFilename=xfileconverter-setup-windows-x86_64

[Types]
Name: "default"; Description: "Default (the command-line converter)"
Name: "full"; Description: "All modules"
Name: "custom"; Description: "Choose modules"; Flags: iscustom

[Components]
Name: "base"; Description: "XFileConverter: core, module manager, command line (xfc-cli)"; Types: default full custom; Flags: fixed
#include "modules-components.iss"

[Tasks]
Name: "addpath"; Description: "Add XFileConverter to my Path, so xfc-cli works in every terminal"

[Files]
Source: "{#BundleDir}\*"; DestDir: "{app}"; Components: base; Flags: recursesubdirs createallsubdirs ignoreversion

[Registry]
Root: HKCU; Subkey: "Environment"; ValueType: expandsz; ValueName: "Path"; ValueData: "{olddata};{app}"; Tasks: addpath; Check: NotOnPath(ExpandConstant('{app}'))

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
const
  ExitUpdates = 10;   { xfc-cli modules check --exit-code: updates exist }
  ExitProblems = 100; { this installer: installed, but an update or a module failed }
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\XFileConverter_is1';

var
  Problems: String;

#include "modules-code.iss"

procedure SetStatus(const Text: String);
begin
  WizardForm.StatusLabel.Caption := Text;
  WizardForm.FilenameLabel.Caption := '';
  Log(Text);
end;

procedure AddProblem(const Text: String);
begin
  Problems := Problems + Text + #13#10#13#10;
  Log('Problem: ' + Text);
end;

{ Runs the folder's xfc-cli; True when it exits with 0. }
function Cli(const Params: String): Boolean;
var
  Code: Integer;
begin
  Result := Exec(ExpandConstant('{app}\xfc-cli.exe'), Params, ExpandConstant('{app}'),
    SW_HIDE, ewWaitUntilTerminated, Code);
  if Result then
    Log(Format('xfc-cli %s: exit code %d', [Params, Code]))
  else
    Log(Format('xfc-cli %s: could not start (%s)', [Params, SysErrorMessage(Code)]));
  Result := Result and (Code = 0);
end;

function NotOnPath(const Dir: String): Boolean;
var
  Paths: String;
begin
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Paths) then
    Paths := '';
  Result := Pos(';' + Uppercase(RemoveBackslashUnlessRoot(Dir)) + ';',
    ';' + Uppercase(Paths) + ';') = 0;
end;

function IsEmptyDir(const Dir: String): Boolean;
var
  F: TFindRec;
begin
  Result := True;
  if FindFirst(AddBackslash(Dir) + '*', F) then
    try
      repeat
        if (F.Name <> '.') and (F.Name <> '..') then
        begin
          Result := False;
          Break;
        end;
      until not FindNext(F);
    finally
      FindClose(F);
    end;
end;

{ An empty string when XFileConverter may be installed into Dir, else why not. }
function DirProblem(const Dir: String): String;
begin
  Result := '';
  if DirExists(Dir) and not IsEmptyDir(Dir) then
    if FileExists(AddBackslash(Dir) + 'xfc-cli.exe') then
      Result := 'XFileConverter is already installed in ' + Dir + '.' + #13#10#13#10 +
        'To update it, run: xfc-cli modules update'
    else
      Result := Dir + ' is not empty.' + #13#10#13#10 +
        'Choose a new or empty folder: uninstalling XFileConverter deletes its whole folder.';
end;

function InitializeSetup(): Boolean;
var
  Previous: String;
begin
  Result := True;
  { an installation whose folder was deleted by hand doesn't count }
  if RegQueryStringValue(HKCU, UninstallKey, 'Inno Setup: App Path', Previous) and
     FileExists(AddBackslash(Previous) + 'xfc-cli.exe') then
  begin
    SuppressibleMsgBox('XFileConverter is already installed in ' + Previous + '.' + #13#10#13#10 +
      'To update it, run: xfc-cli modules update' + #13#10 +
      'To install it again, uninstall it first (Settings > Apps).', mbInformation, MB_OK, IDOK);
    Result := False;
  end;
end;

function NextButtonClick(CurPageID: Integer): Boolean;
var
  Problem: String;
begin
  Result := True;
  if CurPageID = wpSelectDir then
  begin
    Problem := DirProblem(WizardDirValue);
    if Problem <> '' then
    begin
      SuppressibleMsgBox(Problem, mbError, MB_OK, IDOK);
      Result := False;
    end;
  end;
end;

{ The last check before anything is written (NextButtonClick may not run for a skipped page). }
function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := DirProblem(WizardDirValue);
end;

procedure OfferUpdates;
var
  Code, I: Integer;
  Output: TExecOutput;
  Answer, List: String;
begin
  Answer := Lowercase(ExpandConstant('{param:UPDATE|ask}'));
  if Answer = 'no' then
    Exit;
  SetStatus('Checking for newer versions...');
  try
    if not ExecAndCaptureOutput(ExpandConstant('{app}\xfc-cli.exe'), 'modules check --exit-code',
      ExpandConstant('{app}'), SW_SHOWNORMAL, ewWaitUntilTerminated, Code, Output) then
      Exit;
  except
    Log('modules check: ' + GetExceptionMessage);
    Exit;
  end;
  Log(Format('xfc-cli modules check --exit-code: exit code %d', [Code]));
  { 0: up to date; 1: no connection (or only cached registry data); 2: a CLI without --exit-code }
  if Code <> ExitUpdates then
    Exit;
  for I := 0 to GetArrayLength(Output.StdOut) - 1 do
    List := List + Output.StdOut[I] + #13#10;
  if (Answer <> 'yes') and (SuppressibleMsgBox('Newer versions are available:' + #13#10#13#10 +
    List + #13#10 + 'Download them now?', mbConfirmation, MB_YESNO, IDNO) <> IDYES) then
  begin
    Log('Newer versions not downloaded');
    Exit;
  end;
  SetStatus('Downloading newer versions...');
  if not Cli('modules update -y') then
    AddProblem('The newer versions could not be downloaded. Try again later: xfc-cli modules update');
end;

procedure CurStepChanged(CurStep: TSetupStep);
var
  Modules: String;
begin
  if CurStep <> ssPostInstall then
    Exit;
  WizardForm.ProgressGauge.Style := npbstMarquee;
  try
    SetStatus('Preparing XFileConverter...');
    if not Cli('modules list') then
    begin
      AddProblem('XFileConverter does not start in its folder. Please report this: ' +
        'https://github.com/XFileConverter/xfc-distribution/issues');
      Exit;
    end;
    OfferUpdates;
    Modules := SelectedModules();
    if Modules <> '' then
    begin
      SetStatus('Downloading modules:' + Modules + '...');
      if not Cli('modules install' + Modules + ' -y') then
        AddProblem('Not all modules could be installed (is there an internet connection?). ' +
          'Install them later: xfc-cli modules install' + Modules);
    end;
    SetStatus('Finishing...');
    Cli('modules list');
  finally
    WizardForm.ProgressGauge.Style := npbstNormal;
  end;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and (Problems <> '') then
  begin
    WizardForm.FinishedLabel.Caption := 'XFileConverter is installed in ' +
      ExpandConstant('{app}') + ', but:' + #13#10#13#10 + Problems;
    WizardForm.FinishedLabel.AdjustHeight;
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  if Problems <> '' then
    Result := ExitProblems
  else
    Result := 0;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Paths, Dir: String;
begin
  if CurUninstallStep <> usPostUninstall then
    Exit;
  if not RegQueryStringValue(HKCU, 'Environment', 'Path', Paths) then
    Exit;
  Dir := RemoveBackslashUnlessRoot(ExpandConstant('{app}'));
  Paths := ';' + Paths + ';';
  if StringChangeEx(Paths, ';' + Dir + ';', ';', True) > 0 then
  begin
    { the entry added on an empty Path left a leading ';' }
    while (Length(Paths) > 0) and (Paths[1] = ';') do
      Delete(Paths, 1, 1);
    while (Length(Paths) > 0) and (Paths[Length(Paths)] = ';') do
      Delete(Paths, Length(Paths), 1);
    RegWriteExpandStringValue(HKCU, 'Environment', 'Path', Paths);
  end;
end;
