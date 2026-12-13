import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../providers/chat_providers.dart';
import '../../l10n/app_strings.dart';
import '../../services/database.dart';
import '../../services/file_transfer_progress.dart';
import '../../services/folder_archive_service.dart';
import '../../services/media_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/call_log_format.dart';
import '../../utils/conversation_preview.dart';
import '../../utils/mention_utils.dart';
import '../mobile/device_detail_page.dart';
import '../mobile/settings_pages.dart';
import 'call_actions.dart';
import 'image_viewer_page.dart';
import 'device_avatar.dart';
import 'forward_target_picker.dart';
import 'animated_emoji.dart';
import 'app_toast.dart';
import 'emoji_board.dart';
import 'sticker/sticker_view.dart';

/// 通话记录展示文案（按当前界面语言构造，统一实现在 conversation_preview.dart）
CallLogLabels _callLogLabels(BuildContext context) =>
    callLogLabelsFromTr(context.tr);

/// 消息气泡
class MessageBubble extends ConsumerWidget {
  final Message message;
  final Map<String, Message> messageMap;
  final VoidCallback? onReply;

  /// 撤回行为覆写：群聊气泡传入走 GroupService 的撤回；
  /// 为空时走 1:1 的 ChatService.recallMessage。
  final Future<void> Function()? onRecall;

  /// "重新编辑"回调：撤回自己的文本消息后，点击把原文回填到输入框
  final ValueChanged<String>? onReedit;

  /// 对方消息头像点击回调（打开设备详情/资料卡）。
  /// [globalPosition] 为点击位置，桌面端资料卡跟随它弹出。
  /// 为空时移动端默认 push 设备详情页。
  final void Function(
    String deviceId,
    String displayName,
    Offset globalPosition,
  )? onAvatarTap;

  /// 图片点击回调：PC 端传入以打开独立预览窗（带会话图片列表翻页）；
  /// 为空时默认 push 全屏预览页（移动端）
  final void Function(String imagePath)? onImageTap;

  /// 群聊@高亮：需要高亮的昵称集合（不含 @ 前缀，含"@所有人"的本地化
  /// 标签）；为 null/空时按纯文本渲染（1:1 场景不传）
  final Set<String>? mentionTexts;

  /// 群聊长按他人头像：插入@提及（仅对方头像生效）
  final void Function(String deviceId, String displayName)? onAvatarLongPress;

  /// 语音转写卡片出现或分段文本追加时回调（父级用于贴底跟随滚动）
  final VoidCallback? onTranscriptionGrow;

  const MessageBubble({
    super.key,
    required this.message,
    this.messageMap = const {},
    this.onReply,
    this.onRecall,
    this.onReedit,
    this.onAvatarTap,
    this.onImageTap,
    this.mentionTexts,
    this.onAvatarLongPress,
    this.onTranscriptionGrow,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMe = message.isMe;
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    // 语音消息的转写状态（visible 时在气泡下方内联展示流式文本）
    final transcription = message.type == 'audio'
        ? ref.watch(audioTranscriptionProvider(message.id))
        : null;
    // 转写卡片出现/分段追加时通知父级：贴底时跟随滚动保持内容可见
    if (message.type == 'audio') {
      ref.listen(audioTranscriptionProvider(message.id), (prev, next) {
        final appeared = next.visible && prev?.visible != true;
        final grew = next.segments.length != (prev?.segments.length ?? 0);
        if (appeared || grew) onTranscriptionGrow?.call();
      });
    }
    // 桌面端气泡配色参考微信 PC：己方淡蓝、对方浅灰；移动端沿用主题色。
    final bubbleColor = isDesktop
        ? (isMe
              ? context.colors.bubbleSentDesktop
              : context.colors.bubbleReceivedDesktop)
        : (isMe
              ? Theme.of(context).colorScheme.primaryContainer
              : Theme.of(context).colorScheme.surfaceContainerHighest);

    return LayoutBuilder(
      builder: (context, constraints) {
        // 75% 相对消息列表实际宽度计算；PC 上不能用窗口宽度，
        // 否则气泡会占满整个聊天区。
        final parentWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.of(context).size.width;
        final avatar = _buildSenderAvatar(context, ref);
        return Padding(
          // 消息距界面边缘 16pt：外边距 8 + 气泡 margin 8
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment:
                isMe ? MainAxisAlignment.end : MainAxisAlignment.start,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isMe) avatar,
              Flexible(
                child: Column(
                  crossAxisAlignment: isMe
                      ? CrossAxisAlignment.end
                      : CrossAxisAlignment.start,
                  children: [
                    GestureDetector(
                      onLongPress: () => _showMessageMenu(context, ref),
                      onSecondaryTapDown: (details) => _showMessageMenu(
                        context,
                        ref,
                        tapPosition: details.globalPosition,
                      ),
                      child: Container(
                        margin:
                        const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 14, vertical: 10),
                        decoration: BoxDecoration(
                          color: bubbleColor,
                          // 差异化圆角：己方右上角小圆角、对方左上角小圆角，
                          // 其余三边大圆角（配色保持现有决策不变）
                          borderRadius: BorderRadius.only(
                            topLeft: Radius.circular(isMe ? 16 : 4),
                            topRight: Radius.circular(isMe ? 4 : 16),
                            bottomLeft: const Radius.circular(16),
                            bottomRight: const Radius.circular(16),
                          ),
                        ),
                        constraints: BoxConstraints(
                          // 气泡最大宽度为聊天区宽度的 75%（移动端与 PC 端一致）
                          maxWidth: parentWidth * 0.75,
                        ),
                        child: Column(
                          crossAxisAlignment: isMe
                              ? CrossAxisAlignment.end
                              : CrossAxisAlignment.start,
                          children: [
                            if (message.replyToMessageId?.isNotEmpty == true)
                              _ReplyPreview(
                                message: message,
                                repliedMessage:
                                    messageMap[message.replyToMessageId],
                              ),
                            _buildContent(context),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  _formatTime(message.timestamp),
                                  style: TextStyle(
                                      fontSize: 10, color: Colors.grey[600]),
                                ),
                                // 只显示时间，不显示送达状态；失败仍保留重试图标
                                if (_canRetry(message)) ...[
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    onTap: () => _retry(context, ref),
                                    child: Icon(
                                      Icons.refresh,
                                      size: 14,
                                      color:
                                          Theme.of(context).colorScheme.error,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    // 转写结果卡片：内联在语音气泡下方（参考微信）
                    if (transcription != null && transcription.visible)
                      _AudioTranscriptionCard(state: transcription),
                  ],
                ),
              ),
              if (isMe) avatar,
            ],
          ),
        );
      },
    );
  }

  /// 发送者头像（圆角方形）：己方消息在右侧，对方消息在左侧。
  /// 对方头像可点击打开设备详情。
  Widget _buildSenderAvatar(BuildContext context, WidgetRef ref) {
    final isMe = message.isMe;
    String? deviceId;
    var name = context.tr('user');
    if (isMe) {
      final my = ref.watch(myDeviceInfoProvider).valueOrNull;
      deviceId = my?.deviceId;
      if (my != null && my.displayName.isNotEmpty) name = my.displayName;
    } else {
      deviceId = message.senderDeviceId;
      final online = ref.watch(onlineDevicesProvider).valueOrNull ?? [];
      final known = ref.watch(knownDevicesProvider).valueOrNull ?? [];
      // 本地备注最优先，其次在线昵称，最后已知设备昵称
      for (final d in known) {
        if (d.id == deviceId && d.remark != null && d.remark!.isNotEmpty) {
          name = d.remark!;
          break;
        }
      }
      if (name == context.tr('user')) {
        for (final d in online) {
          if (d.deviceId == deviceId && d.displayName.isNotEmpty) {
            name = d.displayName;
            break;
          }
        }
      }
      if (name == context.tr('user')) {
        for (final d in known) {
          if (d.id == deviceId && d.displayName.isNotEmpty) {
            name = d.displayName;
            break;
          }
        }
      }
    }
    final avatar = Padding(
      padding: const EdgeInsets.only(top: 4),
      child: DeviceAvatar(name: name, deviceId: deviceId, radius: 18),
    );
    if (isMe || deviceId == null) return avatar;
    return GestureDetector(
      onTapUp: (details) =>
          _openSenderDetail(context, ref, deviceId!, name, details.globalPosition),
      // 群聊长按头像插入@提及（由父级传入，1:1 为空不响应）
      onLongPress: onAvatarLongPress == null
          ? null
          : () => onAvatarLongPress!(deviceId!, name),
      child: avatar,
    );
  }

  /// 打开发送者设备详情：优先走 onAvatarTap 回调（桌面端资料卡），
  /// 否则移动端 push 设备详情页
  void _openSenderDetail(
    BuildContext context,
    WidgetRef ref,
    String deviceId,
    String displayName,
    Offset globalPosition,
  ) {
    final callback = onAvatarTap;
    if (callback != null) {
      callback(deviceId, displayName, globalPosition);
      return;
    }
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) return;
    final online = ref
        .read(onlineDevicesProvider)
        .valueOrNull
        ?.where((d) => d.deviceId == deviceId)
        .firstOrNull;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DeviceDetailPage(
          deviceId: deviceId,
          displayName: displayName,
          isOnline: online != null,
          ip: online?.ip,
          port: online?.port,
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    // 拒收的文件：双方气泡都显示占位文案（接收方本地拒收 / 发送方被对端拒收）
    if (message.status == 'rejected') {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.block, size: 16, color: Colors.grey[600]),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              message.isMe
                  ? context.tr('fileRejectedByPeer')
                  : context.tr('fileRejectedByMe'),
              style: TextStyle(
                fontSize: 14,
                color: Colors.grey[600],
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
        ],
      );
    }
    if (message.status == 'recalled') {      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            context.tr('messageRecalled'),
            style: TextStyle(
              fontSize: 14,
              color: Colors.grey[600],
              fontStyle: FontStyle.italic,
            ),
          ),
          // 自己撤回的文本消息支持"重新编辑"：原文回填输入框
          if (message.isMe &&
              message.type == 'text' &&
              message.content?.isNotEmpty == true &&
              onReedit != null) ...[
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => onReedit!(message.content!),
              child: Text(
                context.tr('reEdit'),
                style: TextStyle(fontSize: 13, color: context.colors.accent),
              ),
            ),
          ],
        ],
      );
    }
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    final textColor = isDesktop
        ? (message.isMe
              ? context.colors.bubbleSentText
              : context.colors.bubbleReceivedText)
        : null;

    return switch (message.type) {
      'image' => _ImageMessage(message: message, onImageTap: onImageTap),
      'audio' => _AudioMessage(message: message),
      'file' => _FileMessage(message: message),
      'folder' => _FolderMessage(message: message),
      'call' => _CallLogMessage(message: message, textColor: textColor),
      _ => _buildTextContent(context, textColor),
    };
  }

  /// 文本消息：群聊传入 [mentionTexts] 时把 `@昵称`/`@所有人` 片段
  /// 高亮为 accent 色，其余保持原颜色；无@内容时走纯文本快路径
  Widget _buildTextContent(BuildContext context, Color? textColor) {
    final content = message.content ?? '';
    final names = mentionTexts;
    if (names == null || names.isEmpty || !content.contains('@')) {
      // 单表情消息：用动态表情渲染（入场播放一次，点击重播）
      final trimmed = content.trim();
      if (trimmed.characters.length == 1 && kChatEmojis.contains(trimmed)) {
        return AnimatedEmojiWidget(
          emoji: trimmed,
          size: 22,
          repeat: false,
          animateOnMount: true,
        );
      }
      return Text(
        content,
        style: TextStyle(fontSize: 14, color: textColor),
      );
    }
    return Text.rich(
      TextSpan(
        children: [
          for (final seg in splitByMentions(content, names))
            TextSpan(
              text: seg.text,
              style: TextStyle(
                fontSize: 14,
                color: seg.isMention ? context.colors.accent : textColor,
                fontWeight: seg.isMention ? FontWeight.w600 : null,
              ),
            ),
        ],
      ),
    );
  }

  String _formatTime(int? millis) {
    if (millis == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    return DateFormat('HH:mm').format(date);
  }

  bool _canRetry(Message message) {
    // 群消息只允许重发 failed 的上行消息（pending 表示仍在等群主编号，
    // 确认超时后会由 GroupService 扫描置 failed）
    if (message.conversationId.startsWith('group:')) {
      return message.isMe && message.status == 'failed';
    }
    return message.isMe &&
        (message.status == 'pending' || message.status == 'failed');
  }

  Future<void> _retry(BuildContext context, WidgetRef ref) async {
    if (message.conversationId.startsWith('group:')) {
      await ref.read(groupServiceProvider).retryGroupMessage(message);
      return;
    }
    await ref.read(chatServiceProvider).retryMessage(message);
  }

  /// 撤回仅限发送后 120 秒内的本人消息
  bool get _canRecall {
    if (!message.isMe || message.status == 'recalled') return false;
    final age = DateTime.now().millisecondsSinceEpoch - message.timestamp;
    return age >= 0 && age <= 120 * 1000;
  }

  void _showMessageMenu(
    BuildContext context,
    WidgetRef ref, {
    Offset? tapPosition,
  }) {
    final items = <PopupMenuEntry<void>>[];

    // PC 文件消息：打开 / 打开文件目录 / 另存为固定为前三项
    final hasDesktopFileActions = _hasDesktopFileActions();
    if (hasDesktopFileActions) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.open_in_new, size: 18),
              SizedBox(width: 8),
              Text(context.tr('open')),
            ],
          ),
          onTap: () async {
            await _openFile(context);
          },
        ),
      );
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.folder_open, size: 18),
              SizedBox(width: 8),
              Text(context.tr('openFileLocation')),
            ],
          ),
          onTap: () async {
            await _openFileLocation(context);
          },
        ),
      );
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.save_alt, size: 18),
              SizedBox(width: 8),
              Text(context.tr('saveToLocal')),
            ],
          ),
          onTap: () async {
            await _saveFileToLocal(context);
          },
        ),
      );
    }

    if (message.type == 'text' && message.content?.isNotEmpty == true) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.copy, size: 18),
              SizedBox(width: 8),
              Text(context.tr('copy')),
            ],
          ),
          onTap: () {
            Clipboard.setData(ClipboardData(text: message.content!));
            showAppSnackBar(
              context,
              context.tr('copied'),
              type: AppToastType.success,
            );
          },
        ),
      );
    }

    if (_canRecall) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.undo, size: 18),
              SizedBox(width: 8),
              Text(context.tr('recall')),
            ],
          ),
          onTap: () async {
            final override = onRecall;
            if (override != null) {
              await override();
            } else {
              await ref.read(chatServiceProvider).recallMessage(message.id);
            }
          },
        ),
      );
    }

    if (!hasDesktopFileActions && _canSaveFile()) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.save_alt, size: 18),
              SizedBox(width: 8),
              Text(context.tr('saveToLocal')),
            ],
          ),
          onTap: () async {
            await _saveFileToLocal(context);
          },
        ),
      );
    }

    // 语音消息：转文字（需先在设置中配置语音转文字服务地址）
    if (_canTranscribe()) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.text_snippet_outlined, size: 18),
              SizedBox(width: 8),
              Text(context.tr('transcribe')),
            ],
          ),
          onTap: () => _transcribeAudio(context, ref),
        ),
      );
    }

    if (message.status != 'recalled' && onReply != null) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.reply, size: 18),
              SizedBox(width: 8),
              Text(context.tr('reply')),
            ],
          ),
          onTap: () => onReply?.call(),
        ),
      );
    }

    // 音视频通话记录是结构性消息，没有可转发的内容，不提供转发；
    // 已撤回的消息同样不可转发。
    if (message.type != 'call' && message.status != 'recalled') {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.forward, size: 18),
              SizedBox(width: 8),
              Text(context.tr('forward')),
            ],
          ),
          onTap: () async {
            final targetId = await showDialog<String>(
              context: context,
              builder: (_) => const ForwardTargetPicker(),
            );
            if (targetId != null) {
              // 目标是群会话时走 GroupService 的群发送管线，
              // 1:1 的 forwardMessage 不认识 'group:' 前缀会静默失败
              if (targetId.startsWith('group:')) {
                await ref
                    .read(groupServiceProvider)
                    .forwardGroupMessage(message, targetId.substring(6));
              } else {
                await ref
                    .read(chatServiceProvider)
                    .forwardMessage(message, targetId);
              }
              if (context.mounted) {
                showAppSnackBar(
                  context,
                  context.tr('forwarded'),
                  type: AppToastType.success,
                );
              }
            }
          },
        ),
      );
    }

    // 举报与屏蔽发送者（仅他人消息；App Store 1.2 UGC 合规）
    if (!message.isMe && message.senderDeviceId.isNotEmpty) {
      items.add(
        PopupMenuItem(
          child: Row(
            children: [
              Icon(Icons.flag_outlined, size: 18),
              SizedBox(width: 8),
              Text(context.tr('report')),
            ],
          ),
          onTap: () => _reportMessage(context, ref),
        ),
      );
      if (!ref
          .read(chatServiceProvider)
          .isDeviceBlocked(message.senderDeviceId)) {
        items.add(
          PopupMenuItem(
            child: Row(
              children: [
                Icon(Icons.block, size: 18, color: Colors.red),
                SizedBox(width: 8),
                Text(context.tr('blockThisUser'), style: const TextStyle(color: Colors.red)),
              ],
            ),
            onTap: () => _confirmBlockSender(context, ref),
          ),
        );
      }
    }

    items.add(
      PopupMenuItem(
        child: Row(
          children: [
            Icon(Icons.delete, size: 18, color: Colors.red),
            SizedBox(width: 8),
            Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
          ],
        ),
        onTap: () async {
          await ref.read(chatServiceProvider).deleteMessage(message.id);
        },
      ),
    );

    showMenu(
      context: context,
      position: _getRelativeRect(context, tapPosition: tapPosition),
      items: items,
      // 弹窗路由不抢焦点：移动端长按消息弹菜单时键盘保持打开
      requestFocus: false,
    );
  }

  /// 发送者展示名：备注 > 在线昵称 > 已知设备昵称 > 兜底"用户"
  ///（与 _buildSenderAvatar 的取名优先级一致，供举报邮件/屏蔽确认使用）
  String _senderDisplayName(BuildContext context, WidgetRef ref) {
    final deviceId = message.senderDeviceId;
    final known = ref.read(knownDevicesProvider).valueOrNull ?? [];
    final online = ref.read(onlineDevicesProvider).valueOrNull ?? [];
    for (final d in known) {
      if (d.id == deviceId && d.remark != null && d.remark!.isNotEmpty) {
        return d.remark!;
      }
    }
    for (final d in online) {
      if (d.deviceId == deviceId && d.displayName.isNotEmpty) {
        return d.displayName;
      }
    }
    for (final d in known) {
      if (d.id == deviceId && d.displayName.isNotEmpty) {
        return d.displayName;
      }
    }
    return context.tr('user');
  }

  /// 举报消息（App Store 1.2）：选择原因后调起邮件客户端发送到支持邮箱，
  /// 邮件正文附带消息内容、发送者、时间戳、会话与版本信息。
  Future<void> _reportMessage(BuildContext context, WidgetRef ref) async {
    const reasonKeys = [
      'reportReasonSpam',
      'reportReasonAdult',
      'reportReasonAbuse',
      'reportReasonOther',
    ];
    var selected = reasonKeys.first;
    final reason = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setState) => AlertDialog(
          title: Text(dialogContext.tr('reportTitle')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final key in reasonKeys)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    key == selected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_off,
                    color: key == selected
                        ? Theme.of(dialogContext).colorScheme.primary
                        : null,
                  ),
                  title: Text(dialogContext.tr(key)),
                  onTap: () => setState(() => selected = key),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(dialogContext.tr('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(selected),
              child: Text(dialogContext.tr('reportConfirm')),
            ),
          ],
        ),
      ),
    );
    if (reason == null || !context.mounted) return;

    final senderName = _senderDisplayName(context, ref);
    final info = await PackageInfo.fromPlatform();
    if (!context.mounted) return;
    final isText = message.type == 'text' && message.content != null;
    final time = DateFormat('yyyy-MM-dd HH:mm:ss').format(
      DateTime.fromMillisecondsSinceEpoch(message.timestamp),
    );
    // 正文标签固定英文，方便支持团队处理；文本消息带原文，媒体消息只标类型
    final body = StringBuffer()
      ..writeln('Reason: ${context.tr(reason)}')
      ..writeln('Message type: ${message.type}')
      ..writeln('Content: ${isText ? message.content : '[${message.type}]'}')
      ..writeln('Sender ID: ${message.senderDeviceId}')
      ..writeln('Sender name: $senderName')
      ..writeln('Timestamp: $time')
      ..writeln('Conversation ID: ${message.conversationId}')
      ..writeln('App version: ${info.version}+${info.buildNumber}')
      ..writeln('Platform: ${Platform.operatingSystem}');

    const email = 'support@wildfirechat.cn';
    final uri = Uri(
      scheme: 'mailto',
      path: email,
      queryParameters: {
        'subject': '[WFLanChat] 用户举报 / User Report',
        'body': body.toString(),
      },
    );
    var launched = false;
    try {
      launched = await launchUrl(uri);
    } catch (_) {
      launched = false;
    }
    // 没有邮件客户端等失败场景：提示用户手动发送到该邮箱
    if (!launched && context.mounted) {
      showAppSnackBar(
        context,
        context.trp('reportMailFailed', {'email': email}),
        type: AppToastType.error,
      );
    }
  }

  /// 屏蔽消息发送者：确认后加入黑名单，之后不再接收对方任何消息
  Future<void> _confirmBlockSender(BuildContext context, WidgetRef ref) async {
    final senderName = _senderDisplayName(context, ref);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.tr('blockThisUser')),
        content: Text(
          dialogContext.trp('blockUserConfirmBody', {'name': senderName}),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.tr('cancel')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(dialogContext.tr('block')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await ref
        .read(chatServiceProvider)
        .setDeviceBlocked(message.senderDeviceId, true);
    if (context.mounted) {
      showAppSnackBar(
        context,
        context.trp('userBlockedToast', {'name': senderName}),
        type: AppToastType.success,
      );
    }
  }

  RelativeRect _getRelativeRect(BuildContext context, {Offset? tapPosition}) {
    if (tapPosition != null) {
      return RelativeRect.fromLTRB(
        tapPosition.dx,
        tapPosition.dy,
        tapPosition.dx + 1,
        tapPosition.dy + 1,
      );
    }
    final renderBox = context.findRenderObject() as RenderBox?;
    final overlay =
        Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
    if (renderBox == null || overlay == null) {
      return RelativeRect.fromLTRB(0, 0, 0, 0);
    }
    final offset = renderBox.localToGlobal(
      renderBox.size.center(Offset.zero),
      ancestor: overlay,
    );
    return RelativeRect.fromLTRB(
      offset.dx - 60,
      offset.dy - 40,
      offset.dx + 60,
      offset.dy + 40,
    );
  }

  bool _canSaveFile() {
    if (message.status == 'recalled') return false;
    return (message.type == 'image' ||
            message.type == 'audio' ||
            message.type == 'file') &&
        message.filePath != null &&
        File(message.filePath!).existsSync();
  }

  bool _canTranscribe() {
    if (message.status == 'recalled') return false;
    return message.type == 'audio' &&
        message.filePath != null &&
        File(message.filePath!).existsSync();
  }

  /// 语音转文字：结果流式内联展示在气泡下方，再次点击菜单收起；
  /// 未配置服务地址时提示去设置
  Future<void> _transcribeAudio(BuildContext context, WidgetRef ref) async {
    final provider = audioTranscriptionProvider(message.id);
    if (ref.read(provider).visible) {
      ref.read(provider.notifier).hide();
      return;
    }
    final settings = ref.read(chatServiceProvider).settingsService;
    final serverUrl = await settings.getVoiceServerUrl();
    if (!context.mounted) return;
    if (serverUrl == null) {
      showDialog(
        context: context,
        builder: (dialogContext) => AlertDialog(
          content: Text(dialogContext.tr('voiceServiceNotDeployed')),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(dialogContext.tr('gotIt')),
            ),
            FilledButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                _goToVoiceServiceSettings(context, ref);
              },
              child: Text(dialogContext.tr('goToSettings')),
            ),
          ],
        ),
      );
      return;
    }
    ref
        .read(provider.notifier)
        .start(serverUrl: serverUrl, filePath: message.filePath!);
  }

  /// 跳到语音转文字服务地址配置：桌面端切到 设置-系统设置，
  /// 移动端打开语音转文字设置页
  void _goToVoiceServiceSettings(BuildContext context, WidgetRef ref) {
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    if (isDesktop) {
      ref.read(settingsJumpProvider.notifier).state = SettingsJump(
        'system',
        DateTime.now().millisecondsSinceEpoch,
      );
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const SystemSettingsPage()),
    );
  }

  bool _hasDesktopFileActions() {
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    return isDesktop && message.type == 'file' && _canSaveFile();
  }

  Future<void> _openFile(BuildContext context) async {
    final path = message.filePath;
    if (path == null) return;
    final ok = await MediaService().openFile(path);
    if (!ok && context.mounted) {
      showAppSnackBar(
        context,
        context.tr('cannotOpenFile'),
        type: AppToastType.error,
      );
    }
  }

  Future<void> _openFileLocation(BuildContext context) async {
    final path = message.filePath;
    if (path == null) return;
    final ok = await MediaService().revealFileInFolder(path);
    if (!ok && context.mounted) {
      showAppSnackBar(
        context,
        context.tr('cannotOpenFile'),
        type: AppToastType.error,
      );
    }
  }

  Future<void> _saveFileToLocal(BuildContext context) async {
    final path = message.filePath;
    if (path == null) return;
    // 字符串与 messenger 在首个 await 前取出，避免 async gap 使用 context
    final strings = S.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final file = File(path);
    if (!await file.exists()) {
      if (context.mounted) {
        showAppSnackBarWithMessenger(
          messenger,
          strings.t('fileNotExists'),
          type: AppToastType.error,
        );
      }
      return;
    }

    final fileName = message.fileName ?? path.split('/').last;
    final result = await FilePicker.platform.saveFile(
      dialogTitle: strings.t('saveFile'),
      fileName: fileName,
      type: FileType.any,
    );
    if (result == null) return;

    try {
      await file.copy(result);
      if (context.mounted) {
        showAppSnackBarWithMessenger(
          messenger,
          strings.tp('savedTo', {'path': result}),
          type: AppToastType.success,
        );
      }
    } catch (e) {
      if (context.mounted) {
        showAppSnackBarWithMessenger(
          messenger,
          strings.tp('saveFailed', {'error': '$e'}),
          type: AppToastType.error,
        );
      }
    }
  }
}

class _ReplyPreview extends StatelessWidget {
  final Message message;
  final Message? repliedMessage;

  const _ReplyPreview({required this.message, this.repliedMessage});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isMe = message.isMe;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
        border: Border(
          left: BorderSide(color: theme.colorScheme.primary, width: 3),
        ),
      ),
      child: Column(
        crossAxisAlignment: isMe
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            repliedMessage != null
                ? (repliedMessage!.isMe ? context.tr('replyToMe') : context.tr('replyToOther'))
                : context.tr('reply'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.bold,
              color: theme.colorScheme.primary,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _replyPreviewText(context, repliedMessage),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  String _replyPreviewText(BuildContext context, Message? replied) {
    if (replied == null) return context.tr('originalDeleted');
    if (replied.status == 'recalled') return context.tr('messageRecalled');
    return switch (replied.type) {
      'image' => '${context.tr('labelImage')} ${replied.fileName ?? ''}',
      'audio' => '${context.tr('labelAudio')} ${replied.fileName ?? ''}',
      'file' => '${context.tr('labelFile')} ${replied.fileName ?? ''}',
      'call' => callLogDisplayText(
        parseCallLogContent(replied.content),
        isMe: replied.isMe,
        fallback: replied.content,
        labels: _callLogLabels(context),
      ),
      _ => replied.content ?? '',
    };
  }
}

/// 音视频通话记录消息（type='call'）。
/// content 为主叫同步过来的结构化 JSON（见 utils/call_log_format.dart），
/// 双方按各自视角渲染，如主叫见「视频通话 已取消」、被叫见「视频通话 未接听」。
/// 点击消息按原通话类型重新发起通话（语音记录回拨语音，视频记录回拨视频）。
class _CallLogMessage extends ConsumerWidget {
  final Message message;
  final Color? textColor;

  const _CallLogMessage({required this.message, this.textColor});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = parseCallLogContent(message.content);
    final text = callLogDisplayText(
      info,
      isMe: message.isMe,
      fallback: message.content,
      labels: _callLogLabels(context),
    );
    final isVideo = info != null
        ? !info.audioOnly
        : (message.content ?? '').startsWith('视频');
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _redial(context, ref, audioOnly: !isVideo),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(isVideo ? Icons.videocam : Icons.call, size: 18, color: textColor),
          const SizedBox(width: 6),
          Text(text, style: TextStyle(fontSize: 14, color: textColor)),
        ],
      ),
    );
  }

  /// 按原通话类型重新发起通话（与聊天页顶栏的通话入口同管线）
  Future<void> _redial(
    BuildContext context,
    WidgetRef ref, {
    required bool audioOnly,
  }) async {
    final error = await startCallEverywhere(
      ref,
      message.conversationId,
      audioOnly: audioOnly,
    );
    if (error != null && context.mounted) {
      showAppSnackBar(context, error, type: AppToastType.error);
    }
  }
}

class _ImageMessage extends StatelessWidget {
  final Message message;
  final void Function(String imagePath)? onImageTap;

  const _ImageMessage({required this.message, this.onImageTap});

  @override
  Widget build(BuildContext context) {
    final path = message.filePath;
    if (path == null || !File(path).existsSync()) {
      return Text(context.tr('labelImage'));
    }

    // 动态表情（.tgs / Lottie）：气泡里直接播放，点击放大
    if (path.toLowerCase().endsWith('.tgs')) {
      return GestureDetector(
        onTap: () => _showStickerDialog(context, path),
        child: StickerView.file(path, width: 120, height: 120),
      );
    }

    return GestureDetector(
      onTap: () => _openFullImage(context, path),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.file(
          File(path),
          width: 200,
          height: 200,
          fit: BoxFit.cover,
          errorBuilder: (_, __, ___) => const Icon(Icons.broken_image),
        ),
      ),
    );
  }

  void _showStickerDialog(BuildContext context, String path) {
    showDialog<void>(
      context: context,
      barrierColor: Colors.black54,
      builder: (dialogContext) => GestureDetector(
        onTap: () => Navigator.of(dialogContext).pop(),
        child: Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: SizedBox(
            width: 240,
            height: 240,
            child: StickerView.file(path, width: 240, height: 240),
          ),
        ),
      ),
    );
  }

  void _openFullImage(BuildContext context, String path) {
    // PC 端由调用方打开独立预览窗；移动端默认 push 全屏预览页
    final callback = onImageTap;
    if (callback != null) {
      callback(path);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ImageViewerPage(imagePath: path)),
    );
  }
}

class _AudioMessage extends StatefulWidget {
  final Message message;

  const _AudioMessage({required this.message});

  @override
  State<_AudioMessage> createState() => _AudioMessageState();
}

class _AudioMessageState extends State<_AudioMessage> {
  final MediaService _mediaService = MediaService();
  bool _isPlaying = false;

  @override
  void dispose() {
    _mediaService.stopAudio();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.message.filePath;
    final exists = path != null && File(path).existsSync();

    return GestureDetector(
      onTap: exists ? _togglePlay : null,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_isPlaying ? Icons.stop : Icons.play_arrow),
          // 只显示图标和时长，不显示语音文件名
          if (widget.message.audioDurationSeconds != null &&
              widget.message.audioDurationSeconds! > 0)
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Text(
                '${widget.message.audioDurationSeconds!}"',
                style: TextStyle(fontSize: 12, color: Colors.grey[600]),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _togglePlay() async {
    final path = widget.message.filePath;
    if (path == null) return;

    if (_isPlaying) {
      await _mediaService.stopAudio();
      if (mounted) setState(() => _isPlaying = false);
    } else {
      setState(() => _isPlaying = true);
      final ok = await _mediaService.playAudio(
        path,
        onComplete: () {
          if (mounted) setState(() => _isPlaying = false);
        },
      );
      if (!ok && mounted) {
        setState(() => _isPlaying = false);
        showAppSnackBar(
          context,
          context.tr('cannotPlayAudio'),
          type: AppToastType.error,
        );
      }
    }
  }
}

/// 语音转写结果卡片：内联展示在语音气泡下方（参考微信），
/// 分段文本流式追加；识别中显示进度，失败显示错误
class _AudioTranscriptionCard extends StatelessWidget {
  final AudioTranscriptionState state;

  const _AudioTranscriptionCard({required this.state});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Widget content;
    if (state.error != null) {
      content = Text(
        context.trp('transcribeFailed', {'error': state.error!}),
        style: TextStyle(fontSize: 13, color: theme.colorScheme.error),
      );
    } else if (state.segments.isEmpty) {
      content = state.done
          ? Text(context.tr('transcribeEmpty'),
              style: const TextStyle(fontSize: 13))
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(context.tr('transcribing'),
                    style: const TextStyle(fontSize: 13)),
              ],
            );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SelectableText(
            state.segments.join('\n'),
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
          if (!state.done) ...[
            const SizedBox(height: 6),
            const SizedBox(
              width: 48,
              child: LinearProgressIndicator(minHeight: 2),
            ),
          ],
        ],
      );
    }

    return Container(
      margin: const EdgeInsets.only(left: 8, right: 8, bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: content,
    );
  }
}

/// 文件夹消息：一条消息承载整个目录（zip 作为 filePath），
/// 点击后按需解压并列出文件，再逐个用系统默认应用打开。
class _FolderMessage extends ConsumerWidget {
  final Message message;

  const _FolderMessage({required this.message});

  int get _fileCount {
    final content = message.content;
    if (content == null || content.isEmpty) return 0;
    try {
      final map = jsonDecode(content) as Map<String, dynamic>;
      return (map['c'] as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colors = context.colors;
    final name = message.fileName ?? context.tr('labelFolder');
    final count = _fileCount;
    final progress = ref.watch(transferProgressProvider(message.id)).valueOrNull;
    final details = <String>[
      if (count > 0) context.trp('folderFileCount', {'count': '$count'}),
      if (message.fileSize != null) _formatFolderSize(message.fileSize!),
    ];

    return GestureDetector(
      onTap: () => _open(context),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_rounded, size: 34, color: colors.accent),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
                if (details.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    details.join(' · '),
                    style: TextStyle(fontSize: 12, color: colors.textSecondary),
                  ),
                ],
                if (progress != null &&
                    !progress.completed &&
                    !progress.failed) ...[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 120,
                        child: LinearProgressIndicator(
                          value: progress.ratio,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${progress.percent}%',
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context) async {
    final path = message.filePath;
    if (path == null) {
      showAppSnackBar(context, context.tr('fileNotExists'),
          type: AppToastType.error);
      return;
    }
    final isDir = Directory(path).existsSync();
    if (!isDir && !File(path).existsSync()) {
      showAppSnackBar(context, context.tr('fileNotExists'),
          type: AppToastType.error);
      return;
    }
    try {
      // 1:1 收发都是真实目录，直接列；群聊 tar/旧版 zip 才需要先解包
      final dir = isDir
          ? path
          : await FolderArchiveService()
              .ensureExtracted(path, message.fileName ?? 'folder');
      // 桌面端点击直接用系统文件管理器打开文件夹；移动端没有该能力，
      // 继续用文件列表弹窗展示内容
      if (await MediaService().openDirectory(dir)) return;
      final files = <File>[];
      await for (final entity in Directory(dir).list(recursive: true)) {
        if (entity is File) files.add(entity);
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(message.fileName ?? context.tr('labelFolder')),
          content: SizedBox(
            width: 420,
            height: 320,
            child: files.isEmpty
                ? const SizedBox.shrink()
                : ListView.builder(
                    itemCount: files.length,
                    itemBuilder: (context, index) {
                      final file = files[index];
                      final relative = p.relative(file.path, from: dir);
                      return ListTile(
                        dense: true,
                        leading: const Icon(Icons.insert_drive_file, size: 20),
                        title: Text(relative, overflow: TextOverflow.ellipsis),
                        subtitle:
                            Text(_formatFolderSize(file.statSync().size)),
                        onTap: () async {
                          final ok = await MediaService().openFile(file.path);
                          if (!ok && context.mounted) {
                            showAppSnackBar(
                              context,
                              context.tr('cannotOpenFile'),
                              type: AppToastType.error,
                            );
                          }
                        },
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(context.tr('cancel')),
            ),
          ],
        ),
      );
    } catch (e) {
      if (context.mounted) {
        showAppSnackBar(
          context,
          context.trp('saveFailed', {'error': '$e'}),
          type: AppToastType.error,
        );
      }
    }
  }
}

String _formatFolderSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
  return '${(bytes / 1024 / 1024 / 1024).toStringAsFixed(1)} GB';
}

class _FileMessage extends ConsumerStatefulWidget {
  final Message message;

  const _FileMessage({required this.message});

  @override
  ConsumerState<_FileMessage> createState() => _FileMessageState();
}

class _FileMessageState extends ConsumerState<_FileMessage> {
  final MediaService _mediaService = MediaService();

  @override
  Widget build(BuildContext context) {
    final progressAsync = ref.watch(
      transferProgressProvider(widget.message.id),
    );

    return GestureDetector(
      // 单击打开文件（全平台一致）
      onTap: () => _openFile(context),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.insert_drive_file),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.message.fileName ?? context.tr('labelFile'),
                  style: const TextStyle(fontSize: 14),
                ),
                if (widget.message.fileSize != null)
                  Text(
                    _formatFileSize(widget.message.fileSize!),
                    style: TextStyle(fontSize: 11, color: Colors.grey[600]),
                  ),
                _buildProgressIndicator(progressAsync.valueOrNull),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProgressIndicator(FileTransferProgress? progress) {
    if (progress == null || progress.completed) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: SizedBox(
        width: 120,
        child: LinearProgressIndicator(
          value: progress.ratio,
          minHeight: 4,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
    );
  }

  Future<void> _openFile(BuildContext context) async {
    final path = widget.message.filePath;
    if (path == null) return;
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    if (isDesktop) {
      // PC：文件已不存在先提示；存在则直接用系统默认应用打开
      if (!File(path).existsSync()) {
        if (context.mounted) {
          showAppSnackBar(
            context,
            context.tr('fileNotExists'),
            type: AppToastType.error,
          );
        }
        return;
      }
      final ok = await _mediaService.openFile(path);
      if (!ok && context.mounted) {
        showAppSnackBar(
          context,
          context.tr('cannotOpenFile'),
          type: AppToastType.error,
        );
      }
      return;
    }
    final ok = await _mediaService.openFile(path);
    if (!ok && context.mounted) {
      showAppSnackBar(
        context,
        context.tr('cannotOpenFile'),
        type: AppToastType.error,
      );
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
