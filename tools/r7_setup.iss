; Build the portable directory with tools/package_desktop.py before running ISCC.
#ifndef Client
#define Client "..\dist\FZ3B-Transcribe-Windows-R7"
#endif
#define PrivateFiles "board-pin.txt,paired.py,direct.py,.env*,*.pfx,*.p12,*.pem,*.key,*.wav,*.pcm,*.log,__pycache__,*.pyc,*.gguf,*.part,*.onnx,*.safetensors,*.pt,*.bin"

[Setup]
AppId=FZ3B.Transcribe.R7.Public
AppName=FZ3B Transcribe R7 (Public)
AppVersion=3.0
AppPublisher=Ruyang Ge
VersionInfoVersion=3.0.0.0
VersionInfoProductVersion=3.0.0.0
DefaultDirName={localappdata}\Programs\FZ3B-Transcribe-R7-Public
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
OutputDir=..\dist
OutputBaseFilename=FZ3B-Transcribe-Windows-R7-Public-Setup
Compression=zip/1
WizardStyle=modern
DisableProgramGroupPage=yes
UninstallDisplayIcon={app}\runtime\pythonw.exe

[Files]
; Only package the known entry points and build directories, never a paired workstation.
Source: "{#Client}\launch.pyw"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Client}\README.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Client}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Client}\THIRD_PARTY.md"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Client}\LICENSES\*.txt"; DestDir: "{app}\LICENSES"; Flags: ignoreversion
Source: "{#Client}\FZ3B-Transcribe.cmd"; DestDir: "{app}"; Flags: ignoreversion
Source: "{#Client}\host\edge_speech\*.py"; DestDir: "{app}\host\edge_speech"; Excludes: "{#PrivateFiles}"; Flags: ignoreversion
Source: "{#Client}\runtime\*"; DestDir: "{app}\runtime"; Excludes: "{#PrivateFiles}"; Flags: ignoreversion recursesubdirs
Source: "{#Client}\qwen\manifest.json"; DestDir: "{app}\qwen"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#Client}\qwen\runtime\*.dll"; DestDir: "{app}\qwen\runtime"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#Client}\qwen\runtime\llama-server.exe"; DestDir: "{app}\qwen\runtime"; Flags: ignoreversion skipifsourcedoesntexist

Source: "{#Client}\tools\r7_polish\*.py"; DestDir: "{app}\tools\r7_polish"; Excludes: "{#PrivateFiles}"; Flags: ignoreversion
Source: "{#Client}\polish-model\system_prompt.txt"; DestDir: "{app}\polish-model"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#Client}\polish-model\LICENSE.txt"; DestDir: "{app}\polish-model"; Flags: ignoreversion skipifsourcedoesntexist
Source: "{#Client}\polish-model\NOTICE.md"; DestDir: "{app}\polish-model"; Flags: ignoreversion skipifsourcedoesntexist

[Icons]
Name: "{userdesktop}\FZ3B Transcribe R7 (Public)"; Filename: "{app}\runtime\pythonw.exe"; Parameters: "-B ""{app}\launch.pyw"""; WorkingDir: "{app}"
Name: "{userprograms}\FZ3B Transcribe R7 (Public)"; Filename: "{app}\runtime\pythonw.exe"; Parameters: "-B ""{app}\launch.pyw"""; WorkingDir: "{app}"
Name: "{userprograms}\FZ3B Transcribe R7 (Public Manual)"; Filename: "{app}\runtime\pythonw.exe"; Parameters: "-B ""{app}\launch.pyw"" --manual"; WorkingDir: "{app}"

[Run]
Filename: "{app}\runtime\pythonw.exe"; Parameters: "-B -m tools.r7_polish.download"; WorkingDir: "{app}"; Flags: skipifsilent waituntilterminated; Check: HasModelRuntime

[Code]
function HasModelRuntime: Boolean;
begin
  Result := FileExists(ExpandConstant('{app}\qwen\manifest.json')) and
            FileExists(ExpandConstant('{app}\polish-model\system_prompt.txt'));
end;
