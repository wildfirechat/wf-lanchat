import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cross_file/cross_file.dart';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:intl/intl.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../../l10n/app_strings.dart';
import '../../models/my_device_info.dart';
import '../../models/online_device.dart';
import '../../providers/chat_providers.dart';
import '../../providers/desktop_layout_provider.dart';
import '../../services/cache_service.dart';
import '../../services/database.dart';
import '../../services/media_service.dart';
import '../../services/notification_service.dart';
import '../../services/settings_service.dart';
import '../../services/tray_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/conversation_preview.dart';
import '../widgets/blocked_devices_view.dart';
import '../widgets/app_toast.dart';
import '../widgets/input_hint.dart';
import '../widgets/settings_card.dart';
import '../widgets/turn_server_editor.dart';
import '../widgets/call_actions.dart';
import '../widgets/chat_panel.dart';
import '../widgets/conversation_avatar.dart';
import '../widgets/conversation_send_state_badge.dart';
import '../widgets/conversation_menu.dart';
import '../widgets/conversation_settings_panel.dart';
import '../widgets/create_group_view.dart';
import '../widgets/device_avatar.dart';
import '../widgets/group_avatar.dart';
import '../widgets/device_detail_view.dart';
import '../widgets/device_group_picker.dart';
import '../widgets/device_grouped_list.dart';
import '../widgets/group_chat_panel.dart';
import '../widgets/legal_document_page.dart';
import '../widgets/mention_preview_text.dart';
import '../widgets/nickname_setup_dialog.dart';
import '../widgets/eula_dialog.dart';
import '../widgets/pc_resize_handle.dart';
import '../widgets/search_hits_dialog.dart';
import '../widgets/small_switch.dart';
import '../widgets/user_profile_card.dart';
import '../widgets/windows_caption.dart';

/// 桌面端主页面，三栏布局（侧边栏 + 列表区 + 聊天区）
class DesktopHomePage extends ConsumerStatefulWidget {
  const DesktopHomePage({super.key});

  @override
  ConsumerState<DesktopHomePage> createState() => _DesktopHomePageState();
}

class _DesktopHomePageState extends ConsumerState<DesktopHomePage> {
  /// 群文件大小上限（帧上限 50MB 留协议头余量），与 GroupChatPanel 一致
  static const int _maxGroupFileSize = 45 * 1024 * 1024;

  int _selectedSidebarIndex = 0; // 0: 消息, 1: 通讯录, 2: 设置
  String? _selectedConversationId;
  _DeviceDetailInfo? _selectedDeviceDetail;
  String? _selectedSettingsItem;
  String _searchText = '';
  StreamSubscription<String>? _notificationSub;

  /// 会话搜索的消息命中结果：conversationId -> 命中消息（时间倒序），防抖更新。
  Map<String, List<Message>> _searchHits = {};
  Timer? _searchDebounce;

  /// 设备分组列表的折叠分区（内存即可，不持久化）
  final Set<String> _collapsedGroupIds = {};

  /// 会话搜索框控制器（选中搜索结果后清空搜索状态用）
  final TextEditingController _searchController = TextEditingController();

  /// 消息跳转请求序号（保证重复点击同一条也能触发）
  int _jumpNonce = 0;

  /// 右侧会话设置侧栏当前依附的会话 id（切换会话自动收起）
  String? _settingsPanelConversationId;

  // 中栏宽度拖拽：记录起点宽度与累计位移，结束时落盘。
  double _resizeStartWidth = DesktopLayoutNotifier.defaultWidth;
  double _resizeOffset = 0;

  @override
  void initState() {
    super.initState();
    _notificationSub = NotificationService().notificationTapStream.listen(_onNotificationTap);
    _bootstrap();
  }

  /// 启动流程：先检查 EULA（App Store 1.2 合规）。未同意时先弹不可跳过的
  /// EULA 弹窗，同意后才触发 ChatService / GroupService 初始化——这样系统
  /// 权限弹窗（通知/本地网络）和任何网络行为都发生在用户同意协议之后。
  Future<void> _bootstrap() async {
    final eulaAccepted =
        await ref.read(chatServiceProvider).settingsService.getEulaAccepted();
    if (!mounted) return;
    if (!eulaAccepted) {
      await showEulaDialog(context, ref);
      if (!mounted) return;
    }
    // EULA 已同意：现在才启动服务并初始化
    ref.read(chatServiceInitProvider);
    ref.read(groupServiceInitProvider);
    await ref.read(chatServiceInitProvider.future);
    if (!mounted) return;
    final hasName = await ref.read(chatServiceProvider).hasCustomDisplayName();
    if (!hasName && mounted) {
      await showNicknameSetupDialog(context, ref);
    }
  }

  @override
  void dispose() {
    _notificationSub?.cancel();
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _onNotificationTap(String conversationId) async {
    if (!mounted) return;
    // 先把"当前会话"指向通知对应的会话：窗口恢复触发的自动已读要清的是
    // 这条通知的会话，而不是原先停留在里面的另一个会话。
    ref.read(chatServiceProvider).setCurrentConversationId(conversationId);
    // 窗口可能正隐藏在托盘/最小化：走 TrayService 统一恢复（Linux 还要
    // 取消 skipTaskbar），并把前台状态同步给 ChatService。
    await TrayService.instance.showWindow();
    if (!mounted) return;
    setState(() {
      _selectedSidebarIndex = 0;
      _selectedConversationId = conversationId;
    });
    // 如果该会话已经打开，widget 不会重建，initState 的已读逻辑不会跑，
    // 这里显式清未读/撤通知。
    await ref.read(chatServiceProvider).markConversationRead(conversationId);
  }

  @override
  Widget build(BuildContext context) {
    final initAsync = ref.watch(chatServiceInitProvider);
    final colors = context.colors;

    // 深层组件（如语音消息"转文字"的未配置引导）请求跳到某个设置页
    ref.listen<SettingsJump?>(settingsJumpProvider, (_, next) {
      if (next == null || !mounted) return;
      setState(() {
        _selectedSidebarIndex = 2;
        _selectedSettingsItem = next.item;
        _selectedConversationId = null;
        _selectedDeviceDetail = null;
      });
    });

    // 切换会话或切到通讯录/设置页时关掉会话设置面板：
    // 面板只对当前选中的会话有效，选中态变了就清理（帧后 setState，
    // 避免 build 期间直接改状态），否则切回同一会话时面板会意外复现。
    if (_settingsPanelConversationId != null &&
        _settingsPanelConversationId != _selectedConversationId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _settingsPanelConversationId = null);
      });
    }

    // 桌面端主题覆盖：主色切品牌蓝、发丝线/hover 蒙版取自 AppColors、去水波纹。
    final base = Theme.of(context);
    return Theme(
      data: base.copyWith(
        colorScheme: base.colorScheme.copyWith(
          primary: colors.accent,
          onPrimary: colors.onAccent,
        ),
        dividerColor: colors.hairline,
        hoverColor: colors.hoverOverlay,
        highlightColor: colors.hoverOverlay,
        splashFactory: NoSplash.splashFactory,
      ),
      child: Scaffold(
        // 窗口底色与侧栏一致：中栏+右栏组成的圆角卡片浮在其上（微信 PC 观感）
        backgroundColor: colors.sidebarBgDesktop,
        body: initAsync.when(
          data: (_) => Column(
            children: [
              // Windows 自绘标题栏（macOS 用原生交通灯，Linux 用系统标题栏）
              if (Platform.isWindows) const WindowsCaption(),
              Expanded(
                child: Row(
                  children: [
                    _buildSidebar(),
                    // 中栏 + 右栏合为一张圆角卡片：上/右/下留出边距露出窗口底色，
                    // 左缘贴侧栏；不描边，区域间无分割线
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(
                            top: 4, right: 4, bottom: 4),
                        child: ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Row(
                              children: [
                                // 宽度单独用 Consumer 订阅：拖拽期间只重建 SizedBox，
                                // 中栏子树作为 child 复用，不逐帧重建列表。
                                Consumer(
                                  builder: (context, ref, child) {
                                    final width = ref.watch(
                                      desktopLayoutProvider.select(
                                          (s) => s.middleColumnWidth),
                                    );
                                    return SizedBox(
                                        width: width, child: child);
                                  },
                                  child: _buildListPanel(),
                                ),
                                Expanded(
                                  child: Stack(
                                    children: [
                                      Positioned.fill(
                                          child: _buildChatPanel()),
                                      // 中右栏的拖拽分隔条（常态无线，悬停才显现）。
                                      // 加厚的命中区向右压在右栏上，避免挤在两栏之间。
                                      Positioned(
                                        left: 0,
                                        top: 0,
                                        bottom: 0,
                                        width: 6,
                                        child: _buildColumnResizeHandle(),
                                      ),
                                    ],
                                  ),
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
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, stack) => Center(child: Text(context.trp('initFailed', {'error': '$err'}))),
        ),
      ),
    );
  }

  /// 中栏与右栏之间的分隔条。作为右栏的浮层放置：发丝线贴左缘落在两栏交界处，
  /// 命中区透明地压在右栏内容上，中栏侧不占一像素（否则会把发丝线推离列表滚动条）。
  Widget _buildColumnResizeHandle() {
    return PcResizeHandle(
      axis: PcResizeAxis.horizontal,
      lineAlignment: Alignment.centerLeft,
      onDragStart: () {
        _resizeStartWidth = ref.read(desktopLayoutProvider).middleColumnWidth;
        _resizeOffset = 0;
      },
      onDragDelta: (delta) {
        _resizeOffset += delta;
        ref
            .read(desktopLayoutProvider.notifier)
            .setMiddleColumnWidth(_resizeStartWidth + _resizeOffset);
      },
      onDragEnd: () => ref.read(desktopLayoutProvider.notifier).persist(),
    );
  }

  /// 左侧边栏
  Widget _buildSidebar() {
    final colors = context.colors;
    // macOS 隐藏标题栏后红绿灯悬浮在侧栏顶部，首个元素下移避让，
    // 再整体下移 40，让头像和图标不被交通灯区域挤压。
    final double topInset = Platform.isMacOS ? 80 : 60;

    // 侧栏空白处按住可拖动窗口（macOS 隐藏标题栏后没有系统拖动区）。
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      child: Container(
        width: 62,
        color: colors.sidebarBgDesktop,
        child: Column(
          children: [
            SizedBox(height: topInset),
            _buildAvatarButton(),
            const SizedBox(height: 24),
            _buildSidebarButton(Icons.chat_bubble_outline_rounded, context.tr('messages'), 0),
            _buildSidebarButton(Icons.devices, context.tr('contacts'), 1),
            const Spacer(),
            _buildSidebarButton(Icons.settings_outlined, context.tr('settings'), 2),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildAvatarButton() {
    final myInfoAsync = ref.watch(myDeviceInfoProvider);

    // 点击自己的头像：在点击位置附近弹出资料卡（头像/昵称/设备名/平台），
    // 资料修改入口在 设置 → 我的资料
    return GestureDetector(
      onTapUp: (details) {
        final info = myInfoAsync.valueOrNull;
        if (info != null) {
          showUserProfileCard(
            context,
            deviceId: info.deviceId,
            position: details.globalPosition,
          );
        }
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: myInfoAsync.when(
          data: (info) => _AvatarButton(info: info),
          loading: () => const CircleAvatar(child: CircularProgressIndicator(strokeWidth: 2)),
          error: (_, __) => const CircleAvatar(child: Icon(Icons.person)),
        ),
      ),
    );
  }

  Widget _buildSidebarButton(IconData icon, String tooltip, int index) {
    // 消息 tab 显示所有会话未读数之和（与移动端一致）
    final badgeCount = index == 0
        ? ref.watch(conversationsProvider).valueOrNull?.fold<int>(
              0,
              (sum, c) => sum + c.unreadCount,
            ) ??
            0
        : null;
    return _SidebarTabButton(
      icon: icon,
      tooltip: tooltip,
      selected: _selectedSidebarIndex == index,
      badgeCount: badgeCount,
      onTap: () {
        if (_selectedSidebarIndex != index) {
          _searchController.clear();
          setState(() {
            _selectedSidebarIndex = index;
            _searchText = '';
            _searchHits = {};
            _selectedConversationId = null;
            _selectedDeviceDetail = null;
            _selectedSettingsItem = null;
          });
        }
      },
    );
  }

  /// 中间列表区。宽度由 desktopLayoutProvider 经外层 SizedBox 约束，
  /// 与右栏的分隔线由 PcResizeHandle 绘制，这里不再画边框。
  ///
  /// 必须用 Material 而不是 Container：ListTile 的 selectedTileColor/hover
  /// 通过 Ink 画在最近的 Material 祖先上，Container 是不透明色块，会把 Ink 盖没。
  Widget _buildListPanel() {
    return Material(
      color: context.colors.middleBgDesktop,
      child: switch (_selectedSidebarIndex) {
        0 => _buildConversationsList(),
        1 => _buildDevicesList(),
        2 => _buildSettingsList(),
        _ => const SizedBox.shrink(),
      },
    );
  }

  /// 中栏顶部搜索栏：60 高的横条里放 28 高的搜索框（微信 PC 形态），无标题文字。
  Widget _buildSearchHeader({
    required String hintText,
    ValueChanged<String>? onChanged,
    TextEditingController? controller,
    Widget? trailing,
  }) {
    final colors = context.colors;
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      alignment: Alignment.center,
      child: Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 32,
              child: TextField(
                controller: controller,
                style: TextStyle(fontSize: 12, color: colors.textPrimary),
                decoration: InputDecoration(
                  hintText: hintText,
                  hintStyle: TextStyle(fontSize: 12, color: colors.textSecondary),
                  prefixIcon: Icon(Icons.search_rounded, size: 15, color: colors.textSecondary),
                  prefixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                  filled: true,
                  fillColor: colors.searchBg,
                  contentPadding: EdgeInsets.zero,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (value) {
                  final keyword = value.trim();
                  setState(() => _searchText = keyword);
                  onChanged?.call(keyword);
                },
              ),
            ),
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  /// 会话搜索：除内存过滤会话名/摘要外，防抖检索消息内容并按会话分组。
  void _onConversationSearchChanged(String keyword) {
    _searchDebounce?.cancel();
    if (keyword.isEmpty) {
      setState(() => _searchHits = {});
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      final messages =
          await ref.read(chatServiceProvider).searchMessageContents(keyword);
      if (!mounted || _searchText != keyword) return;
      final grouped = <String, List<Message>>{};
      for (final m in messages) {
        grouped.putIfAbsent(m.conversationId, () => []).add(m);
      }
      setState(() => _searchHits = grouped);
    });
  }

  /// 搜索框后面的 + 按钮（发起群聊/新建分组共用样式）：无 tooltip、无 hover 背景变化
  Widget _buildHeaderPlusButton({required VoidCallback onTap}) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 32,
          height: 32,
          margin: const EdgeInsets.only(left: 8),
          decoration: BoxDecoration(
            color: context.colors.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: context.colors.hairline),
          ),
          child: Icon(
            Icons.add,
            size: 18,
            color: context.colors.iconSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildConversationsList() {
    final conversationsAsync = ref.watch(conversationsProvider);
    final mutedAsync = ref.watch(mutedConversationsProvider);
    final onlineDevicesAsync = ref.watch(onlineDevicesProvider);
    final mutedSet = mutedAsync.valueOrNull ?? {};
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    final onlineMap = <String, OnlineDevice>{
      for (final d in onlineDevicesAsync.valueOrNull ?? []) d.deviceId: d,
    };

    return Column(
      children: [
        _buildSearchHeader(
          hintText: context.tr('searchConversations'),
          onChanged: _onConversationSearchChanged,
          controller: _searchController,
          // 发起群聊按钮：无 tooltip、无 hover 背景变化
          trailing: _buildHeaderPlusButton(onTap: _showCreateGroupDialog),
        ),
        const Divider(height: 1),
        Expanded(
          child: conversationsAsync.when(
            data: (conversations) => _buildConversationListView(conversations, mutedSet, onlineMap, blockedIds),
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (err, stack) => Center(child: Text(context.trp('loadFailed', {'error': '$err'}))),
          ),
        ),
      ],
    );
  }

  Widget _buildConversationListView(List<Conversation> conversations, Set<String> mutedSet, Map<String, OnlineDevice> onlineMap, Set<String> blockedIds) {
    // 草稿表与发送状态：驱动摘要前的 [草稿] 与行尾的状态小图标
    // （failed=红色感叹号：发送失败/被拒收；pending=橙色时钟：对方不在线等待重试）
    final drafts = ref.watch(conversationDraftsProvider);
    final sendStates =
        ref.watch(conversationSendStatesProvider).valueOrNull ??
            const <String, String>{};
    final keyword = _searchText.toLowerCase();
    final filtered = conversations.where((c) {
      // 黑名单设备的会话不显示（只能去黑名单列表找到）
      if (!c.id.startsWith('group:') && blockedIds.contains(c.id)) {
        return false;
      }
      if (keyword.isEmpty) return true;
      final name = c.displayName?.toLowerCase() ?? '';
      final preview =
          conversationPreviewText(context, c.lastMessagePreview).toLowerCase();
      // 会话名/摘要命中，或会话内有消息内容命中
      return name.contains(keyword) ||
          preview.contains(keyword) ||
          _searchHits.containsKey(c.id);
    }).toList();

    if (filtered.isEmpty) {
      return Center(child: Text(context.tr('noMessages')));
    }

    // 会话 Item：分割线画在条目的底部（而不是两个条目之间），这样选中
    // 高亮可以把分割线一起包进去，高亮与分割线之间不会露出底色白缝。
    return ListView.builder(
      // 不加左右内边距：选中/悬停底色要占满整个 cell，而不是留出 6px 边
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final conversation = filtered[index];
        final displayName = conversation.displayName?.isNotEmpty == true
            ? conversation.displayName!
            : context.tr('user');
        final isSelected = _selectedConversationId == conversation.id;
        final isGroup = conversation.id.startsWith('group:');
        // 单聊在线状态由头像右下角的状态点表达（绿/灰），条目不再压灰；
        // 群会话没有"在线"概念，不显示状态点
        final peerOnline = onlineMap[conversation.id] != null;
        final isMuted = mutedSet.contains(conversation.id);
        // 该会话的发送状态：failed（发送失败）/ pending（对方不在线，等待重试）/ null
        final sendState = sendStates[conversation.id];
        // 搜索命中的消息：1 条显示该消息摘要，多条显示命中条数。
        final hits = _searchText.isEmpty ? null : _searchHits[conversation.id];
        // 草稿：非搜索状态优先于消息摘要与"正在输入"显示
        final draft = _searchText.isEmpty ? drafts[conversation.id] : null;
        // 对方正在输入：非搜索状态下优先于消息摘要显示（群聊不做 typing，跳过）
        final isTyping = draft == null &&
            _searchText.isEmpty &&
            !isGroup &&
            ref.watch(typingProvider(conversation.id));
        final subtitleText = isTyping
            ? context.tr('typing')
            : hits == null
                ? conversationPreviewText(context, conversation.lastMessagePreview)
                : hits.length == 1
                    ? _messagePreviewText(hits.first)
                    : context.trp('relatedMessages', {'count': '${hits.length}'});
        final colors = context.colors;
        // 分割线用最浅的柔和发丝线；选中项自身或下一项被选中时改用选中
        // 底色，让高亮把分割线一起覆盖（nextSelected 处理高亮的上边线）
        final isLast = index == filtered.length - 1;
        final nextSelected = !isLast &&
            _selectedConversationId == filtered[index + 1].id;
        final dividerColor = isLast
            ? null
            : (isSelected || nextSelected)
                ? colors.cellSelectedDesktop
                : colors.hairlineSoft;
        // 选中态是低饱和淡蓝底，文字不需要反白：统一正文/次要/第三级色
        final titleColor = colors.textPrimary;
        final subtitleColor = colors.textSecondary;
        final timeColor = colors.textTertiary;

        return GestureDetector(
          onSecondaryTap: () => _showConversationMenu(context, conversation, mutedSet),
          child: _ConversationCard(
            selected: isSelected,
            pinned: conversation.isPinned,
            flush: true,
            bottomDividerColor: dividerColor,
            child: InkWell(
            // 自定义行布局：名字/摘要与头像顶部对齐（ListTileTitleAlignment.top
            // 只影响 leading 位置，标题仍按 M3 规范定位，无法真正顶对齐），
            // 行高由内容决定，全局字体放大时自动增高不溢出
            onTap: () {
              if (hits != null && hits.isNotEmpty) {
                setState(() => _selectedConversationId = conversation.id);
                if (hits.length == 1) {
                  // 单条命中：直接进入会话并定位到该消息
                  _jumpToMessage(conversation.id, hits.first.id);
                  _clearConversationSearch();
                } else {
                  // 多条命中：弹窗列出所有命中消息，选哪条定位到哪条
                  _showSearchHitsDialog(displayName, hits);
                }
                return;
              }
              if (isSelected) return;
              setState(() => _selectedConversationId = conversation.id);
            },
            child: Padding(
              padding:
                  const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ConversationAvatar(
                    avatar: isGroup
                        ? GroupAvatar(
                            groupId: conversation.id.substring(6), size: 44)
                        : DeviceAvatar(
                            name: displayName,
                            deviceId: conversation.id,
                            radius: 22,
                            showOnlineDot: true,
                            showOfflineDot: false,
                            isOnline: peerOnline,
                          ),
                    unreadCount: conversation.unreadCount,
                    isMuted: isMuted,
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          displayName,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            color: titleColor,
                            // 未读消息时昵称加粗（视觉提示，无新增功能）
                            fontWeight: conversation.unreadCount > 0
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                        const SizedBox(height: 2),
                        MentionPreviewText(
                          subtitleText,
                          draft: draft,
                          style: TextStyle(
                            fontSize: 13,
                            color: isTyping ? colors.accent : subtitleColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _formatTime(conversation.updatedAt),
                        style: TextStyle(fontSize: 12, color: timeColor),
                      ),
                      // 行尾状态图标：发送状态（感叹号/时钟，悬停看说明）+ 静音；
                      // 未读角标在头像右上角
                      if (sendState != null || isMuted)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (sendState != null)
                                ConversationSendStateBadge(state: sendState),
                              if (sendState != null && isMuted)
                                const SizedBox(width: 4),
                              if (isMuted)
                                Icon(
                                  Icons.notifications_off_outlined,
                                  size: 14,
                                  color: colors.textTertiary,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          ),
        );
      },
    );
  }

  Widget _buildDevicesList() {
    final knownDevicesAsync = ref.watch(knownDevicesProvider);
    final onlineDevicesAsync = ref.watch(onlineDevicesProvider);
    final conversationsAsync = ref.watch(conversationsProvider);

    return Column(
      children: [
        _buildSearchHeader(
          hintText: context.tr('searchDevices'),
          // 新建分组入口：搜索框后面的 + 按钮
          trailing: _buildHeaderPlusButton(
            onTap: () => showNewDeviceGroupDialog(context),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: knownDevicesAsync.when(
            data: (knownDevices) => _buildDevicesListView(
              knownDevices,
              onlineDevicesAsync.valueOrNull ?? [],
              conversationsAsync.valueOrNull ?? [],
            ),
            loading: () => const SizedBox.shrink(),
            error: (err, stack) => Center(child: Text(context.trp('loadFailed', {'error': '$err'}))),
          ),
        ),
      ],
    );
  }

  Widget _buildDevicesListView(
    List<KnownDevice> knownDevices,
    List<OnlineDevice> onlineDevices,
    List<Conversation> conversations,
  ) {
    // 黑名单设备不显示（只能去黑名单列表找到）
    final blockedIds = ref.watch(blockedDevicesProvider).valueOrNull ?? {};
    knownDevices =
        knownDevices.where((d) => !blockedIds.contains(d.id)).toList();
    onlineDevices = onlineDevices
        .where((d) => !blockedIds.contains(d.deviceId))
        .toList();
    final onlineMap = {for (final d in onlineDevices) d.deviceId: d};
    final conversationMap = {for (final c in conversations) c.id: c};

    // 以已知设备为基础，补充当前在线设备（理论上已知设备已包含在线设备）
    final knownIds = knownDevices.map((d) => d.id).toSet();
    final allItems = <_DeviceListItem>[
      ...knownDevices.map((d) {
        final online = onlineMap[d.id];
        return _DeviceListItem(
          deviceId: d.id,
          // 本地备注优先于对方昵称
          displayName: d.effectiveName,
          isOnline: online != null,
          deviceName: online?.deviceName ?? d.deviceName,
          ip: online?.ip,
          port: online?.port,
          lastSeenAt: d.lastSeenAt,
          groupId: d.groupId,
        );
      }),
      ...onlineDevices
          .where((d) => !knownIds.contains(d.deviceId))
          .map((d) => _DeviceListItem(
                deviceId: d.deviceId,
                displayName: d.displayName,
                isOnline: true,
                deviceName: d.deviceName,
                ip: d.ip,
                port: d.port,
                lastSeenAt: d.lastSeenAt.millisecondsSinceEpoch,
              )),
    ];

    final filtered = allItems.where((item) {
      final keyword = _searchText.toLowerCase();
      return item.displayName.toLowerCase().contains(keyword) ||
          item.deviceId.toLowerCase().contains(keyword) ||
          (item.deviceName?.toLowerCase().contains(keyword) ?? false);
    }).toList();

    if (filtered.isEmpty) {
      return Center(child: Text(context.tr('noDevices')));
    }

    // 可折叠分区列表：未分组最上，命名分组按 sortOrder；搜索时打平
    final itemById = {for (final item in filtered) item.deviceId: item};
    final deviceGroups = ref.watch(deviceGroupsProvider).valueOrNull ?? [];
    final entries = [
      for (final item in filtered)
        DeviceListEntry(
          deviceId: item.deviceId,
          displayName: item.displayName,
          isOnline: item.isOnline,
          isPinned: conversationMap[item.deviceId]?.isPinned ?? false,
          lastSeenAt: item.lastSeenAt,
          groupId: item.groupId,
        ),
    ];

    return DeviceGroupedList(
      entries: entries,
      groups: deviceGroups,
      collapsedIds: _collapsedGroupIds,
      searching: _searchText.isNotEmpty,
      ungroupedSortOrder: ref.watch(ungroupedSortOrderProvider),
      // 选中态用于让分割线并入设备条目的高亮（与会话列表一致）
      selectedDeviceId: _selectedDeviceDetail?.deviceId,
      tileBuilder: (context, entry, {bottomDividerColor}) => _buildDeviceTile(
        context,
        itemById[entry.deviceId]!,
        bottomDividerColor: bottomDividerColor,
      ),
      onToggleCollapse: (groupId) => setState(() {
        if (!_collapsedGroupIds.remove(groupId)) {
          _collapsedGroupIds.add(groupId);
        }
      }),
      onRenameGroup: (groupId, name) =>
          ref.read(dbProvider).updateDeviceGroupName(groupId, name),
      onDeleteGroup: _confirmDeleteDeviceGroup,
      onSwapGroupOrder: _swapDeviceGroupOrder,
      onDropDevice: (deviceId, groupId) =>
          ref.read(dbProvider).setDeviceGroup(deviceId, groupId),
    );
  }

  /// 上移/下移：相邻分区交换顺序。
  /// 任一方为空字符串表示未分组（虚拟分区，顺序存在设置里），
  /// 与相邻命名分组互换排序值；双方都是命名分组则直接交换 DB sortOrder。
  Future<void> _swapDeviceGroupOrder(String a, String b) async {
    if (a.isNotEmpty && b.isNotEmpty) {
      await ref.read(dbProvider).swapGroupOrder(a, b);
      return;
    }
    final groupId = a.isEmpty ? b : a;
    final groups = ref.read(deviceGroupsProvider).valueOrNull ?? [];
    DeviceGroup? group;
    for (final g in groups) {
      if (g.groupId == groupId) {
        group = g;
        break;
      }
    }
    if (group == null) return;
    final oldUngroupedOrder = ref.read(ungroupedSortOrderProvider);
    await ref
        .read(ungroupedSortOrderProvider.notifier)
        .setOrder(group.sortOrder);
    await ref
        .read(dbProvider)
        .updateDeviceGroupSortOrder(groupId, oldUngroupedOrder);
  }

  /// 删除分组确认：成员回落未分组，不删设备
  Future<void> _confirmDeleteDeviceGroup(DeviceGroup group) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.tr('deleteGroup')),
        content: Text(context.trp('deleteGroupConfirm', {'name': group.name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.tr('delete'),
                style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await ref.read(dbProvider).deleteDeviceGroup(group.groupId);
    }
  }

  /// 设备 tile 右键菜单：置顶 / 移动到分组 / 删除（删除仅离线设备）
  void _showDeviceTileMenu(_DeviceListItem item, bool isPinned, Offset globalPosition) {
    final displayName =
        item.displayName.isNotEmpty ? item.displayName : context.tr('user');
    final overlay =
        Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
    final local = overlay != null ? overlay.globalToLocal(globalPosition) : globalPosition;

    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          local.dx, local.dy, local.dx, local.dy),
      items: [
        PopupMenuItem(
          value: 'pin',
          child: Text(isPinned ? context.tr('unpin') : context.tr('pin')),
        ),
        PopupMenuItem(
          value: 'moveToGroup',
          child: Text(context.tr('moveToGroup')),
        ),
        if (!item.isOnline)
          PopupMenuItem(
            value: 'delete',
            child: Text(context.tr('delete'),
                style: const TextStyle(color: Colors.red)),
          ),
      ],
    ).then((value) async {
      if (!mounted || value == null) return;
      switch (value) {
        case 'pin':
          await ref.read(chatServiceProvider).pinConversation(
                item.deviceId,
                !isPinned,
                displayName: displayName,
              );
          break;
        case 'moveToGroup':
          final selected = await showDeviceGroupPicker(
            context,
            currentGroupId: item.groupId,
          );
          if (selected == null) return;
          await ref
              .read(dbProvider)
              .setDeviceGroup(item.deviceId, selected.isEmpty ? null : selected);
          break;
        case 'delete':
          await _confirmDeleteDevice(context, item.deviceId, displayName);
          break;
      }
    });
  }

  Widget _buildDeviceTile(
    BuildContext context,
    _DeviceListItem item, {
    Color? bottomDividerColor,
  }) {
    final displayName = item.displayName.isNotEmpty ? item.displayName : context.tr('user');
    final colors = context.colors;
    final isSelected = _selectedDeviceDetail?.deviceId == item.deviceId;
    // 在线状态由头像右下角的状态点表达，条目文字不再随在线状态压灰；
    // 选中态是低饱和淡蓝底，文字保持正文/次要色
    final titleColor = colors.textPrimary;
    final subtitleColor = colors.textSecondary;

    final conversation = ref
        .watch(conversationsProvider)
        .valueOrNull
        ?.where((c) => c.id == item.deviceId)
        .firstOrNull;

    return GestureDetector(
      // 右键菜单：置顶 / 移动到分组 / 删除，跟随鼠标位置
      onSecondaryTapDown: (details) => _showDeviceTileMenu(
          item, conversation?.isPinned ?? false, details.globalPosition),
      child: _ConversationCard(
      selected: isSelected,
      pinned: false,
      flush: true,
      bottomDividerColor: bottomDividerColor,
      // 设备条目用 ListTile：16 内边距 + 40 头像 + 16 间距 = 72
      dividerInset: 72,
      child: ListTile(
      leading: DeviceAvatar(
        name: displayName,
        deviceId: item.deviceId,
        showOnlineDot: true,
        isOnline: item.isOnline,
      ),
      title: Text(
        displayName,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: titleColor),
      ),
      // 副标题显示设备名（旧版本对端广播不带设备名时回退在线状态）
      subtitle: Text(
        item.deviceName?.isNotEmpty == true
            ? item.deviceName!
            : (item.isOnline ? context.tr('online') : context.tr('offline')),
        style: TextStyle(color: subtitleColor),
      ),
      onTap: () {
        if (isSelected) return;
        _showDeviceDetailInPanel(
          deviceId: item.deviceId,
          displayName: displayName,
          isOnline: item.isOnline,
          ip: item.ip,
          port: item.port,
        );
      },
      ),
      ),
    );
  }

  Future<void> _confirmDeleteDevice(
    BuildContext context,
    String deviceId,
    String displayName,
  ) async {
    final name = displayName.isNotEmpty ? displayName : context.tr('user');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.tr('deleteDevice')),
        content: Text(context.trp('confirmDeleteDevice', {'name': name})),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.tr('cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.tr('delete'), style: const TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      final service = ref.read(chatServiceProvider);
      await service.deleteConversation(deviceId);
      await service.deleteKnownDevice(deviceId);
      setState(() {
        if (_selectedConversationId == deviceId) {
          _selectedConversationId = null;
        }
        if (_selectedDeviceDetail?.deviceId == deviceId) {
          _selectedDeviceDetail = null;
        }
      });
      if (context.mounted) {
        _showSnackBar(context, context.tr('deleted'), type: AppToastType.success);
      }
    }
  }

  void _showDeviceDetailInPanel({
    required String deviceId,
    required String displayName,
    required bool isOnline,
    String? ip,
    int? port,
  }) {
    setState(() {
      _selectedConversationId = null;
      _selectedDeviceDetail = _DeviceDetailInfo(
        deviceId: deviceId,
        displayName: displayName,
        isOnline: isOnline,
        ip: ip,
        port: port,
      );
    });
  }

  void _openChatFromDetail() {
    final detail = _selectedDeviceDetail;
    if (detail == null) return;
    setState(() {
      _selectedSidebarIndex = 0;
      _selectedDeviceDetail = null;
      _selectedConversationId = detail.deviceId;
    });
  }

  Widget _buildSettingsList() {
    final colors = context.colors;

    Widget buildItem(String id, IconData icon, String title) {
      final isSelected = _selectedSettingsItem == id;
      // 对齐 flutter-chat 现行设置菜单：40 高、圆角 4、图标 18、
      // 图标文字间距 10、文字 13；选中灰底 + 主题色图标 + 中等字重
      final selectedBg = Theme.of(context).brightness == Brightness.dark
          ? const Color(0x1AFFFFFF)
          : const Color(0xFFC8C7C6);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        child: _SettingsMenuCell(
          icon: icon,
          title: title,
          selected: isSelected,
          selectedBg: selectedBg,
          onTap: () => setState(() => _selectedSettingsItem = id),
        ),
      );
    }

    return Column(
      children: [
        Container(
          height: 60,
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            context.tr('settings'),
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: colors.textPrimary,
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              buildItem('profile', Icons.person_outline, context.tr('myProfile')),
              buildItem('blacklist', Icons.block, context.tr('blacklist')),
              buildItem('system', Icons.settings_outlined, context.tr('systemSettings')),
              buildItem('appearance', Icons.palette_outlined, context.tr('appearance')),
              buildItem('cache', Icons.cleaning_services, context.tr('clearCache')),
              buildItem('about', Icons.info_outline, context.tr('about')),
            ],
          ),
        ),
      ],
    );
  }

  /// 设置内容的分组卡片：小标题 + 说明 + 白色圆角卡片包裹内容
  ///（对齐竞品"分组卡片"样式，形成中栏与内容区的层次）
  Widget _settingsSection({
    required String title,
    String? description,
    required Widget child,
  }) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w500,
            color: colors.textSecondary,
          ),
        ),
        if (description != null) ...[
          const SizedBox(height: 4),
          // 描述里的链接渲染成超链接，点击用系统浏览器打开
          LinkifiedDescriptionText(
            description,
            style: TextStyle(fontSize: 12, color: colors.textTertiary),
          ),
        ],
        const SizedBox(height: 8),
        // 背景色由 SettingsCard 内部的 Material 承载：
        // 直接给 Container 设背景色会让其中的 ListTile 触发
        // "ListTile background color or ink splashes may be invisible" 断言
        SettingsCard(child: child),
      ],
    );
  }

  Widget _buildSettingsContent(String item) {
    return Container(
      color: context.colors.chatBgDesktop,
      padding: const EdgeInsets.all(24),
      child: switch (item) {
        'profile' => _buildProfileSetting(),
        'blacklist' => _buildBlacklistSetting(),
        'system' => _buildSystemSetting(),
        'appearance' => _buildAppearanceSetting(),
        'cache' => _buildCacheSetting(),
        'about' => _buildAboutSetting(),
        _ => Center(child: Text(context.tr('unknownSetting'))),
      },
    );
  }

  /// 我的资料：昵称 + 头像（原"修改昵称"/"设置头像"合并）
  Widget _buildProfileSetting() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildAvatarSetting(),
          const SizedBox(height: 24),
          _buildNameSetting(),
        ],
      ),
    );
  }

  /// 头像设置：预览当前头像，选择图片后压缩为 256px 方形并同步版本号
  Widget _buildAvatarSetting() {
    final service = ref.read(chatServiceProvider);
    final info = service.myDeviceInfo;
    final displayName = info.displayName.isNotEmpty ? info.displayName : context.tr('user');

    return _settingsSection(
      title: context.tr('setAvatar'),
      description: context.tr('avatarSettingDesc'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DeviceAvatar(
            name: displayName,
            deviceId: info.deviceId,
            radius: 40,
            fontSize: 32,
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              FilledButton(
                onPressed: _pickMyAvatar,
                child: Text(context.tr('pickImage')),
              ),
              const SizedBox(width: 12),
              OutlinedButton(
                onPressed: _clearMyAvatar,
                child: Text(context.tr('clearAvatar')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _pickMyAvatar() async {
    final mediaService = MediaService();
    final path = await mediaService.pickImageFromGallery();
    if (path == null) return;
    final compressed = await mediaService.compressAvatar(path);
    if (!mounted) return;
    if (compressed == null) {
      _showSnackBar(context, context.tr('imageProcessFailed'), type: AppToastType.error);
      return;
    }
    await ref.read(chatServiceProvider).setMyAvatar(compressed);
    if (mounted) _showSnackBar(context, context.tr('avatarUpdated'), type: AppToastType.success);
  }

  Future<void> _clearMyAvatar() async {
    await ref.read(chatServiceProvider).clearMyAvatar();
    if (mounted) _showSnackBar(context, context.tr('avatarCleared'), type: AppToastType.success);
  }

  /// 黑名单设置：被屏蔽设备列表，可移出黑名单（解除屏蔽）
  Widget _buildBlacklistSetting() {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.tr('blacklist'),
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 4),
        Text(
          context.tr('blacklistDesc'),
          style: TextStyle(fontSize: 12, color: colors.textTertiary),
        ),
        const SizedBox(height: 8),
        const Expanded(child: BlockedDevicesView()),
      ],
    );
  }

  Widget _buildNameSetting() {
    final service = ref.read(chatServiceProvider);

    return StatefulBuilder(
      builder: (context, setLocalState) {
        var name = service.myDeviceInfo.displayName;

        return _settingsSection(
          title: context.tr('editNickname'),
          description: context.tr('nicknameDesc'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextFormField(
                initialValue: name,
                decoration: InputDecoration(
                  labelText: context.tr('displayName'),
                  hint: appHint(context, context.tr('inputDisplayName')),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (value) => name = value,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () {
                  final trimmed = name.trim();
                  if (trimmed.isNotEmpty) {
                    service.setDisplayName(trimmed);
                    _showSnackBar(context, context.tr('nicknameSaved'), type: AppToastType.success);
                  }
                },
                child: Text(context.tr('save')),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 系统设置：启动与窗口 + 网络端口 + 文件传输
  Widget _buildSystemSetting() {
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildAutostartSetting(),
          const SizedBox(height: 24),
          _buildPortSetting(),
          const SizedBox(height: 24),
          _buildFileTransferSetting(),
          const SizedBox(height: 24),
          _buildVoiceServiceSetting(),
          const SizedBox(height: 24),
          _buildTurnServerSetting(),
        ],
      ),
    );
  }

  /// 音视频通话的 TURN/STUN 服务器（可配置多个，跨网络通话需要）
  Widget _buildTurnServerSetting() {
    return _settingsSection(
      title: context.tr('turnServers'),
      description: context.tr('turnServersDesc'),
      child: const TurnServerEditor(),
    );
  }

  /// 语音转文字：wf-voice 语音识别服务地址（空 = 未配置，转文字功能不可用）
  Widget _buildVoiceServiceSetting() {
    final settings = ref.read(chatServiceProvider).settingsService;
    return FutureBuilder<String?>(
      future: settings.getVoiceServerUrl(),
      builder: (context, snapshot) {
        // 未配置时 future 结果是 null，hasData 恒为 false（null 不算 data），
        // 必须用 connectionState 判断加载完成，否则界面一直转圈
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        var urlText = snapshot.data ?? '';
        return StatefulBuilder(
          builder: (context, setLocalState) {
            return _settingsSection(
              title: context.tr('voiceService'),
              description: context.tr('voiceServiceUrlDesc'),
              child: Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      initialValue: urlText,
                      style: const TextStyle(fontSize: 14),
                      decoration: InputDecoration(
                        labelText: context.tr('voiceServiceUrl'),
                        labelStyle: const TextStyle(fontSize: 14),
                        hint: appHint(
                          context,
                          context.tr('voiceServiceUrlHint'),
                          fontSize: 14,
                        ),
                        border: const OutlineInputBorder(),
                      ),
                      keyboardType: TextInputType.url,
                      onChanged: (value) => urlText = value,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () async {
                      final value = urlText.trim();
                      await settings.setVoiceServerUrl(
                          value.isEmpty ? null : value);
                      if (mounted) setState(() {});
                    },
                    child: Text(context.tr('save')),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// 文件传输：接收文件保存位置（仅桌面端可配，不迁移存量）+ 自动接收开关
  Widget _buildFileTransferSetting() {
    final settings = ref.read(chatServiceProvider).settingsService;
    return _settingsSection(
      title: context.tr('fileTransfer'),
      description: context.tr('fileSaveLocationDesc'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FutureBuilder<String?>(
            future: settings.getFileSaveRoot(),
            builder: (context, snapshot) {
              final root = snapshot.data;
              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('fileSaveLocation'),
                    style: const TextStyle(fontSize: 14)),
                subtitle: Text(
                  root ?? context.tr('defaultPath'),
                  style: const TextStyle(fontSize: 13),
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OutlinedButton(
                      onPressed: () async {
                        final path =
                            await FilePicker.platform.getDirectoryPath();
                        if (path != null) {
                          await settings.setFileSaveRoot(path);
                          if (mounted) setState(() {});
                        }
                      },
                      child: Text(context.tr('chooseDirectory')),
                    ),
                    if (root != null) ...[
                      const SizedBox(width: 8),
                      TextButton(
                        onPressed: () async {
                          await settings.setFileSaveRoot(null);
                          if (mounted) setState(() {});
                        },
                        child: Text(context.tr('resetDefault')),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const Divider(height: 1),
          FutureBuilder<bool>(
            future: settings.getAutoAcceptFiles(),
            builder: (context, snapshot) {
              final autoAccept = snapshot.data ?? true;
              Future<void> toggle(bool value) async {
                await settings.setAutoAcceptFiles(value);
                if (mounted) setState(() {});
              }

              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('autoAcceptFiles'),
                    style: const TextStyle(fontSize: 14)),
                subtitle: Text(context.tr('autoAcceptFilesDesc'),
                    style: const TextStyle(fontSize: 13)),
                trailing: SmallSwitch(value: autoAccept, onChanged: toggle),
                onTap: () => toggle(!autoAccept),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildPortSetting() {
    final service = ref.read(chatServiceProvider);

    return FutureBuilder(
      future: Future.wait([service.getUdpPort(), service.getTcpPort()]),
      builder: (context, snapshot) {
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }

        final udpPort = snapshot.data![0];
        final tcpPort = snapshot.data![1];

        return StatefulBuilder(
          builder: (context, setLocalState) {
            var udpText = udpPort.toString();
            var tcpText = tcpPort == 0 ? '' : tcpPort.toString();

            return _settingsSection(
              title: context.tr('networkPorts'),
              description: context.tr('portDesc'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextFormField(
                    initialValue: udpText,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                      labelText: context.tr('udpPort'),
                      labelStyle: const TextStyle(fontSize: 14),
                      hint: appHint(
                        context,
                        context.tr('defaultUdpPort'),
                        fontSize: 14,
                      ),
                      border: const OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.number,
                    onChanged: (value) => udpText = value,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    initialValue: tcpText,
                    style: const TextStyle(fontSize: 14),
                    decoration: InputDecoration(
                      labelText: context.tr('tcpPort'),
                      labelStyle: const TextStyle(fontSize: 14),
                      hint: appHint(
                        context,
                        context.tr('tcpPortHint'),
                        fontSize: 14,
                      ),
                      border: const OutlineInputBorder(),
                    ),
                    keyboardType: TextInputType.number,
                    onChanged: (value) => tcpText = value,
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: () async {
                      final newUdpPort = int.tryParse(udpText.trim());
                      if (newUdpPort == null || newUdpPort < 1024 || newUdpPort > 65535) {
                        _showSnackBar(context, context.tr('udpPortInvalid'), type: AppToastType.error);
                        return;
                      }

                      final newTcpPort = tcpText.trim().isEmpty
                          ? 0
                          : int.tryParse(tcpText.trim());
                      if (newTcpPort == null ||
                          newTcpPort < 0 ||
                          newTcpPort > 65535 ||
                          (newTcpPort != 0 && newTcpPort < 1024)) {
                        _showSnackBar(context, context.tr('tcpPortInvalid'), type: AppToastType.error);
                        return;
                      }

                      await service.setUdpPort(newUdpPort);
                      await service.setTcpPort(newTcpPort);
                      await service.restart();

                      if (context.mounted) {
                        _showSnackBar(context, context.tr('portSavedRestarted'), type: AppToastType.success);
                      }
                    },
                    child: Text(context.tr('saveAndRestart')),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  /// 外观与主题：界面语言 / 主题 / 字体大小（替换原独立"主题模式"页）
  Widget _buildAppearanceSetting() {
    final colors = context.colors;
    final localeMode = ref.watch(localeProvider);
    final fontScale = ref.watch(fontScaleProvider);
    final themeMode = ref.watch(themeModeProvider).valueOrNull ?? ThemeMode.system;

    final localeLabel = localeMode == 'follow_system'
        ? context.tr('followSystem')
        : languageNativeName(localeMode);
    final themeLabel = switch (themeMode) {
      ThemeMode.light => context.tr('light'),
      ThemeMode.dark => context.tr('dark'),
      _ => context.tr('followSystem'),
    };
    final currentIndex = SettingsService.fontScaleFactors
        .indexOf(fontScale)
        .clamp(0, SettingsService.fontScaleFactors.length - 1);

    Widget buildRow(String title, String value, VoidCallback onTap) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: const TextStyle(fontSize: 14)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value, style: TextStyle(fontSize: 13, color: colors.textSecondary)),
            Icon(Icons.chevron_right, size: 18, color: colors.textTertiary),
          ],
        ),
        onTap: onTap,
      );
    }

    return _settingsSection(
      title: context.tr('appearance'),
      description: context.tr('appearanceDesc'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          buildRow(context.tr('language'), localeLabel, _showLanguageDialog),
          const Divider(height: 1),
          buildRow(context.tr('theme'), themeLabel, _showThemeDialog),
          const Divider(height: 1),
          const SizedBox(height: 12),
          Text(context.tr('fontSize'), style: const TextStyle(fontSize: 14)),
          const SizedBox(height: 8),
          Text(context.tr('fontPreview'), style: const TextStyle(fontSize: 16)),
          Text(
            context.trp('fontScaleHint', {'percent': '${(fontScale * 100).round()}'}),
            style: TextStyle(fontSize: 13, color: colors.textSecondary),
          ),
          Slider(
            value: currentIndex.toDouble(),
            min: 0,
            max: SettingsService.fontScaleFactors.length - 1,
            divisions: SettingsService.fontScaleFactors.length - 1,
            label: '${(fontScale * 100).round()}%',
            onChanged: (v) =>
                ref.read(fontScaleProvider.notifier).setIndex(v.round()),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final f in SettingsService.fontScaleFactors)
                Text(
                  '${(f * 100).round()}%',
                  style: TextStyle(fontSize: 10, color: colors.textTertiary),
                ),
            ],
          ),
        ],
      ),
    );
  }

  /// 界面语言选择（跟随系统 + kAppLanguages 全列表，语言名用各自母语展示）
  void _showLanguageDialog() {
    final current = ref.read(localeProvider);
    showDialog(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.tr('language')),
        children: [
          ListTile(
            title: Text(context.tr('followSystem')),
            trailing: current == 'follow_system' ? const Icon(Icons.check) : null,
            onTap: () {
              ref.read(localeProvider.notifier).setMode('follow_system');
              Navigator.pop(dialogContext);
            },
          ),
          for (final lang in kAppLanguages)
            ListTile(
              title: Text(lang.nativeName),
              trailing: current == lang.tag ? const Icon(Icons.check) : null,
              onTap: () {
                ref.read(localeProvider.notifier).setMode(lang.tag);
                Navigator.pop(dialogContext);
              },
            ),
        ],
      ),
    );
  }

  /// 主题三选一（跟随系统 / 浅色 / 深色）
  void _showThemeDialog() {
    final current = ref.read(themeModeProvider).valueOrNull ?? ThemeMode.system;
    final service = ref.read(chatServiceProvider).settingsService;
    showDialog(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.tr('theme')),
        children: [
          for (final (mode, icon, label) in [
            (ThemeMode.system, Icons.brightness_auto, context.tr('followSystem')),
            (ThemeMode.light, Icons.brightness_7, context.tr('light')),
            (ThemeMode.dark, Icons.brightness_2, context.tr('dark')),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              trailing: current == mode ? const Icon(Icons.check) : null,
              onTap: () async {
                Navigator.pop(dialogContext);
                await service.setThemeMode(mode);
                ref.invalidate(themeModeProvider);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildCacheSetting() {
    final cacheService = ref.read(cacheServiceProvider);

    return FutureBuilder<int>(
      future: cacheService.getCacheSize(),
      builder: (context, snapshot) {
        final size = snapshot.data ?? 0;
        final isWaiting = snapshot.connectionState == ConnectionState.waiting;

        return _settingsSection(
          title: context.tr('clearCache'),
          description: context.tr('clearCacheDesc'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                isWaiting
                    ? context.tr('computingCache')
                    : context.trp('currentCacheSize', {'size': CacheService.formatSize(size)}),
                style: const TextStyle(fontSize: 15),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: isWaiting
                    ? null
                    : () async {
                        final freed = await cacheService.clearCache();
                        if (context.mounted) {
                          _showSnackBar(
                            context,
                            context.trp('cacheCleared', {'size': CacheService.formatSize(freed)}),
                            type: AppToastType.success,
                          );
                          setState(() {});
                        }
                      },
                child: Text(context.tr('clearCache')),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 启动与窗口：开机自启动（macOS 登录项 / Windows 注册表 / Linux autostart）
  /// + 关闭窗口行为（托盘常驻 / 直接退出）
  Widget _buildAutostartSetting() {
    return _settingsSection(
      title: context.tr('startupAndWindow'),
      description: context.tr('autostartDesc'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FutureBuilder<bool>(
            future: launchAtStartup.isEnabled(),
            builder: (context, snapshot) {
              final enabled = snapshot.data ?? false;
              Future<void> toggle(bool value) async {
                final messenger = ScaffoldMessenger.of(context);
                final strings = S.of(context);
                try {
                  if (value) {
                    await launchAtStartup.enable();
                  } else {
                    await launchAtStartup.disable();
                  }
                  if (mounted) setState(() {});
                } catch (e) {
                  showAppSnackBarWithMessenger(
                    messenger,
                    strings.tp('autostartFailed', {'error': '$e'}),
                    type: AppToastType.error,
                  );
                }
              }

              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('launchAtLogin'),
                    style: const TextStyle(fontSize: 14)),
                trailing: SmallSwitch(value: enabled, onChanged: toggle),
                onTap: () => toggle(!enabled),
              );
            },
          ),
          const Divider(height: 1),
          FutureBuilder<bool>(
            future: ref.read(chatServiceProvider).settingsService.getCloseToTray(),
            builder: (context, snapshot) {
              final closeToTray = snapshot.data ?? true;
              Future<void> toggle(bool value) async {
                await ref
                    .read(chatServiceProvider)
                    .settingsService
                    .setCloseToTray(value);
                await TrayService.instance.applyCloseBehavior();
                if (mounted) setState(() {});
              }

              return ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('closeToTray'),
                    style: const TextStyle(fontSize: 14)),
                subtitle: Text(context.tr('closeToTrayDesc'),
                    style: const TextStyle(fontSize: 13)),
                trailing: SmallSwitch(value: closeToTray, onChanged: toggle),
                onTap: () => toggle(!closeToTray),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildAboutSetting() {
    return FutureBuilder(
      future: PackageInfo.fromPlatform(),
      builder: (context, packageSnapshot) {
        final packageInfo = packageSnapshot.data;

        return _settingsSection(
          title: context.tr('aboutApp'),
          child: packageInfo == null
              ? const Center(child: CircularProgressIndicator())
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildAboutRow(context.tr('appName'), packageInfo.appName),
                    _buildAboutRow(context.tr('version'), packageInfo.version),
                    _buildAboutRow(context.tr('packageName'), packageInfo.packageName),
                    const SizedBox(height: 8),
                    _buildAboutRow(context.tr('contactAuthor'), context.tr('contactAuthorValue')),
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
                    const Divider(height: 24),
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
    );
  }

  Widget _buildAboutRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }

  /// 右侧聊天区 / 设备详情区 / 设置内容区。
  /// 由外层 Positioned.fill 约束尺寸，这里返回普通子树，不要再包 Expanded。
  Widget _buildChatPanel() {
    final detail = _selectedDeviceDetail;
    if (detail != null) {
      final conversationAsync = ref.watch(conversationProvider(detail.deviceId));
      final blockedAsync = ref.watch(blockedDevicesProvider);
      final isPinned = conversationAsync.valueOrNull?.isPinned ?? false;
      final isBlocked = blockedAsync.valueOrNull?.contains(detail.deviceId) ?? false;
      final service = ref.read(chatServiceProvider);

      return DeviceDetailView(
        deviceId: detail.deviceId,
        displayName: detail.displayName.isNotEmpty ? detail.displayName : context.tr('user'),
        isOnline: detail.isOnline,
        isPinned: isPinned,
        isBlocked: isBlocked,
        ip: detail.ip,
        port: detail.port,
        onSendMessage: _openChatFromDetail,
        onTogglePin: () async {
          await service.pinConversation(
            detail.deviceId,
            !isPinned,
            displayName: detail.displayName,
          );
          if (mounted) setState(() {});
        },
        onToggleBlock: () async {
          await service.setDeviceBlocked(detail.deviceId, !isBlocked);
          if (mounted) setState(() {});
        },
        onDelete: detail.isOnline
            ? null
            : () => _confirmDeleteDevice(
                  context,
                  detail.deviceId,
                  detail.displayName,
                ),
      );
    }

    if (_selectedSidebarIndex == 2) {
      return _selectedSettingsItem == null
          ? _buildEmptyPanel(
              context.tr('selectSettingHint'),
              subtitle: context.tr('selectSettingSubtitle'),
            )
          : _buildSettingsContent(_selectedSettingsItem!);
    }

    if (_selectedConversationId == null) {
      return _buildEmptyPanel(_emptyPanelMessage);
    }

    // 聊天区 + 可展开的会话设置侧栏（微信 PC 形态）；单聊/群聊都支持拖拽发送
    final conversationId = _selectedConversationId!;
    final chatBody = conversationId.startsWith('group:')
        ? DropTarget(
            onDragDone: (details) => _onFilesDropped(details.files),
            child: _buildGroupChatArea(conversationId.substring(6)),
          )
        : DropTarget(
            onDragDone: (details) => _onFilesDropped(details.files),
            child: Column(
              children: [
                _buildChatHeader(conversationId),
                const Divider(height: 1),
                Expanded(
                  // key 必须带会话 id：切换会话时重建 State，
                  // 重新执行清未读/标记当前会话/滚动到底部的初始化逻辑
                  child: ChatPanel(
                    key: ValueKey(conversationId),
                    conversationId: conversationId,
                    onAvatarTap: (deviceId, _, position) =>
                        _showUserProfileCard(deviceId,
                            showActions: false, position: position),
                  ),
                ),
              ],
            ),
          );

    // 聊天区 + 会话设置面板：面板悬浮在聊天区之上（右侧贴边），不挤占会话空间
    return Stack(
      children: [
        Positioned.fill(child: chatBody),
        if (_settingsPanelConversationId == conversationId) ...[
          // 透明遮罩：点击面板外任意位置关闭面板（不透明背景也能命中）
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () =>
                  setState(() => _settingsPanelConversationId = null),
            ),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            child: Material(
              elevation: 8,
              child: ConversationSettingsPanel(
                key: ValueKey('settings-$conversationId'),
                conversationId: conversationId,
                onClose: () =>
                    setState(() => _settingsPanelConversationId = null),
                onDeleted: () => setState(() {
                  _settingsPanelConversationId = null;
                  _selectedConversationId = null;
                }),
                // 从单聊设置发起建群/单聊：关面板并跳到目标会话
                onOpenConversation: (id) => setState(() {
                  _settingsPanelConversationId = null;
                  _selectedConversationId = id;
                }),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 右栏群聊区：群头部（群名 + N 人 + 群管理入口）+ GroupChatPanel
  Widget _buildGroupChatArea(String groupId) {
    final conversationAsync =
        ref.watch(conversationProvider(groupConversationId(groupId)));
    return Column(
      children: [
        _buildGroupChatHeader(groupId, conversationAsync.valueOrNull),
        const Divider(height: 1),
        Expanded(
          // key 带群 id：切换群时重建 State，重新执行清未读/落底初始化
          child: GroupChatPanel(
            key: ValueKey(groupId),
            groupId: groupId,
            onAvatarTap: (deviceId, _, position) =>
                _showUserProfileCard(deviceId,
                    showActions: true, position: position),
          ),
        ),
      ],
    );
  }

  Widget _buildGroupChatHeader(String groupId, Conversation? conversation) {
    final group = ref.watch(groupProvider(groupId)).valueOrNull;
    final members = ref.watch(groupMembersProvider(groupId)).valueOrNull ?? [];
    final onlineIds = ref
            .watch(onlineDevicesProvider)
            .valueOrNull
            ?.map((d) => d.deviceId)
            .toSet() ??
        {};
    final myDeviceId = ref.watch(myDeviceInfoProvider).valueOrNull?.deviceId;
    // 在线人数：本机始终算在线，其余成员按在线设备表匹配
    final onlineCount = members
        .where((m) => m.deviceId == myDeviceId || onlineIds.contains(m.deviceId))
        .length;
    // 标题格式与移动端一致：群名称(在线人数/总人数)
    final title = '${group?.name ?? context.tr('group')}($onlineCount/${members.length})';

    return Container(
      height: 60,
      color: context.colors.chatBgDesktop,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          // Expanded（强性）吃掉全部剩余空间，⋯ 按钮才能贴右缘；
          // 不能用 Flexible + Spacer：松散 Flexible 占一份却不占满，
          // Spacer 只能分到一半剩余空间，按钮会停在 3/4 处
          Expanded(
            child: Text(
              title,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ),
          // 会话设置侧栏开关：群成员/置顶/免打扰/清空/导出/删除等
          IconButton(
            icon: Icon(Icons.more_horiz, color: context.colors.iconSecondary),
            tooltip: context.tr('conversationSettings'),
            onPressed: () => _toggleChatSettings(groupConversationId(groupId)),
          ),
        ],
      ),
    );
  }

  /// 打开/关闭右侧会话设置侧栏（依附当前会话，切换会话自动收起）
  void _toggleChatSettings(String conversationId) {
    setState(() {
      _settingsPanelConversationId =
          _settingsPanelConversationId == conversationId
              ? null
              : conversationId;
    });
  }

  /// 消息头像点击：在点击位置附近弹出用户资料卡（仿微信 PC）。
  /// 群聊场景（[showActions]）带 发送消息/音频通话/视频通话 操作
  void _showUserProfileCard(
    String deviceId, {
    required bool showActions,
    required Offset position,
  }) {
    showUserProfileCard(
      context,
      deviceId: deviceId,
      position: position,
      showActions: showActions,
      onSendMessage: (id) => setState(() {
        _selectedSidebarIndex = 0;
        _selectedDeviceDetail = null;
        _selectedSettingsItem = null;
        _selectedConversationId = id;
      }),
    );
  }

  /// 发起群聊：建群成功后选中该群会话
  void _showCreateGroupDialog() {
    showCreateGroupDialog(
      context,
      onCreated: (group) {
        setState(() {
          _selectedSidebarIndex = 0;
          _selectedDeviceDetail = null;
          _selectedSettingsItem = null;
          _selectedConversationId = groupConversationId(group.groupId);
        });
      },
      // 只选 1 人：不建群，打开该用户的单聊会话
      onOpenSingleChat: (deviceId) {
        setState(() {
          _selectedSidebarIndex = 0;
          _selectedDeviceDetail = null;
          _selectedSettingsItem = null;
          _selectedConversationId = deviceId;
        });
      },
    );
  }

  String get _emptyPanelMessage {
    return switch (_selectedSidebarIndex) {
      0 => context.tr('chooseAChat'),
      1 => context.tr('chooseADevice'),
      2 => context.tr('selectSettingHint'),
      _ => context.tr('selectOne'),
    };
  }

  /// 拖拽发送：文件直接发；目录打成一个 zip，作为一条文件夹消息发送。
  /// 单聊走 ChatService，群聊走 GroupService（沿用 45MB 上限，超限提示）。
  Future<void> _onFilesDropped(List<XFile> files) async {
    final conversationId = _selectedConversationId;
    if (conversationId == null || files.isEmpty) return;

    for (final xfile in files) {
      final path = xfile.path;
      try {
        if (await FileSystemEntity.isDirectory(path)) {
          await _sendFolderToConversation(conversationId, path);
        } else if (await FileSystemEntity.isFile(path)) {
          await _sendFileToConversation(conversationId, path);
        }
      } catch (e) {
        // 单个拖入项失败不影响其余项
        if (mounted) {
          _showSnackBar(context, context.trp('sendFailed', {'error': '$e'}), type: AppToastType.error);
        }
      }
    }
  }

  /// 拖入目录：仅单聊支持发送文件夹（一条消息 + 逐文件流式）。
  /// 群聊协议不支持文件夹消息，拖入时给出提示。
  Future<void> _sendFolderToConversation(
    String conversationId,
    String dirPath,
  ) async {
    if (conversationId.startsWith('group:')) {
      _showSnackBar(
        context,
        context.tr('folderNotSupportedInGroup'),
        type: AppToastType.error,
      );
      return;
    }
    await ref.read(chatServiceProvider).sendFolderMessage(
          conversationId,
          dirPath,
          p.basename(dirPath),
        );
  }

  /// 按会话类型发送单个文件：单聊无大小限制；群聊沿用 45MB 上限
  Future<void> _sendFileToConversation(
    String conversationId,
    String path,
  ) async {
    final name = p.basename(path);
    final size = await File(path).length();
    if (conversationId.startsWith('group:')) {
      if (size > _maxGroupFileSize) {
        if (mounted) {
          _showSnackBar(
            context,
            context.trp('folderSkippedLarge', {'name': name}),
            type: AppToastType.error,
          );
        }
        return;
      }
      await ref
          .read(groupServiceProvider)
          .sendGroupFile(conversationId.substring(6), path, name, size);
      return;
    }
    await ref
        .read(chatServiceProvider)
        .sendFileMessage(conversationId, path, name, size);
  }

  Widget _buildEmptyPanel(String message, {String? subtitle}) {
    return Container(
      color: context.colors.chatBgDesktop,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.touch_app_outlined, size: 64, color: Colors.grey),
            const SizedBox(height: 16),
            Text(
              message,
              style: const TextStyle(fontSize: 16, color: Colors.grey),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 8),
              Text(
                subtitle,
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildChatHeader(String conversationId) {
    final conversationAsync = ref.watch(conversationProvider(conversationId));
    final devicesAsync = ref.watch(onlineDevicesProvider);
    final isTyping = ref.watch(typingProvider(conversationId));

    final isOnline = devicesAsync.when(
      data: (devices) => devices.any((d) => d.deviceId == conversationId),
      loading: () => false,
      error: (_, __) => false,
    );

    final title = conversationAsync.when(
      data: (c) {
        if (c?.displayName?.isNotEmpty == true) return c!.displayName!;
        return devicesAsync.when(
          data: (devices) {
            final device = devices.firstWhere(
              (d) => d.deviceId == conversationId,
              orElse: () => OnlineDevice(
                deviceId: conversationId,
                displayName: context.tr('user'),
                ip: '',
                port: 0,
                lastSeenAt: DateTime.now(),
              ),
            );
            return device.displayName.isNotEmpty ? device.displayName : context.tr('user');
          },
          loading: () => context.tr('user'),
          error: (_, __) => context.tr('user'),
        );
      },
      loading: () => context.tr('loading'),
      error: (_, __) => context.tr('user'),
    );

    return Container(
      height: 60,
      color: context.colors.chatBgDesktop,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(width: 8),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: isOnline ? Colors.green : Colors.grey,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            isTyping ? context.tr('typing') : (isOnline ? context.tr('online') : context.tr('offline')),
            style: TextStyle(
              fontSize: 12,
              color: isTyping
                  ? context.colors.accent
                  : (isOnline ? Colors.green : Colors.grey),
            ),
          ),
          const Spacer(),
          // 音视频通话入口，仅对方在线时可用
          if (isOnline) ...[
            IconButton(
              icon: Icon(Icons.call_outlined, color: context.colors.iconSecondary),
              tooltip: context.tr('voiceCall'),
              onPressed: () => _startCall(conversationId, true),
            ),
            IconButton(
              icon: Icon(Icons.videocam_outlined, color: context.colors.iconSecondary),
              tooltip: context.tr('videoCall'),
              onPressed: () => _startCall(conversationId, false),
            ),
          ],
          // 会话设置侧栏开关：置顶/免打扰/清空/导出/删除等
          IconButton(
            icon: Icon(Icons.more_horiz, color: context.colors.iconSecondary),
            tooltip: context.tr('conversationSettings'),
            onPressed: () => _toggleChatSettings(conversationId),
          ),
        ],
      ),
    );
  }

  Future<void> _startCall(String conversationId, bool audioOnly) async {
    final error = await startCallEverywhere(
      ref,
      conversationId,
      audioOnly: audioOnly,
    );
    if (error != null && mounted) {
      _showSnackBar(context, error, type: AppToastType.error);
    }
  }

  void _showSnackBar(
    BuildContext context,
    String message, {
    AppToastType type = AppToastType.info,
  }) {
    showAppSnackBar(context, message, type: type);
  }

  /// 请求 ChatPanel 定位到会话中的某条消息（滚动 + 高亮）。
  void _jumpToMessage(String conversationId, String messageId) {
    ref.read(messageJumpProvider.notifier).state =
        MessageJump(conversationId, messageId, _jumpNonce++);
  }

  /// 清空会话搜索：搜索框文本、关键字与命中分组一并复位。
  /// 选中搜索结果后调用，让会话列表恢复完整列表。
  void _clearConversationSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _searchText = '';
      _searchHits = {};
    });
  }

  /// 多条命中时弹出该会话的命中消息列表，点击某条后定位到该消息。
  void _showSearchHitsDialog(String displayName, List<Message> hits) {
    showDialog(
      context: context,
      builder: (context) => SearchHitsDialog(
        conversationName: displayName,
        keyword: _searchText,
        messages: hits,
        onMessageTap: (message) {
          _jumpToMessage(message.conversationId, message.id);
          _clearConversationSearch();
        },
      ),
    );
  }

  /// 命中消息的单行摘要（与消息搜索页口径一致）
  String _messagePreviewText(Message message) {
    return switch (message.type) {
      'image' => '${context.tr('labelImage')} ${message.fileName ?? ''}',
      'audio' => '${context.tr('labelAudio')} ${message.fileName ?? ''}',
      'file' => '${context.tr('labelFile')} ${message.fileName ?? ''}',
      _ => message.content ?? '',
    };
  }

  /// 会话操作菜单项：置顶/免打扰/清空消息/删除会话。
  /// 会话列表右键菜单与聊天页右上角设置菜单共用（实现在 conversation_menu.dart）。
  List<PopupMenuEntry<String>> _conversationMenuItems(
    Conversation conversation,
    Set<String> mutedSet,
  ) {
    return buildConversationMenuItems(
      context,
      ref,
      conversation,
      mutedSet,
      onDeleted: () {
        if (_selectedConversationId == conversation.id) {
          setState(() => _selectedConversationId = null);
        }
      },
    );
  }

  void _showConversationMenu(
    BuildContext context,
    Conversation conversation,
    Set<String> mutedSet,
  ) {
    final RenderBox? renderBox = context.findRenderObject() as RenderBox?;
    final overlay = Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
    final position = renderBox != null && overlay != null
        ? renderBox.localToGlobal(Offset.zero, ancestor: overlay)
        : Offset.zero;

    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(position.dx, position.dy, position.dx + (renderBox?.size.width ?? 0.0), position.dy),
      items: _conversationMenuItems(conversation, mutedSet),
    );
  }

  /// 会话时间格式：今天 HH:mm、昨天、今年 M/d、更早 yyyy/M/d
  String _formatTime(int? millis) {
    if (millis == null) return '';
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(date.year, date.month, date.day);
    if (day == today) return DateFormat('HH:mm').format(date);
    if (day == today.subtract(const Duration(days: 1))) {
      return context.tr('yesterday');
    }
    if (date.year == now.year) return DateFormat('M/d').format(date);
    return DateFormat('yyyy/M/d').format(date);
  }
}

class _SidebarTabButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;

  /// 未读角标数，0 或 null 不显示
  final int? badgeCount;

  const _SidebarTabButton({
    required this.icon,
    required this.tooltip,
    required this.selected,
    required this.onTap,
    this.badgeCount,
  });

  @override
  State<_SidebarTabButton> createState() => _SidebarTabButtonState();
}

class _SidebarTabButtonState extends State<_SidebarTabButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // 未选中态不做半透明：细描边图标叠 alpha 在非 Retina 屏上会发灰发虚
    final iconColor = widget.selected
        ? colors.accent
        : _hovered
            ? colors.iconPrimary
            : colors.iconSecondary;
    final badgeCount = widget.badgeCount ?? 0;

    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              // 选中态左侧竖条高亮（悬浮在按钮左缘，不影响布局）
              if (widget.selected)
                Positioned(
                  left: -7,
                  child: Container(
                    width: 3,
                    height: 18,
                    decoration: BoxDecoration(
                      color: colors.accent,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Container(
                width: 38,
                height: 38,
                margin: const EdgeInsets.symmetric(vertical: 4),
                decoration: BoxDecoration(
                  color: _hovered ? colors.sidebarHoverBg : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                ),
                // 用 Stack 叠加角标而不是 Material Badge：
                // Badge 显示角标时会调整 child 布局把图标挤偏，
                // 这里图标居中固定，角标纯悬浮不影响位置
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Icon(widget.icon, size: 24, color: iconColor),
                    if (badgeCount > 0)
                      Positioned(
                        right: -8,
                        top: -4,
                        child: Container(
                          constraints: const BoxConstraints(minWidth: 16),
                          height: 16,
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          decoration: BoxDecoration(
                            color: colors.badge,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            badgeCount > 99 ? '99+' : '$badgeCount',
                            style: const TextStyle(
                              fontSize: 9,
                              color: Colors.white,
                              height: 1,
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
      ),
    );
  }
}

class _AvatarButton extends StatelessWidget {
  final MyDeviceInfo info;

  const _AvatarButton({required this.info});

  @override
  Widget build(BuildContext context) {
    final displayName = info.displayName.isNotEmpty ? info.displayName : context.tr('user');

    return Tooltip(
      message: displayName,
      child: DeviceAvatar(
        name: displayName,
        deviceId: info.deviceId,
        radius: 20,
      ),
    );
  }
}

class _DeviceListItem {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final String? deviceName;
  final String? ip;
  final int? port;
  final int lastSeenAt;
  final String? groupId;

  _DeviceListItem({
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.deviceName,
    this.ip,
    this.port,
    required this.lastSeenAt,
    this.groupId,
  });
}

class _DeviceDetailInfo {
  final String deviceId;
  final String displayName;
  final bool isOnline;
  final String? ip;
  final int? port;

  _DeviceDetailInfo({
    required this.deviceId,
    required this.displayName,
    required this.isOnline,
    this.ip,
    this.port,
  });
}

/// 卡片式会话 Item 容器：圆角卡片，选中/置顶保留原底色，
/// hover 时轻微阴影上浮（视觉规范：卡片化 + 轻阴影，不改配色决策）。
class _ConversationCard extends StatefulWidget {
  final bool selected;
  final bool pinned;
  final Widget child;

  /// 是否去掉卡片上下 2px 间距（会话列表用：让高亮与底部发丝线贴合）
  final bool flush;

  /// 条目底部的发丝线颜色；null 不画
  final Color? bottomDividerColor;

  /// 底部分割线左侧缩进（与标题文字左缘对齐）
  final double dividerInset;

  const _ConversationCard({
    required this.selected,
    required this.pinned,
    required this.child,
    this.flush = false,
    this.bottomDividerColor,
    this.dividerInset = 76,
  });

  @override
  State<_ConversationCard> createState() => _ConversationCardState();
}

class _ConversationCardState extends State<_ConversationCard> {
  bool _hovered = false;

  /// 选中切换时跳过 150ms 颜色渐变：蓝底与透明/悬停黑底做 RGB 插值时，
  /// 中间会经过发灰的深色（像 hover 底色），看起来就是"先变灰再变白"
  /// 闪一下。选中态直接切换，其余（hover/置顶）仍保留渐变。
  bool _skipBackgroundAnimation = false;

  @override
  void didUpdateWidget(covariant _ConversationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) {
      _skipBackgroundAnimation = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bg = widget.selected
        ? colors.cellSelectedDesktop
        : widget.pinned
            ? colors.cellTopDesktop
            : _hovered
                ? colors.hoverOverlay
                : Colors.transparent;

    // 会话列表（flush）用直角满宽高亮；设备列表保留原来的悬浮卡片样式
    final radius = widget.flush ? BorderRadius.zero : BorderRadius.circular(10);
    final duration = _skipBackgroundAnimation
        ? Duration.zero
        : const Duration(milliseconds: 150);
    // 只跳过这一帧，之后 hover 等变化恢复渐变
    _skipBackgroundAnimation = false;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: duration,
        margin: widget.flush
            ? EdgeInsets.zero
            : const EdgeInsets.symmetric(vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: radius,
          boxShadow: !widget.flush && _hovered && !widget.selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 6,
                    offset: const Offset(0, 2),
                  ),
                ]
              : null,
        ),
        // 卡片需要 Material 祖先才能画出 ListTile 的 Ink 效果
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: widget.bottomDividerColor == null
              ? widget.child
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    widget.child,
                    // 与标题文字左缘对齐：16 内边距 + 44 头像 + 16 间距 = 76
                    Container(
                      height: 1,
                      // 与标题文字左缘对齐；直角卡片不再需要右侧留圆角余量
                      margin: EdgeInsets.only(left: widget.dividerInset),
                      color: widget.bottomDividerColor,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// 设置菜单单元格（对齐 flutter-chat 现行 PcSettingsMenu 样式）：
/// 40 高、圆角 4、图标 18、图标文字间距 10、文字 13；
/// 选中灰底 + 主题色图标 + 中等字重，hover 淡底。
class _SettingsMenuCell extends StatefulWidget {
  final IconData icon;
  final String title;
  final bool selected;
  final Color selectedBg;
  final VoidCallback onTap;

  const _SettingsMenuCell({
    required this.icon,
    required this.title,
    required this.selected,
    required this.selectedBg,
    required this.onTap,
  });

  @override
  State<_SettingsMenuCell> createState() => _SettingsMenuCellState();
}

class _SettingsMenuCellState extends State<_SettingsMenuCell> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          height: 40,
          decoration: BoxDecoration(
            color: widget.selected
                ? widget.selectedBg
                : _hovered
                    ? colors.cellHoverDesktop
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(
                widget.icon,
                size: 18,
                color: widget.selected
                    ? colors.accent
                    : colors.iconSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: widget.selected
                        ? FontWeight.w500
                        : FontWeight.normal,
                    color: colors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
