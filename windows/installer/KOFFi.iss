#ifndef MyAppVersion
  #define MyAppVersion "2.27"
#endif
#ifndef Arch
  #define Arch "x64"
#endif
#ifndef PublishDir
  #define PublishDir "..\publish\KOFFi-2.27-win-x64"
#endif

[Setup]
AppId={{7B2E4E4A-8D61-4F3D-9E71-9E402B7A1C12}
AppName=KOFFi
AppVersion={#MyAppVersion}
AppVerName=KOFFi {#MyAppVersion} ({#Arch})
AppPublisher=KOFFi
DefaultDirName={localappdata}\Programs\KOFFi
DefaultGroupName=KOFFi
UsePreviousAppDir=yes
UsePreviousGroup=yes
UsePreviousTasks=yes
OutputDir=..\dist
OutputBaseFilename=KOFFi-Setup-{#MyAppVersion}-{#Arch}
SetupIconFile=..\Resources\Icons\AppIcon.ico
UninstallDisplayIcon={app}\KOFFi.exe
UninstallDisplayName=KOFFi
Compression=lzma2/ultra64
SolidCompression=yes
#if Arch == "arm64"
ArchitecturesAllowed=arm64
ArchitecturesInstallIn64BitMode=arm64
#else
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
#endif
PrivilegesRequired=lowest
ChangesAssociations=yes
CloseApplications=yes
CloseApplicationsFilter=KOFFi.exe
RestartApplications=no
WizardStyle=modern

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "Создать ярлык на Рабочем столе"; GroupDescription: "Дополнительно:"
Name: "ipaassoc"; Description: "Открывать файлы .ipa в KOFFi"; GroupDescription: "Дополнительно:"

[Files]
Source: "{#PublishDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\KOFFi"; Filename: "{app}\KOFFi.exe"
Name: "{autodesktop}\KOFFi"; Filename: "{app}\KOFFi.exe"; Tasks: desktopicon

[Registry]
Root: HKA; Subkey: "Software\Classes\.ipa"; ValueType: string; ValueName: ""; ValueData: "KOFFi.IPAFile"; Flags: uninsdeletevalue; Tasks: ipaassoc
Root: HKA; Subkey: "Software\Classes\KOFFi.IPAFile"; ValueType: string; ValueName: ""; ValueData: "iOS App Package (.ipa)"; Flags: uninsdeletekey; Tasks: ipaassoc
Root: HKA; Subkey: "Software\Classes\KOFFi.IPAFile\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\KOFFi.exe,0"; Tasks: ipaassoc
Root: HKA; Subkey: "Software\Classes\KOFFi.IPAFile\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\KOFFi.exe"" ""%1"""; Tasks: ipaassoc

[Run]
Filename: "{app}\KOFFi.exe"; Description: "Запустить KOFFi"; Flags: nowait postinstall skipifsilent

[Code]
function GetInstalledVersion(): String;
begin
  Result := '';
  if not RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{7B2E4E4A-8D61-4F3D-9E71-9E402B7A1C12}_is1', 'DisplayVersion', Result) then
    RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\KOFFi', 'DisplayVersion', Result);
end;

procedure InitializeWizard();
var
  PrevVer: String;
begin
  PrevVer := GetInstalledVersion();
  if PrevVer <> '' then
  begin
    WizardForm.WelcomeLabel1.Caption := 'Обновление KOFFi (' + PrevVer + ' → {#MyAppVersion})';
    WizardForm.WelcomeLabel2.Caption :=
      'Программа установки обновит KOFFi до версии {#MyAppVersion}.' + #13#10 + #13#10 +
      'Ваши аккаунты Apple, зашифрованный сейф токенов, скачанные файлы и настройки полностью сохранятся.';
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
  begin
    // Remove legacy self-registered Uninstall key so KOFFi never appears twice in Control Panel
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Uninstall\KOFFi');
    SaveStringToFile(ExpandConstant('{app}\installed_version.txt'), '{#MyAppVersion}', False);
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  DataDir: String;
begin
  if CurUninstallStep = usPostUninstall then
  begin
    RegDeleteKeyIncludingSubkeys(HKCU, 'Software\Classes\AppUserModelId\KOFFi.Windows.Desktop');
    DataDir := ExpandConstant('{localappdata}\KOFFi');
    if DirExists(DataDir) and not UninstallSilent() then
    begin
      if MsgBox(
        'Удалить также локальные данные KOFFi (аккаунты, зашифрованный сейф токенов, настройки и кэш иконок)?' + #13#10 + #13#10 +
        'Нажмите «Нет», если планируете переустановить KOFFi позже и хотите сохранить настройки.',
        mbConfirmation, MB_YESNO or MB_DEFBUTTON2) = IDYES then
      begin
        DelTree(DataDir, True, True, True);
      end;
    end;
  end;
end;
