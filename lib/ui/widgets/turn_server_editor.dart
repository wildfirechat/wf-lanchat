import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../models/turn_server.dart';
import '../../services/settings_service.dart';
import 'app_toast.dart';
import 'input_hint.dart';

/// TURN / STUN 服务器列表编辑器（桌面端与移动端共用）。
///
/// 支持添加多个服务器地址（含可选的用户名/密码），保存到 [SettingsService]；
/// 音视频通话发起时由 CallService 读取并作为 WebRTC 的 iceServers。
class TurnServerEditor extends ConsumerStatefulWidget {
  const TurnServerEditor({super.key});

  @override
  ConsumerState<TurnServerEditor> createState() => _TurnServerEditorState();
}

/// 单行编辑状态：持有三个输入框的 controller，行删除时统一释放
class _Entry {
  _Entry({String url = '', String username = '', String credential = ''})
      : urlController = TextEditingController(text: url),
        usernameController = TextEditingController(text: username),
        credentialController = TextEditingController(text: credential);

  final TextEditingController urlController;
  final TextEditingController usernameController;
  final TextEditingController credentialController;

  bool get isEmpty =>
      urlController.text.trim().isEmpty &&
      usernameController.text.trim().isEmpty &&
      credentialController.text.isEmpty;

  TurnServer toTurnServer() => TurnServer(
        url: urlController.text.trim(),
        username: usernameController.text.trim(),
        credential: credentialController.text,
      );

  void dispose() {
    urlController.dispose();
    usernameController.dispose();
    credentialController.dispose();
  }
}

class _TurnServerEditorState extends ConsumerState<TurnServerEditor> {
  final List<_Entry> _entries = [];
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final servers = await SettingsService().getTurnServers();
    if (!mounted) return;
    setState(() {
      for (final server in servers) {
        _entries.add(_Entry(
          url: server.url,
          username: server.username,
          credential: server.credential,
        ));
      }
      _loading = false;
    });
  }

  @override
  void dispose() {
    for (final entry in _entries) {
      entry.dispose();
    }
    super.dispose();
  }

  void _add() {
    setState(() => _entries.add(_Entry()));
  }

  void _remove(int index) {
    final entry = _entries.removeAt(index);
    entry.dispose();
    setState(() {});
  }

  Future<void> _save() async {
    final servers = <TurnServer>[];
    for (final entry in _entries) {
      if (entry.isEmpty) continue; // 空白行直接忽略
      final server = entry.toTurnServer();
      if (!TurnServer.isValidUrl(server.url)) {
        showAppSnackBar(
          context,
          context.tr('turnServerInvalid'),
          type: AppToastType.error,
        );
        return;
      }
      servers.add(server);
    }

    setState(() => _saving = true);
    await SettingsService().setTurnServers(servers);
    if (!mounted) return;
    setState(() => _saving = false);
    showAppSnackBar(
      context,
      context.tr('turnServerSaved'),
      type: AppToastType.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_entries.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              context.tr('noTurnServers'),
              style: TextStyle(
                fontSize: 13,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        for (var i = 0; i < _entries.length; i++) _buildEntry(i),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.add, size: 18),
            label: Text(context.tr('addTurnServer')),
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(context.tr('save')),
          ),
        ),
      ],
    );
  }

  Widget _buildEntry(int index) {
    final entry = _entries[index];
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: entry.urlController,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    labelText: context.tr('turnServerUrl'),
                    labelStyle: const TextStyle(fontSize: 14),
                    hint: appHint(
                      context,
                      context.tr('turnServerUrlHint'),
                      fontSize: 14,
                    ),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.url,
                ),
              ),
              IconButton(
                tooltip: context.tr('delete'),
                onPressed: () => _remove(index),
                icon: Icon(Icons.delete_outline,
                    size: 20, color: colors.error),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: entry.usernameController,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    labelText: context.tr('turnServerUsername'),
                    labelStyle: const TextStyle(fontSize: 14),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: entry.credentialController,
                  style: const TextStyle(fontSize: 14),
                  decoration: InputDecoration(
                    labelText: context.tr('turnServerCredential'),
                    labelStyle: const TextStyle(fontSize: 14),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
