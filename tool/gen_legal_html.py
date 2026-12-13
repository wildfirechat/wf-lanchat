#!/usr/bin/env python3
"""把 assets/docs/ 下的法律文档 txt 转成可托管的独立 HTML 页面。

用法：python3 tool/gen_legal_html.py
输出：store/legal/{lang}/{privacy_policy,user_agreement}.html + index.html

txt 结构约定（各语言一致）：
  第 1 行：文档标题 → <h1>
  「数字. 标题」（如 "1. We Do Not..."，但不含 "1.1" 条目）→ <h2>
  「一、标题」（中文数字+顿号）→ <h2>
  其余非空行 → <p>
"""

import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / 'assets' / 'docs'
OUT = ROOT / 'store' / 'wflanchat_legal'

LANGS = ['zh', 'zh-Hant', 'en', 'ja', 'ko', 'fr', 'de', 'es', 'ar', 'pt', 'ru']
DOCS = ['privacy_policy', 'user_agreement']

# 章节标题判定：中文（zh/zh-Hant）用「一、」（其 "1." 行是条目不是标题）；
# 其他语言用「1. 」（其条目是 "1.1" 形式，(?!\d) 排除）
H2_CJK = re.compile(r'^[一二三四五六七八九十]+、')
H2_NUM = re.compile(r'^\d+\.(?!\d)\s')


def is_h2(line: str, lang: str) -> bool:
    if lang in ('zh', 'zh-Hant'):
        return bool(H2_CJK.match(line))
    return bool(H2_NUM.match(line))

TITLES = {
    'privacy_policy': {
        'zh': '隐私声明', 'zh-Hant': '隱私聲明', 'en': 'Privacy Policy',
        'ja': 'プライバシーポリシー', 'ko': '개인정보 처리방침',
        'fr': 'Politique de confidentialité', 'de': 'Datenschutzerklärung',
        'es': 'Política de privacidad', 'ar': 'سياسة الخصوصية',
        'pt': 'Declaração de Privacidade', 'ru': 'Политика конфиденциальности',
    },
    'user_agreement': {
        'zh': '用户协议', 'zh-Hant': '用戶協議', 'en': 'User Agreement',
        'ja': '利用規約', 'ko': '사용자 약관', 'fr': "Conditions d'utilisation",
        'de': 'Nutzungsvereinbarung', 'es': 'Acuerdo de usuario',
        'ar': 'اتفاقية المستخدم', 'pt': 'Termos de Uso',
        'ru': 'Пользовательское соглашение',
    },
}

CSS = """
  :root { color-scheme: light dark; }
  body { max-width: 760px; margin: 0 auto; padding: 32px 20px 64px;
         font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
                      "Helvetica Neue", Arial, "PingFang SC", "Hiragino Sans GB",
                      "Microsoft YaHei", sans-serif;
         font-size: 16px; line-height: 1.75; color: #1a1a1a; }
  h1 { font-size: 26px; margin: 0 0 20px; }
  h2 { font-size: 19px; margin: 32px 0 8px; }
  p { margin: 8px 0; }
  @media (prefers-color-scheme: dark) {
    body { background: #1c1c1e; color: #e6e6e6; }
  }
""".strip()


def convert(doc: str, lang: str) -> str:
    lines = (SRC / f'{doc}_{lang}.txt').read_text(encoding='utf-8').splitlines()
    body = []
    for i, line in enumerate(lines):
        line = line.strip()
        if not line:
            continue
        escaped = html.escape(line)
        if i == 0:
            body.append(f'<h1>{escaped}</h1>')
        elif is_h2(line, lang):
            body.append(f'<h2>{escaped}</h2>')
        else:
            body.append(f'<p>{escaped}</p>')
    title = TITLES[doc][lang]
    rtl = ' dir="rtl"' if lang == 'ar' else ''
    return f"""<!DOCTYPE html>
<html lang="{lang}"{rtl}>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)} - WFLanChat</title>
<style>
{CSS}
</style>
</head>
<body>
{chr(10).join(body)}
</body>
</html>
"""


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    links = []
    for doc in DOCS:
        for lang in LANGS:
            lang_dir = OUT / lang
            lang_dir.mkdir(exist_ok=True)
            out = lang_dir / f'{doc}.html'
            out.write_text(convert(doc, lang), encoding='utf-8')
            links.append((doc, lang, f'{lang}/{doc}.html'))
            print('ok', f'{lang}/{doc}.html')
    # index 页：按文档分组列出所有语言
    items = '\n'.join(
        f'<li><a href="{name}">{html.escape(TITLES[doc][lang])} ({lang})</a></li>'
        for doc, lang, name in links
    )
    (OUT / 'index.html').write_text(f"""<!DOCTYPE html>
<html lang="zh">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>WFLanChat Legal Documents</title>
<style>
{CSS}
</style>
</head>
<body>
<h1>WFLanChat（野火邻信）法律文档</h1>
<ul>
{items}
</ul>
</body>
</html>
""", encoding='utf-8')
    print('ok index.html')


if __name__ == '__main__':
    main()
