import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/share_link.dart';
import '../state/app_controller.dart';
import 'widgets/dialogs.dart';
import 'widgets/toast.dart';

/// Imports from the clipboard: a subscription URL is added as a subscription,
/// share links / Xray JSON become manual servers.
Future<void> importFromClipboard(BuildContext context, AppController app) async {
  final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
  if (!context.mounted) return;
  if (text.isEmpty) {
    showToast(context, 'The clipboard is empty');
    return;
  }
  final uri = Uri.tryParse(text);
  if (!text.contains('\n') && uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
    await showAddSubscriptionDialog(context, app, initialUrl: text);
    return;
  }
  if (!looksLikeShareLink(text) && !text.startsWith('{') && !text.startsWith('[') && tryDecodeBase64(text) == null) {
    showToast(context, 'No share links, Xray JSON or subscription URL in the clipboard');
    return;
  }
  try {
    final r = app.importText(text);
    if (!context.mounted) return;
    showToast(
      context,
      r.added == 0
          ? (r.skipped.isNotEmpty ? 'Nothing imported: ${r.skipped.first}' : 'Nothing to import')
          : 'Imported ${r.added} server${r.added == 1 ? '' : 's'}'
              '${r.skipped.isEmpty ? '' : ' · ${r.skipped.length} skipped'}',
    );
  } on FormatException catch (e) {
    if (context.mounted) showToast(context, 'Could not parse: ${e.message}');
  }
}
