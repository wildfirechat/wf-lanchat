import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../l10n/app_strings.dart';
import '../../theme/app_colors.dart';
import 'animated_emoji.dart';
import 'sticker/sticker_pack.dart';
import 'sticker/sticker_view.dart';

/// 内置 emoji 列表（移植自 flutter-chat 项目的 emoji_board，微信风格选集）。
/// 只用系统字体渲染，无任何第三方依赖。
const List<String> kChatEmojis = [
  '😊', '😨', '😍', '😳', '😎', '😭', '😌', '😵', '😴', '😢',
  '😅', '😡', '😜', '😀', '😲', '😟', '😤', '😞', '😫', '😣',
  '😈', '😉', '😯', '😕', '😰', '😋', '😝', '😓', '😃', '😂',
  '😘', '😒', '😏', '😶', '😱', '😖', '😩', '😔', '😑', '😚',
  '😪', '😇', '🙊', '👊', '👎', '☝', '✌', '😬', '😷', '🙈',
  '👌', '👏', '✊', '💪', '😆', '☺', '🙉', '👍', '🙏', '✋',
  '☀', '☕', '⛄', '📚', '🎁', '🎉', '🍦', '☁', '❄', '⚡',
  '💰', '🎂', '🎓', '🍖', '☔', '⛅', '✏', '💩', '🎄', '🍷',
  '🎤', '🏀', '🀄', '💣', '📢', '🌏', '🍫', '🎲', '🏂', '💡',
  '💤', '🚫', '🌻', '', '🎵', '🏡', '💢', '📞', '🚿', '🍚',
  '👪', '👼', '💊', '🔫', '🌹', '🐶', '💄', '👫', '👽', '💋',
  '🌙', '🍉', '🐷', '💔', '👻', '👿', '💍', '🌲', '🐴', '👑',
  '🔥', '⭐', '⚽', '🕖', '⏰', '😁', '🚀', '⏳', '🏡'
];

/// 光标处插入文本（选区则替换），光标移到插入内容之后
void insertTextAtCursor(TextEditingController controller, String text) {
  final currentText = controller.text;
  var selection = controller.selection;
  if (selection.start < 0) {
    selection = TextSelection.collapsed(offset: currentText.length);
  }
  final newText = currentText.replaceRange(selection.start, selection.end, text);
  controller.text = newText;
  controller.selection = TextSelection.collapsed(
    offset: selection.start + text.length,
  );
}

/// 光标前删除一个字素（正确处理 emoji 代理对/组合字符）；有选区删选区
void backspaceAtCursor(TextEditingController controller) {
  final text = controller.text;
  if (text.isEmpty) return;
  final selection = controller.selection;
  if (selection.start < 0) {
    controller.text = text.characters.skipLast(1).toString();
    controller.selection =
        TextSelection.collapsed(offset: controller.text.length);
    return;
  }
  if (selection.start != selection.end) {
    insertTextAtCursor(controller, '');
    return;
  }
  if (selection.start == 0) return;
  final before =
      text.substring(0, selection.start).characters.skipLast(1).toString();
  final after = text.substring(selection.start);
  controller.text = before + after;
  controller.selection = TextSelection.collapsed(offset: before.length);
}

/// 最近使用的表情：最多 [maxCount] 个，最新的排最前，落 SharedPreferences。
class RecentEmojis {
  RecentEmojis._();

  static const String _key = 'recent_used_emojis';
  static const int maxCount = 9;

  /// 当前记录；表情面板订阅它刷新"最近使用"一行
  static final ValueNotifier<List<String>> cache = ValueNotifier(const []);

  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      cache.value = prefs.getStringList(_key) ?? const [];
    } catch (_) {
      // 读取失败按空记录处理，下次使用再写
    }
    _loaded = true;
  }

  static Future<void> record(String emoji) async {
    if (!_loaded) await load();
    final list = List<String>.of(cache.value)..remove(emoji);
    list.insert(0, emoji);
    if (list.length > maxCount) {
      list.removeRange(maxCount, list.length);
    }
    cache.value = list;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key, list);
    } catch (_) {}
  }
}

/// 表情面板：表情 / 动态表情两页。
///
/// - 表情页：8 列网格 + 右下角退格键；桌面端悬停时该表情做一次循环动效；
/// - 动态表情页：内置 Noto Emoji（.tgs / Lottie）动画贴纸，点击发送。
class EmojiBoard extends StatefulWidget {
  final double height;
  final void Function(String emoji) onEmojiTap;
  final VoidCallback onBackspace;

  /// 点击动态表情时回调资源路径；为 null 时不显示动态表情页。
  final void Function(String stickerAssetPath)? onStickerTap;

  const EmojiBoard({
    super.key,
    this.height = 260,
    required this.onEmojiTap,
    required this.onBackspace,
    this.onStickerTap,
  });

  @override
  State<EmojiBoard> createState() => _EmojiBoardState();
}

class _EmojiBoardState extends State<EmojiBoard> {
  int _tab = 0;
  String? _hoveredKey;
  StickerPack? _pack;

  @override
  void initState() {
    super.initState();
    _loadPack();
    RecentEmojis.cache.addListener(_onRecentEmojisChanged);
    RecentEmojis.load();
  }

  @override
  void dispose() {
    RecentEmojis.cache.removeListener(_onRecentEmojisChanged);
    super.dispose();
  }

  void _onRecentEmojisChanged() {
    if (mounted) setState(() {});
  }

  void _onEmojiPicked(String emoji) {
    RecentEmojis.record(emoji);
    widget.onEmojiTap(emoji);
  }

  Future<void> _loadPack() async {
    try {
      final pack = await StickerPack.load();
      if (mounted) setState(() => _pack = pack);
    } catch (e) {
      debugPrint('load sticker pack failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SizedBox(
      height: widget.height,
      child: Column(
        children: [
          _buildTabBar(colors),
          Expanded(
            child: Stack(
              children: [
                if (_tab == 0)
                  _buildEmojiGrid()
                else
                  _buildStickerGrid(),
                if (_tab == 0)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: IconButton.filledTonal(
                      onPressed: widget.onBackspace,
                      icon: const Icon(Icons.backspace_outlined, size: 18),
                      tooltip: context.tr('delete'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar(AppColors colors) {
    final pack = _pack;
    Widget tab(int index, String label) {
      final selected = _tab == index;
      return InkWell(
        onTap: () => setState(() => _tab = index),
        borderRadius: BorderRadius.circular(6),
        child: Container(
          margin: const EdgeInsets.only(right: 4, top: 4, bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? colors.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: selected ? colors.accent : colors.textSecondary,
              fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
            ),
          ),
        ),
      );
    }

    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.hairlineSoft)),
      ),
      child: Row(
        children: [
          tab(0, context.tr('emoji')),
          if (pack != null)
            tab(1, pack.titleFor(Localizations.localeOf(context))),
        ],
      ),
    );
  }

  Widget _buildEmojiGrid() {
    final recent = RecentEmojis.cache.value;
    const columns = 9;

    SliverGrid grid(List<String> items, {required bool isRecent}) {
      return SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) => _emojiCell(
            items[index],
            hoverKey: '${isRecent ? 'recent' : 'all'}:$index:${items[index]}',
          ),
          childCount: items.length,
        ),
      );
    }

    return CustomScrollView(
      slivers: [
        if (recent.isNotEmpty) ...[
          _sectionHeader(context.tr('recentEmojis')),
          grid(recent, isRecent: true),
        ],
        _sectionHeader(context.tr('allEmojis')),
        // 底部留出退格按钮的位置
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 48),
          sliver: grid(kChatEmojis, isRecent: false),
        ),
      ],
    );
  }

  SliverToBoxAdapter _sectionHeader(String label) {
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            height: 1.2,
            color: context.colors.textTertiary,
          ),
        ),
      ),
    );
  }

  Widget _emojiCell(String emoji, {required String hoverKey}) {
    final hovered = _hoveredKey == hoverKey;
    return MouseRegion(
      onEnter: (_) {
        if (_hoveredKey != hoverKey) setState(() => _hoveredKey = hoverKey);
      },
      onExit: (_) {
        if (_hoveredKey == hoverKey) setState(() => _hoveredKey = null);
      },
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _onEmojiPicked(emoji),
        child: Center(
          child: hovered
              ? AnimatedEmojiWidget(
                  emoji: emoji,
                  size: 24,
                  repeat: true,
                  replayOnTap: false,
                )
              : Text(emoji, style: const TextStyle(fontSize: 24)),
        ),
      ),
    );
  }

  Widget _buildStickerGrid() {
    final pack = _pack;
    if (pack == null) {
      return const Center(
        child: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(8),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 6,
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
      ),
      itemCount: pack.stickerPaths.length,
      itemBuilder: (context, index) {
        final path = pack.stickerPaths[index];
        return InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: widget.onStickerTap == null
              ? null
              : () => widget.onStickerTap!(path),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final side = constraints.maxWidth - 8;
              return Center(
                child: StickerView.asset(path, width: side, height: side),
              );
            },
          ),
        );
      },
    );
  }
}
