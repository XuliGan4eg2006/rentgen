import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/share_link.dart';
import '../l10n/app_strings.dart';
import '../state/app_controller.dart';
import 'widgets/dialogs.dart';
import 'widgets/toast.dart';

/// Imports from the clipboard: a subscription URL is added as a subscription,
/// share links / Xray JSON become manual servers.
Future<void> importFromClipboard(BuildContext context, AppController app) async {
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
  if (!context.mounted) return;
  if (text.isEmpty) {
    showToast(
      context,
      tr(
        'The clipboard is empty',
        ru: 'Буфер обмена пуст',
        zh: '剪贴板为空',
      ),
    );
    return;
  }
  final uri = Uri.tryParse(text);
  if (!text.contains('\n') && uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    await showAddSubscriptionDialog(context, app, initialUrl: text);
    return;
  }
  if (!looksLikeShareLink(text) && !text.startsWith('{') && !text.startsWith('[') && tryDecodeBase64(text) == null) {
    showToast(
      context,
      tr(
        'No share links, Xray JSON or subscription URL in the clipboard',
        ru: 'В буфере нет ссылок, JSON Xray или URL подписки',
        zh: '剪贴板中未找到分享链接、Xray JSON 或订阅链接',
      ),
    );
    return;
  }
  try {
    final r = app.importText(text);
    if (!context.mounted) return;
    showToast(
      context,
      r.added == 0
          ? (r.skipped.isNotEmpty
                ? '${tr('Nothing imported:', ru: 'Ничего не импортировано:', zh: '未导入任何内容：')} ${r.skipped.first}'
                : tr('Nothing to import', ru: 'Нечего импортировать', zh: '没有可导入的内容'))
          : '${tr('Imported', ru: 'Импортировано:', zh: '已导入')} ${L10n.serverCount(r.added)}'
                '${r.skipped.isEmpty ? '' : ' · ${tr('${r.skipped.length} skipped', ru: 'пропущено ${r.skipped.length}', zh: '跳过 ${r.skipped.length} 个')}'}',
    );
  } on FormatException catch (e) {
    if (context.mounted) {
      showToast(
        context,
        '${tr('Could not parse:', ru: 'Ошибка разбора:', zh: '解析失败：')} ${e.message}',
      );
    }
  }
}
