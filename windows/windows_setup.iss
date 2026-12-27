#define SourcePath ".."

#ifndef FLADDER_VERSION
  #define FLADDER_VERSION "latest"
#endif

[Setup]
AppId={{7B4A9E21-4F3C-4D82-A915-2C8E6B1D0F43}
AppName="Fladder Danmu"
AppVersion={#FLADDER_VERSION}
AppPublisher="FladderDanmu"
AppPublisherURL="https://github.com/JiaYao-DM/fladder-danmu"
AppSupportURL="https://github.com/JiaYao-DM/fladder-danmu"
AppUpdatesURL="https://github.com/JiaYao-DM/fladder-danmu"
DefaultDirName={localappdata}\Programs\FladderDanmu
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputBaseFilename=fladder_danmu_setup
Compression=lzma
SolidCompression=yes
WizardStyle=modern

SetupLogging=yes
UninstallLogging=yes
UninstallDisplayName="Fladder Danmu"
UninstallDisplayIcon={app}\fladder.exe
SetupIconFile="{#SourcePath}\icons\production\fladder_icon.ico"
LicenseFile="{#SourcePath}\LICENSE"
WizardImageFile={#SourcePath}\assets\windows-installer\fladder-installer-100.bmp,{#SourcePath}\assets\windows-installer\fladder-installer-125.bmp,{#SourcePath}\assets\windows-installer\fladder-installer-150.bmp

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#SourcePath}\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\Fladder Danmu"; Filename: "{app}\fladder.exe"
Name: "{autodesktop}\Fladder Danmu"; Filename: "{app}\fladder.exe"; Tasks: desktopicon

[Registry]
Root: HKA; Subkey: "Software\Classes\fladderdanmu"; ValueType: string; ValueName: ""; ValueData: "URL:Fladder Danmu"; Flags: uninsdeletekey
Root: HKA; Subkey: "Software\Classes\fladderdanmu"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKA; Subkey: "Software\Classes\fladderdanmu\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: """{app}\fladder.exe"",0"
Root: HKA; Subkey: "Software\Classes\fladderdanmu\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\fladder.exe"" ""%1"""

[Run]
Filename: "{app}\fladder.exe"; Description: "{cm:LaunchProgram,Fladder Danmu}"; Flags: nowait postinstall skipifsilent

[Code]
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  case CurUninstallStep of
    usUninstall:
      begin
        if MsgBox('Would you like to delete the application''s data? This action cannot be undone. Synced files will remain unaffected.', mbConfirmation, MB_YESNO) = IDYES then
        begin
            if DelTree(ExpandConstant('{localappdata}\FladderDanmu'), True, True, True) = False then
            begin
                Log(ExpandConstant('{localappdata}\FladderDanmu could not be deleted. Skipping...'));
            end;
        end;
      end;
  end;
end;
