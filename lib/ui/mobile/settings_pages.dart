import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../widgets/app_toast.dart';
import '../widgets/input_hint.dart';
import '../widgets/turn_server_editor.dart';
import '../widgets/legal_document_page.dart';

/// 修改昵称页
class EditNamePage extends ConsumerStatefulWidget {
  final String initialName;

  const EditNamePage({super.key, required this.initialName});

  @override
  ConsumerState<EditNamePage> createState() => _EditNamePageState();
}

class _EditNamePageState extends ConsumerState<EditNamePage> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('editNickname')),
        actions: [
          TextButton(
            onPressed: _save,
            child: Text(context.tr('save')),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(
            hint: appHint(context, context.tr('inputDisplayName')),
            border: const OutlineInputBorder(),
          ),
        ),
      ),
    );
  }

  void _save() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) {
      ref.read(chatServiceProvider).setDisplayName(name);
      // 让「我的」页头部的昵称立即刷新（MyDeviceInfo 对象是可变的，
      // provider 不会自动重发，需要手动失效重建）
      ref.invalidate(myDeviceInfoProvider);
    }
    Navigator.pop(context);
  }
}

/// 系统设置页（移动端）：端口设置 / 文件传输 / 语音转文字服务地址，
/// 与桌面端"设置-系统设置"对齐，合并为一页分组展示。
class SystemSettingsPage extends StatelessWidget {
  const SystemSettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('systemSettings'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const _PortSettingsSection(),
          const SizedBox(height: 24),
          const _FileTransferSettingsSection(),
          const SizedBox(height: 24),
          const _VoiceServiceSettingsSection(),
          const SizedBox(height: 24),
          _SettingsSection(
            title: context.tr('turnServers'),
            description: context.tr('turnServersDesc'),
            child: const TurnServerEditor(),
          ),
        ],
      ),
    );
  }
}

/// 系统设置分组：小标题 + 可选说明 + 内容
class _SettingsSection extends StatelessWidget {
  final String title;
  final String? description;
  final Widget child;

  const _SettingsSection({
    required this.title,
    this.description,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w500,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        if (description != null) ...[
          const SizedBox(height: 4),
          // 描述里的链接渲染成超链接，点击用系统浏览器打开
          LinkifiedDescriptionText(description!,
              style: const TextStyle(fontSize: 12)),
        ],
        const SizedBox(height: 8),
        child,
      ],
    );
  }
}

/// 端口设置分组
class _PortSettingsSection extends ConsumerStatefulWidget {
  const _PortSettingsSection();

  @override
  ConsumerState<_PortSettingsSection> createState() =>
      _PortSettingsSectionState();
}

class _PortSettingsSectionState extends ConsumerState<_PortSettingsSection> {
  late final Future<(int, int)> _portsFuture;
  late final TextEditingController _udpController;
  late final TextEditingController _tcpController;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _udpController = TextEditingController();
    _tcpController = TextEditingController();
    final service = ref.read(chatServiceProvider);
    _portsFuture = Future.wait([service.getUdpPort(), service.getTcpPort()])
        .then((ports) => (ports[0], ports[1]));
  }

  @override
  void dispose() {
    _udpController.dispose();
    _tcpController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SettingsSection(
      title: context.tr('portSettings'),
      child: FutureBuilder<(int, int)>(
        future: _portsFuture,
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!_loaded) {
            _udpController.text = snapshot.data!.$1.toString();
            _tcpController.text =
                snapshot.data!.$2 == 0 ? '' : snapshot.data!.$2.toString();
            _loaded = true;
          }
          return Column(
            children: [
              TextField(
                controller: _udpController,
                decoration: InputDecoration(
                  labelText: context.tr('udpPort'),
                  hint: appHint(
                    context,
                    context.tr('defaultUdpPort'),
                    fontSize: 14,
                  ),
                  border: const OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _tcpController,
                decoration: InputDecoration(
                  labelText: context.tr('tcpPort'),
                  hint: appHint(
                    context,
                    context.tr('tcpPortHint'),
                    fontSize: 14,
                  ),
                  border: const OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: _save,
                  child: Text(context.tr('save')),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _save() async {
    final udpText = _udpController.text.trim();
    final tcpText = _tcpController.text.trim();

    final newUdpPort = int.tryParse(udpText);
    if (newUdpPort == null || newUdpPort < 1024 || newUdpPort > 65535) {
      _showSnackBar(context.tr('udpPortInvalid'), type: AppToastType.error);
      return;
    }

    final newTcpPort = tcpText.isEmpty ? 0 : int.tryParse(tcpText);
    if (newTcpPort == null ||
        newTcpPort < 0 ||
        newTcpPort > 65535 ||
        (newTcpPort != 0 && newTcpPort < 1024)) {
      _showSnackBar(context.tr('tcpPortInvalid'), type: AppToastType.error);
      return;
    }

    final service = ref.read(chatServiceProvider);
    await service.setUdpPort(newUdpPort);
    await service.setTcpPort(newTcpPort);
    await service.restart();

    if (mounted) {
      _showSnackBar(context.tr('portSavedRestarted'), type: AppToastType.success);
    }
  }

  void _showSnackBar(
    String message, {
    AppToastType type = AppToastType.info,
  }) {
    showAppSnackBar(context, message, type: type);
  }
}

/// 关于页
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('about'))),
      body: FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (context, snapshot) {
          final packageInfo = snapshot.data;
          if (packageInfo == null) {
            return const Center(child: CircularProgressIndicator());
          }
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(context.trp('appNameLabel', {'value': packageInfo.appName})),
                const SizedBox(height: 8),
                Text(context.trp('versionLabel', {'value': packageInfo.version})),
                const SizedBox(height: 8),
                Text(context.trp('packageLabel', {'value': packageInfo.packageName})),
                const SizedBox(height: 16),
                SelectableText(context.tr('contactAuthorLabel')),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('enterprisePromoTitle'),
                      style: const TextStyle(fontSize: 14)),
                  subtitle: Text(
                    'https://www.qxim.cn',
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  trailing: const Icon(Icons.open_in_new, size: 18),
                  onTap: () => launchUrl(
                    Uri.parse('https://www.qxim.cn'),
                    mode: LaunchMode.externalApplication,
                  ),
                ),
                const Divider(height: 32),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('userAgreement'),
                      style: const TextStyle(fontSize: 14)),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => openLegalDocument(
                    context,
                    title: context.tr('userAgreement'),
                    assetBaseName: 'user_agreement',
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(context.tr('privacyPolicy'),
                      style: const TextStyle(fontSize: 14)),
                  trailing: const Icon(Icons.chevron_right, size: 20),
                  onTap: () => openLegalDocument(
                    context,
                    title: context.tr('privacyPolicy'),
                    assetBaseName: 'privacy_policy',
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 文件传输分组（移动端）：自动接收文件开关。
/// 保存路径设置仅桌面端提供（移动端应用目录用户不可见，无配置意义）。
class _FileTransferSettingsSection extends ConsumerStatefulWidget {
  const _FileTransferSettingsSection();

  @override
  ConsumerState<_FileTransferSettingsSection> createState() =>
      _FileTransferSettingsSectionState();
}

class _FileTransferSettingsSectionState
    extends ConsumerState<_FileTransferSettingsSection> {
  @override
  Widget build(BuildContext context) {
    final settings = ref.read(chatServiceProvider).settingsService;
    return _SettingsSection(
      title: context.tr('fileTransfer'),
      child: FutureBuilder<bool>(
        future: settings.getAutoAcceptFiles(),
        builder: (context, snapshot) {
          final autoAccept = snapshot.data ?? true;
          return SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(context.tr('autoAcceptFiles'),
                style: const TextStyle(fontSize: 14)),
            subtitle: Text(context.tr('autoAcceptFilesDesc'),
                style: const TextStyle(fontSize: 12)),
            value: autoAccept,
            onChanged: (value) async {
              await settings.setAutoAcceptFiles(value);
              if (mounted) setState(() {});
            },
          );
        },
      ),
    );
  }
}

/// 语音转文字服务地址分组：wf-voice 语音识别服务地址。
/// 空 = 未配置，语音消息"转文字"菜单点击时会提示去设置。
class _VoiceServiceSettingsSection extends ConsumerStatefulWidget {
  const _VoiceServiceSettingsSection();

  @override
  ConsumerState<_VoiceServiceSettingsSection> createState() =>
      _VoiceServiceSettingsSectionState();
}

class _VoiceServiceSettingsSectionState
    extends ConsumerState<_VoiceServiceSettingsSection> {
  final TextEditingController _controller = TextEditingController();
  bool _loaded = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.read(chatServiceProvider).settingsService;
    return _SettingsSection(
      title: context.tr('voiceService'),
      description: context.tr('voiceServiceUrlDesc'),
      child: FutureBuilder<String?>(
        future: settings.getVoiceServerUrl(),
        builder: (context, snapshot) {
          // 未配置时 future 结果是 null，hasData 恒为 false（null 不算 data），
          // 必须用 connectionState 判断加载完成，否则界面一直转圈
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (!_loaded) {
            _controller.text = snapshot.data ?? '';
            _loaded = true;
          }
          return Column(
            children: [
              TextField(
                controller: _controller,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  labelText: context.tr('voiceServiceUrl'),
                  hint: appHint(
                    context,
                    context.tr('voiceServiceUrlHint'),
                    fontSize: 14,
                  ),
                  border: const OutlineInputBorder(),
                ),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () async {
                    // await 前取好 messenger 与文案，避免跨 async gap 使用 builder context
                    final messenger = ScaffoldMessenger.of(context);
                    final savedText = context.tr('voiceServiceSaved');
                    final value = _controller.text.trim();
                    await settings
                        .setVoiceServerUrl(value.isEmpty ? null : value);
                    if (mounted) {
                      showAppSnackBarWithMessenger(
                        messenger,
                        savedText,
                        type: AppToastType.success,
                      );
                    }
                  },
                  child: Text(context.tr('save')),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
