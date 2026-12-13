import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../providers/chat_providers.dart';
import '../../providers/desktop_layout_provider.dart';
import '../../l10n/app_strings.dart';
import '../../pc/media_preview_window/media_preview_window_manager.dart';
import '../../services/chat_service.dart';
import '../../services/database.dart';
import '../../services/media_service.dart';
import '../../services/screenshot_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/group_system_message.dart';
import '../../utils/mention_utils.dart';
import '../../theme/app_icons.dart';
import 'emoji_board.dart';
import 'emoji_popover.dart';
import 'input_toolbar.dart';
import 'pc_resize_handle.dart';
import 'screenshot_tool_button.dart';
import 'message_bubble.dart';
import 'app_toast.dart';

/// 群聊面板（消息列表 + 输入框）
///
/// 参照 [ChatPanel] 实现，差异：
/// - 数据源为 groupMessageListProvider（按 groupSeq 分页）
/// - 他人消息气泡上方显示发送者昵称（样式对齐微信 PC 群聊）
/// - 群主离线 / 已被移出时输入区替换为提示条（群协议单写者约束）
/// - v1 仅文本 + 回复：无 typing、无图片/文件/语音工具栏
///
/// 移动端和桌面端共用此组件。
class GroupChatPanel extends ConsumerStatefulWidget {
  final String groupId;

  /// 成员消息头像点击回调（桌面端打开右侧设备详情面板用）；
  /// 为空时移动端默认 push 设备详情页
  final void Function(
    String deviceId,
    String displayName,
    Offset globalPosition,
  )? onAvatarTap;

  const GroupChatPanel({super.key, required this.groupId, this.onAvatarTap});

  @override
  ConsumerState<GroupChatPanel> createState() => _GroupChatPanelState();
}

class _GroupChatPanelState extends ConsumerState<GroupChatPanel> {
  /// 群文件大小上限（帧上限 50MB，留协议头余量），选文件时校验提示
  static const int _maxGroupFileSize = 45 * 1024 * 1024;

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  /// 键盘弹起动画结束后的落位校正定时器（移动端保持最后一条可见）
  Timer? _keyboardSettleTimer;

  /// 草稿防抖保存定时器（输入停止 500ms 后落盘）
  Timer? _draftSaveTimer;
  late final FocusNode _focusNode;
  late final ChatService _chatService;
  late final AppDatabase _db;
  // dispose 里不能用 ref，草稿 notifier 在 initState 缓存
  late final ConversationDraftsNotifier _draftsNotifier;
  final MediaService _mediaService = MediaService();
  Message? _replyingToMessage;
  bool _isRecording = false;
  int? _recordingStartTime;

  /// 移动端表情面板展开状态；桌面端表情走 [showEmojiPopover] 浮层。
  bool _showEmojiBoard = false;

  /// 桌面端表情按钮锚点与浮层关闭句柄
  final GlobalKey _emojiButtonKey = GlobalKey();
  VoidCallback? _emojiPopoverClose;

  /// 桌面端输入区高度拖拽的中间状态：拖拽开始时的基准值与累计位移
  double _inputResizeStart = 0;
  double _inputResizeOffset = 0;

  /// @提及候选列表状态：键入 @ 展开，_mentionQuery 为 @ 后的过滤词，
  /// _mentionStart 为 @ 在文本中的下标（选中后替换 @query 段）
  bool _showMentionList = false;
  String _mentionQuery = '';
  int _mentionStart = -1;

  // 分页滚动状态：用首尾消息 id 判断 prepend/append。
  // 消息列表用 reverse: true（见 _buildMessageList），pixels=0 是底部：
  // - 顶部追加更早历史不会改变现有内容的偏移，视口天然不动；
  // - 翻历史时用 _frozenTailMessageId 冻结尾部，新消息不会顶走阅读位置。
  String? _prevFirstMessageId;
  String? _prevLastMessageId;

  /// 翻历史时冻结的列表尾部（最后一条已见消息 id）；null = 不冻结
  String? _frozenTailMessageId;

  /// 不在底部时收到新消息的累计条数（右下角提示条）
  int _newMessageCount = 0;

  // 消息跳转（搜索结果点击）：已处理的请求序号、等待出现在列表中的
  // 目标消息 id、正在高亮闪烁的消息 id。
  int _handledJumpNonce = -1;
  String? _pendingAnchorMessageId;
  String? _highlightMessageId;

  /// 跳转定位进行中（加载目标上下文期间暂停滚动触发的自动翻页）
  bool _anchorSettling = false;

  /// 目标消息项的 key：用于定位完成后把目标滚动到视口中间
  GlobalKey _anchorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    // 确保 GroupService 已初始化（订阅群聊事件流）
    ref.read(groupServiceInitProvider);
    _chatService = ref.read(chatServiceProvider);
    _db = ref.read(dbProvider);
    _draftsNotifier = ref.read(conversationDraftsProvider.notifier);
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    _focusNode = FocusNode(
      onKeyEvent: isDesktop ? _handleKeyEvent : null,
    );
    // 移动端：输入框聚焦（键盘弹起）后校正列表落位，保持最后一条可见
    _focusNode.addListener(_onInputFocusChanged);
    _scrollController.addListener(_onScroll);
    _restoreDraft();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _db.clearUnreadCount(groupConversationId(widget.groupId));
      // 已读即消：剥离会话摘要里的 [有人@我] 前缀
      _db.clearMentionedMePrefix(groupConversationId(widget.groupId));
      // 标记前台会话：群消息未读/通知据此抑制
      _chatService.setCurrentConversationId(groupConversationId(widget.groupId));
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    // 搜索跳转定位期间由 _settleAnchor 自己控制翻页与滚动，避免竞争。
    if (_anchorSettling) return;
    final position = _scrollController.position;
    if (position.pixels <= 0.5) {
      // reverse 列表：pixels=0 是底部。回到底部时解冻尾部、清提示条
      final hadFrozenTail = _frozenTailMessageId != null;
      if (_newMessageCount > 0 || hadFrozenTail) {
        setState(() {
          _newMessageCount = 0;
          _frozenTailMessageId = null;
        });
        if (hadFrozenTail) {
          // 解冻会把翻历史期间攒下的消息一次性插到列表底部：直接落到 0，
          // 让它们出现在底部，而不是把当前视口内容整体顶走
          _scrollController.jumpTo(0);
        }
      }
    } else {
      // 只要离开底部就冻结尾部：reverse 列表里底部插入新项会把当前
      // 内容整体顶走，冻结后新消息只进提示条，阅读位置完全不动
      _frozenTailMessageId ??= _prevLastMessageId;
    }
    // reverse 列表的另一端（maxScrollExtent）是顶部：接近时才向前翻页
    if (position.maxScrollExtent - position.pixels > 100) return;
    final msgState = ref.read(groupMessageListProvider(widget.groupId));
    if (!msgState.hasMore || msgState.isLoadingMore) return;
    ref.read(groupMessageListProvider(widget.groupId).notifier).loadMore();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.enter) {
      return KeyEventResult.ignored;
    }
    // IME 组词中的回车是选词确认，不能拦截
    if (_controller.value.isComposingRangeValid) {
      return KeyEventResult.ignored;
    }
    // 回车发送，Shift/Ctrl/Cmd+回车换行（微信 PC 习惯）
    final keyboard = HardwareKeyboard.instance;
    final withModifier = keyboard.isShiftPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed;
    if (withModifier) {
      insertTextAtCursor(_controller, '\n');
    } else {
      _sendMessage();
    }
    return KeyEventResult.handled;
  }

  /// 移动端输入框聚焦后：键盘弹起动画（约 300ms）结束时视口已被压缩，
  /// 若本来停在底部附近则落到底，保证最后一条消息完整露出；
  /// 翻历史时不拽动视口。
  void _onInputFocusChanged() {
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) return;
    if (!_focusNode.hasFocus) return;
    _keyboardSettleTimer?.cancel();
    _keyboardSettleTimer = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      // reverse 列表：pixels=0 为底部，键盘弹起后落回 0
      if (position.pixels < 500) {
        _scrollController.jumpTo(0);
      }
    });
  }

  /// 恢复上次未发送的草稿（退出会话/退后台被杀后仍保留）。
  /// 群聊草稿键用群会话 ID（groupConversationId）
  Future<void> _restoreDraft() async {
    final draft = await _chatService.settingsService
        .getConversationDraft(groupConversationId(widget.groupId));
    if (!mounted || draft == null || draft.isEmpty) return;
    _controller.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
  }

  /// 输入变化后防抖落盘草稿：退后台/进程被杀时最近内容已保存。
  /// 经 conversationDraftsProvider 更新，会话列表的 [草稿] 标记实时跟随。
  void _scheduleDraftSave() {
    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(const Duration(milliseconds: 500), () {
      _draftsNotifier.setDraft(
          groupConversationId(widget.groupId), _controller.text);
    });
  }

  @override
  void dispose() {
    _emojiPopoverClose?.call();
    _chatService.setCurrentConversationId(null);
    _keyboardSettleTimer?.cancel();
    _draftSaveTimer?.cancel();
    // 退出会话页保存草稿，下次进入时恢复
    _draftsNotifier.setDraft(
        groupConversationId(widget.groupId), _controller.text);
    _controller.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final msgState = ref.watch(groupMessageListProvider(widget.groupId));
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    // 发送者昵称解析：在线设备优先，已知设备兜底（群成员表不存昵称快照）；
    // 有本地备注时备注最优先（放最后覆盖）
    final knownDevices = ref.watch(knownDevicesProvider).valueOrNull ?? [];
    final onlineDevices = ref.watch(onlineDevicesProvider).valueOrNull ?? [];
    final senderNames = <String, String>{
      for (final d in onlineDevices) d.deviceId: d.displayName,
      for (final d in knownDevices) d.id: d.effectiveName,
    };

    // 群主离线禁发（自己就是群主时不受限）；被移出的群只读
    final group = ref.watch(groupProvider(widget.groupId)).valueOrNull;
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    final onlineIds = onlineDevices.map((d) => d.deviceId).toSet();
    final isOwner =
        group != null && myDeviceId != null && group.ownerDeviceId == myDeviceId;
    final ownerOffline = group != null &&
        !isOwner &&
        !onlineIds.contains(group.ownerDeviceId);
    final members =
        ref.watch(groupMembersProvider(widget.groupId)).valueOrNull ?? [];
    final selfMember =
        members.where((m) => m.deviceId == myDeviceId).firstOrNull;
    final isKicked = selfMember?.role == 'kicked';

    // 气泡@高亮词表：@所有人 + 全部在册成员的显示名（不含 @ 前缀）
    final mentionHighlightNames = <String>{
      context.tr('mentionAll'),
      for (final m in members)
        if (m.role != 'kicked' &&
            (senderNames[m.deviceId]?.isNotEmpty == true))
          senderNames[m.deviceId]!,
    };

    // 消费消息跳转请求（搜索结果点击）：等首页加载完成后重建列表窗口。
    // 群会话的 jump.conversationId 形如 'group:<groupId>'。
    final jump = ref.watch(messageJumpProvider);
    if (jump != null &&
        jump.conversationId == 'group:${widget.groupId}' &&
        jump.nonce != _handledJumpNonce &&
        msgState.initialized) {
      _handledJumpNonce = jump.nonce;
      _pendingAnchorMessageId = jump.messageId;
      // 跳转要看到目标之后的完整窗口，先解冻翻历史时冻结的尾部
      _frozenTailMessageId = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref
            .read(groupMessageListProvider(widget.groupId).notifier)
            .jumpToMessage(jump.messageId);
        ref.read(messageJumpProvider.notifier).state = null;
      });
    }

    return Column(
      children: [
        Expanded(
          // 移动端：点击消息区域收起键盘（translucent 不影响子级手势）
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: isDesktop
                ? null
                : () => FocusManager.instance.primaryFocus?.unfocus(),
            child: Container(
            // 桌面端聊天区用浅灰底（微信 PC），移动端保持默认背景。
            color: isDesktop ? context.colors.chatBgDesktop : null,
            child: !msgState.initialized
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      // 翻页进度条放在 ListView 外面：
                      // 增删列表项会干扰 prepend 后的滚动位置保持。
                      if (msgState.isLoadingMore)
                        const SizedBox(height: 3, child: LinearProgressIndicator()),
                      Expanded(
                          child: _buildMessageList(
                              msgState, senderNames, mentionHighlightNames)),
                    ],
                  ),
            ),
          ),
        ),
        SafeArea(
          child: isDesktop
              ? _buildDesktopInputArea(
                  members, senderNames, myDeviceId, ownerOffline, isKicked)
              : Container(
            padding: const EdgeInsets.all(8.0),
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: Theme.of(context).dividerColor),
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_replyingToMessage != null && !ownerOffline && !isKicked)
                  _buildReplyPreview(),
                if (isKicked)
                  _buildNoticeBanner(
                    Icons.remove_circle_outline,
                    context.tr('kickedReadonly'),
                  )
                else if (ownerOffline)
                  _buildNoticeBanner(Icons.cloud_off, context.tr('ownerOfflineBanner'))
                else ...[
                  // @候选列表：键入 @ 弹出，选中后插入 @昵称
                  if (_showMentionList)
                    _buildMentionPicker(members, senderNames, myDeviceId),
                  _buildToolbar(),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(child: _buildTextField()),
                      const SizedBox(width: 8),
                      // 发送按钮弱化：无底色，仅主题色图标（微信风，
                      // 实心大按钮在输入区视觉太重）
                      IconButton(
                        onPressed: _sendMessage,
                        color: context.colors.accent,
                        icon: const Icon(Icons.send_rounded),
                      ),
                    ],
                  ),
                  if (_showEmojiBoard)
                    EmojiBoard(
                      onEmojiTap: (emoji) =>
                          insertTextAtCursor(_controller, emoji),
                      onBackspace: () => backspaceAtCursor(_controller),
                      onStickerTap: _sendSticker,
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 桌面端输入区：多行、可拖拽调高（顶部分隔条上拖加高、下拖降低），
  /// 拖拽结束经 desktopLayoutProvider 落盘，下次启动恢复。
  Widget _buildDesktopInputArea(
    List<GroupMember> members,
    Map<String, String> senderNames,
    String? myDeviceId,
    bool ownerOffline,
    bool isKicked,
  ) {
    final colors = context.colors;
    if (isKicked || ownerOffline) {
      return Container(
        decoration: BoxDecoration(
          color: colors.chatBgDesktop,
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor),
          ),
        ),
        child: isKicked
            ? _buildNoticeBanner(
                Icons.remove_circle_outline, context.tr('kickedReadonly'))
            : _buildNoticeBanner(
                Icons.cloud_off, context.tr('ownerOfflineBanner')),
      );
    }
    // 表情面板展开时区域随之加高，不挤压输入框
    final height =
        ref.watch(desktopLayoutProvider.select((s) => s.inputAreaHeight)) +
            // 引用 chip 在卡片内，额外加高避免挤掉输入行
            (_replyingToMessage != null ? 40.0 : 0);
    return Stack(
      children: [
        Container(
          height: height,
          color: colors.chatBgDesktop,
          child: Column(
            children: [
              // 给顶部拖拽手柄留出高度（手柄叠在 0~6px）
              const SizedBox(height: 6),
              Expanded(
                child: Column(
                  children: [
                    // @候选列表：键入 @ 弹出，选中后插入 @昵称
                    if (_showMentionList)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                        child: _buildMentionPicker(
                            members, senderNames, myDeviceId),
                      ),
                    Expanded(
                      child: Padding(
                        // 输入卡片与窗口边缘留白（对齐 wf-enterprise-chat）
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                        child: Container(
                          decoration: BoxDecoration(
                            color: colors.surface,
                            border: Border.all(color: colors.hairline),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                // 左右 6 + 按钮内边距，和输入正文左缘对齐
                                padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                                child: _buildToolbar(),
                              ),
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 8),
                                  child: Row(
                                    // 发送按钮对齐底部（输入框是撑满剩余高度的多行区域）
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Expanded(child: _buildTextField()),
                                      const SizedBox(width: 8),
                                      InputToolbarButton(
                                        icon: AppIcons.send,
                                        tooltip: context.tr('sendMessage'),
                                        color: colors.accent,
                                        onPressed: _sendMessage,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (_replyingToMessage != null)
                                Padding(
                                  padding:
                                      const EdgeInsets.fromLTRB(12, 0, 12, 8),
                                  child: _buildReplyPreview(),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        // 顶部分隔条兼拖拽手柄（发丝线由手柄自绘，容器不再描边）
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 6,
          child: PcResizeHandle(
            axis: PcResizeAxis.vertical,
            lineAlignment: Alignment.topCenter,
            onDragStart: () {
              _inputResizeStart =
                  ref.read(desktopLayoutProvider).inputAreaHeight;
              _inputResizeOffset = 0;
            },
            onDragDelta: (delta) {
              _inputResizeOffset += delta;
              ref
                  .read(desktopLayoutProvider.notifier)
                  .setInputAreaHeight(_inputResizeStart - _inputResizeOffset);
            },
            onDragEnd: () =>
                ref.read(desktopLayoutProvider.notifier).persist(),
          ),
        ),
      ],
    );
  }

  /// 禁发提示条（样式仿 ChatPanel 的屏蔽提示条）
  Widget _buildNoticeBanner(IconData icon, String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.red[700], size: 20),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(color: Colors.red[700], fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }

  Widget _buildReplyPreview() {
    final message = _replyingToMessage!;
    final preview = _buildReplyPreviewText(message);
    final colors = context.colors;
    final label =
        message.isMe ? context.tr('replyToMe') : context.tr('replyToMember');

    // 输入卡片内的引用 chip（对齐 wf-enterprise-chat 的 _QuoteChip）
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: colors.inputBg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                '$label：$preview',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
            const SizedBox(width: 6),
            InkWell(
              onTap: () => setState(() => _replyingToMessage = null),
              borderRadius: BorderRadius.circular(2),
              child: Tooltip(
                message: context.tr('cancelReply'),
                child: Icon(AppIcons.close, size: 14, color: colors.textSecondary),
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _buildReplyPreviewText(Message message) {
    if (message.status == 'recalled') return context.tr('messageRecalled');
    return switch (message.type) {
      'image' => '${context.tr('labelImage')} ${message.fileName ?? ''}',
      'file' => '${context.tr('labelFile')} ${message.fileName ?? ''}',
      _ => message.content ?? '',
    };
  }

  Widget _buildMessageList(
    MessageListState msgState,
    Map<String, String> senderNames,
    Set<String> mentionHighlightNames,
  ) {
    final allMessages = msgState.messages;
    final isDesktop =
        Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    // 用首尾消息 id 的变化判断列表变化方向：
    // 首变尾不变 = 顶部翻入历史（prepend）；尾变 = 有新消息（append）。
    final firstId = allMessages.isEmpty ? null : allMessages.first.id;
    final lastId = allMessages.isEmpty ? null : allMessages.last.id;
    final prepended = _prevFirstMessageId != null &&
        firstId != _prevFirstMessageId &&
        lastId == _prevLastMessageId;
    final appended = lastId != _prevLastMessageId;

    // 本次 append 新增的条数（用于"收到 N 条新消息"提示条）。
    // 注意要在 _prevLastMessageId 覆盖前用旧值定位。
    var appendedCount = 0;
    if (appended && _prevLastMessageId != null) {
      final prevIndex =
          allMessages.indexWhere((m) => m.id == _prevLastMessageId);
      appendedCount =
          prevIndex >= 0 ? allMessages.length - prevIndex - 1 : 1;
    }
    _prevFirstMessageId = firstId;
    _prevLastMessageId = lastId;

    // 翻历史时冻结列表尾部：只渲染到最后一条"已见"消息，新到达的消息先
    // 不插入列表（只累计提示条）。reverse 列表在底部插入新项会把正在阅读
    // 的内容整体顶走，冻结后阅读位置完全不动，回到底部再一次性露出。
    var messages = allMessages;
    final frozenId = _frozenTailMessageId;
    if (frozenId != null) {
      final frozenIndex = allMessages.indexWhere((m) => m.id == frozenId);
      if (frozenIndex < 0) {
        // 被冻结的消息已不在列表里：兜底解冻
        _frozenTailMessageId = null;
      } else if (frozenIndex < allMessages.length - 1) {
        messages = allMessages.sublist(0, frozenIndex + 1);
      }
    }

    // 贴底判断必须在这里（布局前）做：此时 maxScrollExtent 还是上一帧的
    // 旧值，能正确反映"新消息到来前用户是否就在底部附近"。
    var stickToBottom = false;
    if (appended && allMessages.isNotEmpty && _scrollController.hasClients) {
      final position = _scrollController.position;
      stickToBottom = allMessages.last.isMe || position.pixels <= 0.5;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      // 跳转窗口重建期间（目标还没进列表）不做任何滚动记账，
      // 避免被误判成"收到新消息"。
      if (_pendingAnchorMessageId != null) {
        // 跳转目标已进入列表：滚到目标位置并高亮闪烁。
        if (allMessages.any((m) => m.id == _pendingAnchorMessageId)) {
          final anchorId = _pendingAnchorMessageId!;
          _anchorSettling = true;
          _anchorKey = GlobalKey();
          // reverse 列表里最早的消息在 maxScrollExtent 一端，
          // 跳过去让目标出现在视口顶部
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
          setState(() {
            _highlightMessageId = anchorId;
            _pendingAnchorMessageId = null;
          });
          _settleAnchor();
        }
        return;
      }
      if (prepended) {
        // reverse 列表：更早的历史追加在另一端，现有内容的滚动偏移不变，
        // 视口天然保持不动，不需要补偿。旧正向实现是 post-frame 里按
        // maxScrollExtent 差值 jumpTo，补偿在绘制之后才生效，翻页会整页跳动。
        return;
      }
      if (stickToBottom) {
        // 自己发的、或本来停在底部附近才跟随滚动；翻历史时来新消息不拽动视口。
        if (_frozenTailMessageId != null) {
          // 解冻会把攒下的消息一次性插入底部：直接落到底，避免插入后
          // 再做滚动动画产生二次位移
          setState(() => _frozenTailMessageId = null);
          _scrollController.jumpTo(0);
        } else if (_scrollController.position.pixels > 0) {
          _scrollController.animateTo(
            0,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          );
        }
        if (_newMessageCount > 0) setState(() => _newMessageCount = 0);
      } else if (appendedCount > 0) {
        // 翻历史时收到新消息：列表尾部已冻结，只累加提示条条数
        setState(() => _newMessageCount += appendedCount);
      }
      // 内容不足一屏时继续向前补一页：reverse 列表没有可滚动距离，
      // 否则顶部翻页永远触发不了
      final state = ref.read(groupMessageListProvider(widget.groupId));
      if (state.hasMore &&
          !state.isLoadingMore &&
          _scrollController.position.maxScrollExtent <= 0) {
        ref
            .read(groupMessageListProvider(widget.groupId).notifier)
            .loadMore();
      }
    });

    final items = _buildMessageListItems(messages);
    final messageMap = {for (final m in messages) m.id: m};

    return Stack(
      children: [
        // reverse: true —— pixels=0 是底部（最新消息）。
        // 顶部加载更早历史是往列表另一端追加，现有内容偏移不变，
        // 视口天然保持不动，这是聊天列表不跳动的关键。
        ListView.builder(
          controller: _scrollController,
          reverse: true,
          padding: const EdgeInsets.symmetric(vertical: 8),
          itemCount: items.length,
          // 新消息从底部插入会让所有下标后移，按 key 找回新下标，
          // 让消息子树（语音播放态等）跟着消息走而不是按位置复用
          findChildIndexCallback: (key) => _findItemIndex(key, items),
          itemBuilder: (context, index) {
            // reverse 后 index 0 是最新一条，倒着取 items。
            // 必须按消息 id 加 key：新消息从底部插入会让所有下标后移，
            // 没有 key 时 Flutter 按位置复用 Element，语音播放态等会串到
            // 别的消息上。
            final item = items[items.length - 1 - index];
            return switch (item) {
              _DateItem(date: final date) => KeyedSubtree(
                key: ValueKey('date-${date.year}-${date.month}-${date.day}'),
                child: _DateHeader(date: date),
              ),
              _MessageItem(message: final message) => KeyedSubtree(
                key: ValueKey('msg-${message.id}'),
                child: _wrapWithHighlight(
                  message.id,
                  _buildMessageItem(message, messageMap, senderNames,
                      mentionHighlightNames,
                      isDesktop: isDesktop, messages: messages),
                ),
              ),
            };
          },
        ),
        // 不在底部时收到新消息的提示条（右下角），点击滚动到最新
        if (_newMessageCount > 0) _buildNewMessageBar(),
      ],
    );
  }

  /// 单条消息：系统消息居中灰字；他人消息在气泡上方显示发送者昵称
  ///（微信 PC 群聊形态）
  Widget _buildMessageItem(
    Message message,
    Map<String, Message> messageMap,
    Map<String, String> senderNames,
    Set<String> mentionHighlightNames, {
    required bool isDesktop,
    required List<Message> messages,
  }) {
    // 群事件系统消息（建群/加入/移出/退群）：居中灰字，无气泡；
    // 结构化事件按本端语言渲染，旧版纯文本原样展示
    if (message.type == 'system') {
      final systemText = renderGroupSystemMessage(
        message.content ?? '',
        t: (key) => context.tr(key),
        tp: (key, params) => context.trp(key, params),
      );
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 24),
          child: Text(
            systemText,
            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
        ),
      );
    }

    final bubble = MessageBubble(
      message: message,
      messageMap: messageMap,
      onReply: () => setState(() => _replyingToMessage = message),
      onRecall: () => ref
          .read(groupServiceProvider)
          .recallGroupMessage(widget.groupId, message.id),
      onReedit: _fillInputForReedit,
      onAvatarTap: widget.onAvatarTap,
      onTranscriptionGrow: _onTranscriptionGrow,
      mentionTexts: mentionHighlightNames,
      // 长按对方头像插入@昵称
      onAvatarLongPress: (_, name) => _insertMention(name),
      // PC 端图片点击打开独立预览窗；移动端走默认全屏页
      onImageTap: isDesktop
          ? (path) => openConversationImagePreview(messages, path)
          : null,
    );

    if (message.isMe) return bubble;

    final senderName = senderNames[message.senderDeviceId]?.isNotEmpty == true
        ? senderNames[message.senderDeviceId]!
        : context.tr('user');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          // 与气泡左缘对齐：列表边距 8 + 头像 36 + 气泡 margin 8
          padding: const EdgeInsets.only(left: 52, top: 4),
          child: Text(
            senderName,
            style: TextStyle(fontSize: 12, color: Colors.grey[600]),
          ),
        ),
        bubble,
      ],
    );
  }

  /// reverse 列表里按 key 找回列表项的新下标（供 findChildIndexCallback）
  int? _findItemIndex(Key key, List<_ListItem> items) {
    if (key is! ValueKey<String>) return null;
    final value = key.value;
    final int index;
    if (value.startsWith('msg-')) {
      final id = value.substring(4);
      index = items.indexWhere(
        (item) => item is _MessageItem && item.message.id == id,
      );
    } else if (value.startsWith('date-')) {
      index = items.indexWhere(
        (item) =>
            item is _DateItem &&
            'date-${item.date.year}-${item.date.month}-${item.date.day}' ==
                value,
      );
    } else {
      return null;
    }
    if (index < 0) return null;
    return items.length - 1 - index;
  }

  /// 定位落点善后：reverse 列表里目标消息在列表最旧一端（视口顶部）。
  /// 向前补一页历史后再把目标滚动到视口中间——目标前后的消息都进入视口，
  /// 列表保持完整会话形态。
  Future<void> _settleAnchor() async {
    try {
      final provider = groupMessageListProvider(widget.groupId);
      if (ref.read(provider).hasMore) {
        await ref.read(provider.notifier).loadMore();
        if (!mounted || !_scrollController.hasClients) return;
        // reverse 列表追加更早历史不会移动当前视口，等一帧让新内容完成布局
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_scrollController.hasClients) return;
      }
      // 目标居中：前后消息都显示出来
      final targetContext = _anchorKey.currentContext;
      if (targetContext != null && targetContext.mounted) {
        await Scrollable.ensureVisible(
          targetContext,
          alignment: 0.5,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    } finally {
      _anchorSettling = false;
      // 定位完成后停在历史位置：立即冻结列表尾部，避免之后的新消息
      // 从底部插入把目标位置顶走
      if (mounted &&
          _scrollController.hasClients &&
          _scrollController.position.pixels > 0.5 &&
          _frozenTailMessageId == null) {
        _frozenTailMessageId = _prevLastMessageId;
      }
    }
  }

  /// 搜索跳转的目标消息：整行背景从主题色淡出，提示定位到哪条。
  Widget _wrapWithHighlight(String messageId, Widget child) {
    if (messageId != _highlightMessageId) return child;
    return TweenAnimationBuilder<double>(
      key: _anchorKey,
      tween: Tween(begin: 1, end: 0),
      duration: const Duration(milliseconds: 1600),
      builder: (context, value, child) => Container(
        color: context.colors.accent.withValues(alpha: 0.25 * value),
        child: child,
      ),
      child: child,
      onEnd: () {
        if (mounted && _highlightMessageId == messageId) {
          setState(() => _highlightMessageId = null);
        }
      },
    );
  }

  /// 右下角"收到 N 条新消息"提示条
  Widget _buildNewMessageBar() {
    return Positioned(
      right: 12,
      bottom: 12,
      child: Material(
        color: context.colors.accent,
        borderRadius: BorderRadius.circular(16),
        elevation: 4,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _scrollToLatest,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.arrow_downward, size: 14, color: Colors.white),
                const SizedBox(width: 4),
                Text(
                  context.trp('newMessagesBar', {'count': '$_newMessageCount'}),
                  style: const TextStyle(fontSize: 12, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 回到最新消息并清除提示条（reverse 列表里 0 即底部）。
  /// 用 jumpTo 而不是动画：解冻会把攒下的新消息一次性插到列表底部，
  /// 动画过程中插入会让内容在动画里再跳一次。
  void _scrollToLatest() {
    if (!_scrollController.hasClients) return;
    setState(() {
      _newMessageCount = 0;
      _frozenTailMessageId = null;
    });
    _scrollController.jumpTo(0);
  }

  /// 语音转写内容增长：本来停在底部附近时跟随滚动，保持新文本可见；
  /// 翻历史时不拽动视口（阈值与新消息贴底逻辑一致）
  void _onTranscriptionGrow() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels > 200) return;
    // 等本帧布局完成（卡片已增高）再落到底部
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(0);
    });
  }

  List<_ListItem> _buildMessageListItems(List<Message> messages) {
    final items = <_ListItem>[];
    DateTime? lastDate;

    for (final message in messages) {
      final date = DateTime.fromMillisecondsSinceEpoch(message.timestamp);
      final day = DateTime(date.year, date.month, date.day);

      if (lastDate == null || day != lastDate) {
        items.add(_DateItem(day));
        lastDate = day;
      }
      items.add(_MessageItem(message));
    }

    return items;
  }

  /// 群里有成员离线时提示一次"可能收不到消息"；用户点"知道了"后
  /// 持久化记录，之后不再提示。
  Future<void> _maybeShowOfflineNotice() async {
    final ack = await _chatService.settingsService.getGroupOfflineNoticeAck();
    if (ack || !mounted) return;
    final members =
        ref.read(groupMembersProvider(widget.groupId)).valueOrNull ?? [];
    final onlineIds = ref
            .read(onlineDevicesProvider)
            .valueOrNull
            ?.map((d) => d.deviceId)
            .toSet() ??
        {};
    final myId = _chatService.myDeviceInfo.deviceId;
    final hasOffline = members.any((m) =>
        m.deviceId != myId &&
        m.role != 'kicked' &&
        !onlineIds.contains(m.deviceId));
    if (!hasOffline || !mounted) return;
    await showDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        content: Text(context.tr('groupOfflineNotice')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(context.tr('gotIt')),
          ),
        ],
      ),
    );
    await _chatService.settingsService.setGroupOfflineNoticeAck();
  }

  void _sendMessage() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;

    final replyToMessageId = _replyingToMessage?.id;
    // 发送时从文本扫描@提及：候选列表插入的、手动敲的都算，
    // 删掉@文本即取消提及（@所有人记为特殊值 'all'）
    final mentions = extractMentions(
      text,
      _memberNames(),
      allLabel: context.tr('mentionAll'),
    );
    ref.read(groupServiceProvider).sendGroupText(
          widget.groupId,
          text,
          replyToMessageId: replyToMessageId,
          mentions: mentions.isEmpty ? null : mentions,
        );
    _controller.clear();
    // 已发送，清掉本会话草稿
    _draftSaveTimer?.cancel();
    _draftsNotifier.setDraft(groupConversationId(widget.groupId), '');
    // 移动端发送后保持键盘打开（部分输入法在 send 动作后收起键盘）
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      _focusNode.requestFocus();
    }
    if (_showMentionList) {
      setState(() {
        _showMentionList = false;
        _mentionQuery = '';
        _mentionStart = -1;
      });
    }
    if (_replyingToMessage != null) {
      setState(() => _replyingToMessage = null);
    }
    _maybeShowOfflineNotice();
  }

  /// 群成员 deviceId → 显示名（@扫描用）：在线昵称打底，已知设备/备注覆盖；
  /// 被移出的成员不参与匹配
  Map<String, String> _memberNames() {
    final knownDevices = ref.read(knownDevicesProvider).valueOrNull ?? [];
    final onlineDevices = ref.read(onlineDevicesProvider).valueOrNull ?? [];
    final names = <String, String>{
      for (final d in onlineDevices) d.deviceId: d.displayName,
      for (final d in knownDevices) d.id: d.effectiveName,
    };
    final members =
        ref.read(groupMembersProvider(widget.groupId)).valueOrNull ?? [];
    return {
      for (final m in members)
        if (m.role != 'kicked' && (names[m.deviceId]?.isNotEmpty == true))
          m.deviceId: names[m.deviceId]!,
    };
  }

  /// 检测光标前是否处于 @ 输入态：@ 在文本开头或空白字符之后，
  /// 且 @ 与光标之间没有空白（中间的字符作为成员过滤词）
  void _updateMentionState() {
    final text = _controller.text;
    final caret = _controller.selection.baseOffset;
    var show = false;
    var query = '';
    var atIndex = -1;
    if (caret >= 0 && caret <= text.length) {
      final beforeCaret = text.substring(0, caret);
      atIndex = beforeCaret.lastIndexOf('@');
      if (atIndex >= 0) {
        final atOk = atIndex == 0 ||
            beforeCaret[atIndex - 1] == ' ' ||
            beforeCaret[atIndex - 1] == '\n';
        final q = beforeCaret.substring(atIndex + 1);
        if (atOk &&
            !q.contains(' ') &&
            !q.contains('\n') &&
            q.length <= 20) {
          show = true;
          query = q;
        }
      }
    }
    if (show != _showMentionList ||
        query != _mentionQuery ||
        atIndex != _mentionStart) {
      setState(() {
        _showMentionList = show;
        _mentionQuery = show ? query : '';
        _mentionStart = show ? atIndex : -1;
      });
    }
  }

  /// 选中@候选：把 @过滤词 整段替换为 @昵称+空格，光标移到插入文本后
  void _onMentionSelected(String name) {
    final text = _controller.text;
    final caret = _controller.selection.baseOffset.clamp(0, text.length);
    final start = _mentionStart >= 0 ? _mentionStart : caret;
    final newText = text.replaceRange(start, caret, '@$name ');
    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + name.length + 2),
    );
    setState(() {
      _showMentionList = false;
      _mentionQuery = '';
      _mentionStart = -1;
    });
    _focusNode.requestFocus();
  }

  /// 长按群成员头像插入 @昵称（不触发候选列表状态）
  void _insertMention(String name) {
    insertTextAtCursor(_controller, '@$name ');
    _focusNode.requestFocus();
  }

  /// @候选浮层：首项 @所有人，其余为在册群成员（按 @ 后的输入过滤）
  Widget _buildMentionPicker(
    List<GroupMember> members,
    Map<String, String> senderNames,
    String? myDeviceId,
  ) {
    final allLabel = context.tr('mentionAll');
    final query = _mentionQuery.toLowerCase();
    final labels = <String>[
      if (query.isEmpty || allLabel.toLowerCase().contains(query)) allLabel,
      for (final m in members)
        if (m.role != 'kicked' &&
            m.deviceId != myDeviceId &&
            (senderNames[m.deviceId]?.isNotEmpty == true) &&
            (query.isEmpty ||
                senderNames[m.deviceId]!.toLowerCase().contains(query)))
          senderNames[m.deviceId]!,
    ];
    if (labels.isEmpty) return const SizedBox.shrink();

    return Container(
      constraints: const BoxConstraints(maxHeight: 240),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      // 背景由 Material 承载，保证 ListTile 的 ink 效果可见（否则 debug 下会断言）
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ListView.builder(
        shrinkWrap: true,
        padding: EdgeInsets.zero,
        itemCount: labels.length,
        itemBuilder: (context, index) => ListTile(
          dense: true,
          leading: Icon(
            labels[index] == allLabel ? Icons.groups : Icons.person_outline,
            size: 20,
          ),
          title: Text('@${labels[index]}'),
          onTap: () => _onMentionSelected(labels[index]),
        ),
      ),
      ),
    );
  }

  /// 媒体工具栏（v1 只做图片和文件，不做语音）。
  /// 桌面端：文件 + 截屏；移动端：相册 + 拍照 + 文件。
  Widget _buildToolbar() {
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    if (isDesktop) {
      return Row(
        children: [
          InputToolbarButton(
            key: _emojiButtonKey,
            icon: AppIcons.emoji,
            tooltip: context.tr('emoji'),
            onPressed: _toggleEmojiPopover,
          ),
          const SizedBox(width: 6),
          InputToolbarButton(
            icon: AppIcons.attach,
            tooltip: context.tr('sendFile'),
            onPressed: _pickFile,
          ),
          const SizedBox(width: 6),
          ScreenshotToolButton(
            onCapture: ({hideWindow = false}) =>
                _captureScreenshot(hideWindow: hideWindow),
          ),
        ],
      );
    }

    return Row(
      children: [
        IconButton(
          iconSize: 21,
          onPressed: _toggleEmojiBoard,
          icon: Icon(
            _showEmojiBoard ? AppIcons.keyboard : AppIcons.emoji,
            size: 21,
          ),
          tooltip: _showEmojiBoard ? context.tr('collapseEmoji') : context.tr('emoji'),
        ),
        IconButton(
          iconSize: 21,
          onPressed: _pickImage,
          icon: const Icon(AppIcons.image, size: 21),
          tooltip: context.tr('image'),
        ),
        IconButton(
          iconSize: 21,
          onPressed: _takePhoto,
          icon: const Icon(AppIcons.camera, size: 21),
          tooltip: context.tr('camera'),
        ),
        IconButton(
          iconSize: 21,
          onPressed: _pickFile,
          icon: const Icon(AppIcons.attach, size: 21),
          tooltip: context.tr('file'),
        ),
        IconButton(
          iconSize: 21,
          onPressed: _toggleRecording,
          icon: Icon(
            _isRecording ? AppIcons.stop : AppIcons.mic,
            size: 21,
          ),
          tooltip: _isRecording ? context.tr('stopRecording') : context.tr('voice'),
          color: _isRecording ? Colors.red : null,
        ),
      ],
    );
  }

  /// 录音开关：停止后作为群语音消息发送（仿 chat_panel 的 _toggleRecording）
  Future<void> _toggleRecording() async {
    if (_isRecording) {
      final path = await _mediaService.stopRecording();
      final durationSec = _recordingStartTime != null
          ? ((DateTime.now().millisecondsSinceEpoch - _recordingStartTime!) / 1000).round()
          : 0;
      setState(() {
        _isRecording = false;
        _recordingStartTime = null;
      });
      if (path != null) {
        await ref.read(groupServiceProvider).sendGroupAudio(
              widget.groupId,
              path,
              durationSec,
              replyToMessageId: _replyingToMessage?.id,
            );
        _clearReply();
        _maybeShowOfflineNotice();
      }
    } else {
      final started = await _mediaService.startRecording();
      if (started) {
        setState(() {
          _isRecording = true;
          _recordingStartTime = DateTime.now().millisecondsSinceEpoch;
        });
      }
    }
  }

  /// 发送动态表情：内置 .tgs 资源写到临时文件，按群图片消息走现有发送管线；
  /// 接收端按扩展名用 Lottie 渲染。
  Future<void> _sendSticker(String assetPath) async {
    try {
      final data = await rootBundle.load(assetPath);
      final dir = await getTemporaryDirectory();
      final file = File(p.join(dir.path, p.basename(assetPath)));
      await file.writeAsBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        flush: true,
      );
      await ref.read(groupServiceProvider).sendGroupImage(
            widget.groupId,
            file.path,
            replyToMessageId: _replyingToMessage?.id,
          );
      _clearReply();
    } catch (e) {
      if (mounted) {
        showAppSnackBar(
          context,
          context.trp('sendFailed', {'error': '$e'}),
          type: AppToastType.error,
        );
      }
    }
  }

  Future<void> _pickImage() async {
    final path = await _mediaService.pickImageFromGallery();
    if (path == null) return;
    await _sendImage(path);
  }

  Future<void> _takePhoto() async {
    final path = await _mediaService.takePhoto();
    if (path == null) return;
    await _sendImage(path);
  }

  /// 发图片：压缩（复用 1:1 的调用方式）后走群媒体发送
  Future<void> _sendImage(String path) async {
    final compressed = await _mediaService.compressImage(path);
    await ref.read(groupServiceProvider).sendGroupImage(
          widget.groupId,
          compressed ?? path,
          replyToMessageId: _replyingToMessage?.id,
        );
    _clearReply();
    _maybeShowOfflineNotice();
  }

  Future<void> _pickFile() async {
    final pickedFile = await _mediaService.pickFile();
    if (pickedFile == null) return;

    if (pickedFile.size > _maxGroupFileSize) {
      if (mounted) {
        showAppSnackBar(
          context,
          context.tr('groupFileTooLarge'),
          type: AppToastType.error,
        );
      }
      return;
    }

    await ref.read(groupServiceProvider).sendGroupFile(
          widget.groupId,
          pickedFile.path,
          pickedFile.name,
          pickedFile.size,
          replyToMessageId: _replyingToMessage?.id,
        );
    _clearReply();
    _maybeShowOfflineNotice();
  }

  /// 桌面端截屏：macOS 走 ScreenCaptureKit，Windows/Linux 调 flameshot；
  /// 下拉菜单可选"隐藏窗口截图"（[hideWindow]），成功后作为图片消息发送。
  Future<void> _captureScreenshot({bool hideWindow = false}) async {
    final available = await ScreenshotService.isAvailable;
    if (!available) {
      if (mounted) {
        showAppSnackBar(
          context,
          context.tr('flameshotMissing'),
          type: AppToastType.error,
        );
      }
      return;
    }

    final result = await ScreenshotService.captureToFile(hideWindow: hideWindow);
    if (result.success) {
      await ref.read(groupServiceProvider).sendGroupImage(
            widget.groupId,
            result.path!,
            replyToMessageId: _replyingToMessage?.id,
          );
      _clearReply();
      _maybeShowOfflineNotice();
    } else if (result.error != null && mounted) {
      showAppSnackBar(
        context,
        result.error!,
        type: AppToastType.error,
      );
    }
  }

  /// 撤回后"重新编辑"：原文回填输入框，光标移到末尾并聚焦
  void _fillInputForReedit(String text) {
    _controller.text = text;
    _controller.selection = TextSelection.collapsed(offset: text.length);
    _focusNode.requestFocus();
  }

  void _clearReply() {
    if (_replyingToMessage != null) {
      setState(() => _replyingToMessage = null);
    }
  }

  /// 桌面端表情浮层：在表情按钮上方弹出，选择后自动关闭。
  void _toggleEmojiPopover() {
    final close = _emojiPopoverClose;
    if (close != null) {
      close();
      return;
    }
    _emojiPopoverClose = showEmojiPopover(
      context: context,
      anchorKey: _emojiButtonKey,
      onClosed: () => _emojiPopoverClose = null,
      builder: (close) => EmojiBoard(
        height: 300,
        onEmojiTap: (emoji) {
          insertTextAtCursor(_controller, emoji);
          close();
        },
        onBackspace: () => backspaceAtCursor(_controller),
        onStickerTap: (path) {
          _sendSticker(path);
          close();
        },
      ),
    );
  }

  /// 表情按钮：展开面板时收起系统键盘（移动端），收起后恢复焦点。
  /// 面板展开期间输入框为 readOnly（仅移动端），保证键盘与面板互斥，
  /// 不会出现两者同时打开的情况。
  void _toggleEmojiBoard() {
    setState(() => _showEmojiBoard = !_showEmojiBoard);
    if (_showEmojiBoard) {
      _focusNode.unfocus();
    } else {
      // readOnly 要等重建后才解除，焦点请求放到下一帧，否则键盘弹不出
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  Widget _buildTextField() {
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    final field = TextField(
      controller: _controller,
      focusNode: _focusNode,
      // 表情面板展开时输入框只读（仅移动端）：从机制上保证键盘与
      // 面板互斥，不会因焦点残留导致键盘和面板同时出现。
      // 桌面端无软键盘，不做只读，面板展开时仍可正常打字。
      readOnly: !isDesktop && _showEmojiBoard,
      // 点回输入框时收起表情面板并弹出键盘（系统键盘接管底部）。
      // readOnly 要等重建后才解除，焦点请求放到下一帧
      onTap: () {
        if (_showEmojiBoard) {
          setState(() => _showEmojiBoard = false);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _focusNode.requestFocus();
          });
        }
      },
      // @候选列表的展开/过滤/关闭随输入实时更新
      // @候选列表的展开/过滤/关闭随输入实时更新；同时防抖保存草稿
      onChanged: (_) {
        _updateMentionState();
        _scheduleDraftSave();
      },
      style: isDesktop
          ? TextStyle(
              fontSize: 14,
              height: 1.5,
              color: context.colors.textPrimary,
            )
          : null,
      decoration: InputDecoration(
        hintText: context.tr('inputMessage'),
        // 桌面端边框/底色由外层输入卡片负责，输入框本身无边框、无填充
        isCollapsed: isDesktop,
        contentPadding: isDesktop
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        filled: !isDesktop,
        fillColor: context.colors.inputBg,
        hintStyle: isDesktop
            ? TextStyle(fontSize: 14, color: context.colors.textTertiary)
            : null,
        border: isDesktop
            ? InputBorder.none
            : const OutlineInputBorder(
                borderRadius: BorderRadius.all(Radius.circular(20)),
                borderSide: BorderSide.none,
              ),
      ),
      // 桌面端：输入区是可拖拽调高的多行区域，输入框撑满剩余高度；
      // 回车发送 / 修饰键+回车换行在 _handleKeyEvent（focusNode）里处理
      expands: isDesktop,
      minLines: isDesktop ? null : 1,
      maxLines: isDesktop ? null : 1,
      textAlignVertical: isDesktop ? TextAlignVertical.top : null,
      keyboardType: isDesktop ? TextInputType.multiline : TextInputType.text,
      textInputAction: isDesktop ? TextInputAction.newline : TextInputAction.send,
      onSubmitted: isDesktop ? null : (_) => _sendMessage(),
    );

    return field;
  }
}

sealed class _ListItem {}

class _DateItem implements _ListItem {
  final DateTime date;

  const _DateItem(this.date);
}

class _MessageItem implements _ListItem {
  final Message message;

  const _MessageItem(this.message);
}

class _DateHeader extends StatelessWidget {
  final DateTime date;

  const _DateHeader({required this.date});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));

    String label;
    if (date == today) {
      label = context.tr('today');
    } else if (date == yesterday) {
      label = context.tr('yesterday');
    } else {
      label = DateFormat('yyyy-MM-dd').format(date);
    }

    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 12),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
