import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_strings.dart';

/// 内置文档（用户协议/隐私声明）查看页。
///
/// 文档为纯文本资产，按当前语言环境加载 `assets/docs/{assetBaseName}_{lang}.txt`，
/// 找不到对应语言时回退到中文版本。
class LegalDocumentPage extends StatelessWidget {
  const LegalDocumentPage({
    super.key,
    required this.title,
    required this.assetBaseName,
  });

  final String title;

  /// 资产文件基名，如 `user_agreement`、`privacy_policy`。
  final String assetBaseName;

  Future<String> _loadDocument(BuildContext context) async {
    // 按应用语言 tag 加载（如 zh-Hant 有独立文档），缺失时回退中文
    final tag = languageTagForLocale(Localizations.localeOf(context));
    if (tag != 'zh') {
      try {
        return await rootBundle
            .loadString('assets/docs/${assetBaseName}_$tag.txt');
      } catch (_) {
        // 缺少该语言版本时回退中文
      }
    }
    return rootBundle.loadString('assets/docs/${assetBaseName}_zh.txt');
  }

  @override
  Widget build(BuildContext context) {
    final body = FutureBuilder<String>(
      future: _loadDocument(context),
      builder: (context, snapshot) {
        final text = snapshot.data;
        if (text == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return Scrollbar(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText(
              text,
              style: const TextStyle(fontSize: 14, height: 1.6),
            ),
          ),
        );
      },
    );

    // 桌面端没有页面栈导航习惯，用对话框展示；移动端 push 页面。
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      return Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 8, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              const Divider(height: 16),
              Expanded(child: body),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: SafeArea(child: body),
    );
  }
}

/// 打开内置文档：移动端 push 页面，桌面端弹对话框。
void openLegalDocument(
  BuildContext context, {
  required String title,
  required String assetBaseName,
}) {
  final page =
      LegalDocumentPage(title: title, assetBaseName: assetBaseName);
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    showDialog(context: context, builder: (_) => page);
  } else {
    Navigator.push(context, MaterialPageRoute(builder: (_) => page));
  }
}
