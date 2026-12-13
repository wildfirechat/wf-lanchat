; WFLanChat Windows 安装包脚本（Inno Setup 6）
;
; 构建步骤：
;   1. flutter build windows --release
;   2. 安装 Inno Setup 6（https://jrsoftware.org/isdl.php）
;   3. iscc windows\packaging\setup.iss
;      （或在本文件目录右键 Compile）
; 产物：build\installer\WFLanChat-Setup-<版本>.exe
;
; 语言：与应用内 11 种 l10n 对应（en/zh/zh_hant/ja/ko/de/fr/es/pt/ru/ar）。
; 简繁中文的 isl 未随 Inno Setup 6.7.3 安装包分发，已下载官方翻译
; 放入本目录 languages/ 下（来源 jrsoftware/issrc，6.5.0+ 适用）。

#define MyAppName "WFLanChat"
; 一键脚本通过 /DMyAppVersion 传入 pubspec.yaml 中的版本号；手动编译时使用这里的默认值
#ifndef MyAppVersion
#define MyAppVersion "1.0.1"
#endif
#define MyAppPublisher "WFLanChat"
; AppId 用于升级/卸载识别，切勿修改
#define MyAppId "{{2356CCA3-B65E-42DB-8B94-A9C1A68A972D}"

[Setup]
AppId={#MyAppId}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\{#MyAppName}
DefaultGroupName={#MyAppName}
; 默认安装到当前用户目录（%LOCALAPPDATA%\Programs），全程不需要管理员权限；
; 有需要的用户仍可在安装界面选择"为所有用户安装"
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\build\installer
OutputBaseFilename={#MyAppName}-Setup-{#MyAppVersion}
SetupIconFile=..\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\WFLanChat.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
; 升级安装时自动关闭运行中的旧实例（配合单实例，避免文件占用）
CloseApplications=yes
RestartApplications=no
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0

[Languages]
Name: "english";            MessagesFile: "compiler:Default.isl"
Name: "chinesesimplified";  MessagesFile: "languages\ChineseSimplified.isl"
Name: "chinesetraditional"; MessagesFile: "languages\ChineseTraditional.isl"
Name: "japanese";           MessagesFile: "compiler:Languages\Japanese.isl"
Name: "korean";             MessagesFile: "compiler:Languages\Korean.isl"
Name: "german";             MessagesFile: "compiler:Languages\German.isl"
Name: "french";             MessagesFile: "compiler:Languages\French.isl"
Name: "spanish";            MessagesFile: "compiler:Languages\Spanish.isl"
Name: "brazilianportuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"
Name: "russian";            MessagesFile: "compiler:Languages\Russian.isl"
Name: "arabic";             MessagesFile: "compiler:Languages\Arabic.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Release 目录整体打包（exe + 全部 dll + data + libwebrtc.dll）
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; \
  Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\WFLanChat.exe"
Name: "{group}\{cm:UninstallProgram,{#MyAppName}}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\WFLanChat.exe"; Tasks: desktopicon

[Run]
; flameshot 依赖 VC++ 2015-2022 x64 运行时。已内置 DLL 通常够用，
; 这里兜底：注册表检测到未安装时才静默安装 vc_redist（缺运行时的
; 机器上 flameshot 起不来）。注意 per-user 安装（无管理员权限）时
; vc_redist 自身会安装失败，此时依赖内置 DLL。
Filename: "{app}\flameshot\vc_redist.x64.exe"; Parameters: "/install /quiet /norestart"; \
  Check: VCRedistNeedsInstall; Flags: waituntilterminated runhidden
Filename: "{app}\WFLanChat.exe"; Description: "{cm:LaunchProgram,{#StringChange(MyAppName, '&', '&&')}}"; \
  Flags: nowait postinstall skipifsilent

[Code]
// 检查 VC++ 2015-2022 x64 运行时是否已安装（读 HKLM 不需要管理员权限）
function VCRedistNeedsInstall: Boolean;
var
  Installed: Cardinal;
begin
  Result := not RegQueryDWordValue(HKLM,
    'SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64',
    'Installed', Installed) or (Installed <> 1);
end;
