import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_strings.dart';
import '../../providers/chat_providers.dart';

/// 首次启动的 EULA（用户协议）弹窗（App Store 1.2 UGC 合规）。
///
/// 不可 dismiss（点外部/返回键均不关闭），必须显式选择"同意并继续"或
/// "不同意"。不同意只提示"需同意协议才能使用本应用"并留在弹窗
/// （iOS 不允许程序化退出应用，不做 exit(0)）。
Future<void> showEulaDialog(BuildContext context, WidgetRef ref) {
  return showDialog(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => PopScope(
      canPop: false,
      child: _EulaDialog(
        onAgree: () async {
          await ref.read(chatServiceProvider).settingsService.setEulaAccepted();
          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
        },
      ),
    ),
  );
}

class _EulaDialog extends StatelessWidget {
  const _EulaDialog({required this.onAgree});

  final Future<void> Function() onAgree;

  /// 按当前语言加载用户协议全文，缺失语言回退中文（同 LegalDocumentPage）
  Future<String> _loadAgreement(BuildContext context) async {
    final tag = languageTagForLocale(Localizations.localeOf(context));
    if (tag != 'zh') {
      try {
        return await rootBundle.loadString('assets/docs/user_agreement_$tag.txt');
      } catch (_) {
        // 缺少该语言版本时回退中文
      }
    }
    return rootBundle.loadString('assets/docs/user_agreement_zh.txt');
  }

  void _showMustAgreeNotice(BuildContext context) {
    showDialog(
      context: context,
      builder: (noticeContext) => AlertDialog(
        content: Text(noticeContext.tr('eulaMustAgree')),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(noticeContext).pop(),
            child: Text(noticeContext.tr('gotIt')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr('eulaTitle')),
      content: SizedBox(
        width: double.maxFinite,
        height: MediaQuery.of(context).size.height * 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 使用范围与安全提示：中性样式置于协议全文上方
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                context.tr('eulaSafetyNotice'),
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: FutureBuilder<String>(
                future: _loadAgreement(context),
                builder: (context, snapshot) {
                  final text = snapshot.data;
                  if (text == null) {
                    return const Center(child: CircularProgressIndicator());
                  }
                  return Scrollbar(
                    child: SingleChildScrollView(
                      child: SelectableText(
                        text,
                        style: const TextStyle(fontSize: 13, height: 1.6),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _showMustAgreeNotice(context),
          child: Text(context.tr('eulaDisagree')),
        ),
        FilledButton(
          onPressed: () async => onAgree(),
          child: Text(context.tr('eulaAgree')),
        ),
      ],
    );
  }
}
