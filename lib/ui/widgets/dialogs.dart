import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/http.dart';
import '../../core/subscription_headers.dart';
import '../../l10n/app_strings.dart';
import '../../models/server.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import 'app_icon.dart';
import 'controls.dart';
import 'glass.dart';
import 'toast.dart';

Future<T?> _show<T>(BuildContext context, Widget child) => showGeneralDialog<T>(
  context: context,
  barrierDismissible: true,
  barrierLabel: 'Dismiss',
  barrierColor: Colors.black.withValues(alpha: 0.45),
  transitionDuration: const Duration(milliseconds: 180),
  pageBuilder: (context, _, _) => Center(child: child),
  transitionBuilder: (context, a, _, child) {
    final c = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
    return FadeTransition(
      opacity: c,
      child: ScaleTransition(
        scale: Tween(begin: 0.96, end: 1.0).animate(c),
        child: child,
      ),
    );
  },
);

class _DialogFrame extends StatelessWidget {
  const _DialogFrame({required this.child, this.width = 360});
  final Widget child;
  final double width;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final bottomInset = mq.viewInsets.bottom;
    final maxH = (mq.size.height - bottomInset - 32).clamp(200.0, 900.0);
    return AnimatedPadding(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOut,
      padding: EdgeInsets.fromLTRB(16, 16, 16, bottomInset + 16),
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width, maxHeight: maxH),
          child: Glass(
            color: AppColors.surfaceCardStrong,
            borderColor: AppColors.outlineStrong,
            padding: const EdgeInsets.all(20),
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    );
  }
}

Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final r = await _show<bool>(
    context,
    _DialogFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            style: TextStyle(
              fontSize: 13,
              color: AppColors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          Builder(
            builder: (context) => Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SmallButton(
                  label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                  onTap: () => Navigator.pop(context, false),
                ),
                const SizedBox(width: 8),
                Hoverable(
                  onTap: () => Navigator.pop(context, true),
                  builder: (context, hover, _) {
                    final c = destructive
                        ? AppColors2.error
                        : AppColors.primary;
                    return AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      height: 30,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: c.withValues(alpha: hover ? 0.28 : 0.18),
                        borderRadius: BorderRadius.circular(7),
                        border: Border.all(color: c.withValues(alpha: 0.6)),
                      ),
                      child: Text(
                        confirmLabel,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: c,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
  return r ?? false;
}

Future<void> showQrDialog(BuildContext context, Server server) {
  final link = server.shareLink;
  if (link == null) {
    showToast(context, 'This ${server.protocol} config has no share-link form');
    return Future.value();
  }
  return _show<void>(
    context,
    _DialogFrame(
      width: 320,
      child: Builder(
        builder: (context) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    server.name,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Hoverable(
                  onTap: () => Navigator.pop(context),
                  builder: (context, hover, _) => AppIcon(
                    AppIcons.close,
                    size: 16,
                    color: hover ? AppColors.onSurface : AppColors.label,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                server.stack,
                style: TextStyle(fontSize: 12, color: AppColors.label),
              ),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: QrImageView(
                data: link,
                size: 232,
                padding: EdgeInsets.zero,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              link,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: kMono.copyWith(fontSize: 11, color: AppColors.label),
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: IconLabelButton(
                icon: AppIcons.copy,
                label: tr('Copy link', ru: 'Копировать ссылку', zh: '复制链接'),
                onTap: () {
                  Clipboard.setData(ClipboardData(text: link));
                  showToast(
                    context,
                    tr('Link copied', ru: 'Ссылка скопирована', zh: '链接已复制'),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}


/// Multi-line or single-line text input styled like the rest of the app.
class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.hint,
    this.mono = false,
    this.maxLines = 1,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String hint;
  final bool mono;
  final int maxLines;
  final bool autofocus;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: AppColors2.fieldBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.outline),
      ),
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        maxLines: maxLines,
        minLines: maxLines > 1 ? maxLines : 1,
        onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
        style: (mono ? kMono : const TextStyle()).copyWith(fontSize: mono ? 12 : 13, color: AppColors.onSurface),
        cursorColor: AppColors.primary,
        decoration: InputDecoration.collapsed(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 13, color: AppColors.sectionLabel),
        ),
      ),
    );
  }
}

class _PrimaryAction extends StatelessWidget {
  const _PrimaryAction({required this.label, required this.onTap, this.busy = false});
  final String label;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Hoverable(
      onTap: busy ? null : onTap,
      builder: (context, hover, _) => AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: hover
              ? Color.lerp(AppColors.primary, Colors.white, 0.16)!
              : AppColors.primary,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy) ...[
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 1.6, color: AppColors.onPrimary),
              ),
              const SizedBox(width: 8),
            ],
            Text(label,
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.onPrimary)),
          ],
        ),
      ),
    );
  }
}

Widget _dialogHeader(BuildContext context, String title, {String? subtitle}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
            Hoverable(
              onTap: () => Navigator.pop(context),
              builder: (context, hover, _) =>
                  AppIcon(AppIcons.close, size: 16, color: hover ? AppColors.onSurface : AppColors.label),
            ),
          ],
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(subtitle, style: TextStyle(fontSize: 12, color: AppColors.label)),
        ],
      ],
    );

Widget _errorText(String? e) => AnimatedSize(
      duration: const Duration(milliseconds: 150),
      child: e == null
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(e, style: const TextStyle(fontSize: 12, color: AppColors2.error)),
            ),
    );

/// First problem with the `Name: value` lines in [text], or null.
String? _headersProblem(String text) {
  for (final line in const LineSplitter().convert(text)) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final problem = headerLineError(trimmed);
    if (problem != null) return problem;
  }
  return null;
}

/// The request headers of a subscription: a toggle, the Happ preset and a
/// `Name: value` editor. [shown] is kept by the dialog so it can open the
/// editor itself (a provider that only answers a specific app).
class _HeadersEditor extends StatelessWidget {
  const _HeadersEditor({
    required this.controller,
    required this.app,
    required this.shown,
    required this.onToggle,
  });
  final TextEditingController controller;
  final AppController app;
  final bool shown;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    // What the editor holds, valid or not: an invalid line is reported on save.
    final lines = const LineSplitter()
        .convert(controller.text)
        .where((line) => line.trim().isNotEmpty)
        .length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Text(
                tr('Request headers', ru: 'Заголовки запроса', zh: '请求头'),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            SmallButton(
              label: shown
                  ? tr('Hide', ru: 'Скрыть', zh: '隐藏')
                  : (lines > 0
                        ? tr(
                            'Show · $lines set',
                            ru: 'Показать · $lines',
                            zh: '显示 · 已设 $lines 项',
                          )
                        : tr('Show', ru: 'Показать', zh: '显示')),
              onTap: onToggle,
            ),
            if (shown)
              SmallButton(
                label: tr(
                  'Use Happ headers',
                  ru: 'Заголовки Happ',
                  zh: '使用 Happ 请求头',
                ),
                onTap: () => controller.text = formatHeaderLines(happRequestHeaders(app.deviceId)),
              ),
          ],
        ),
        if (shown) ...[
          const SizedBox(height: 8),
          _Field(
            controller: controller,
            hint: 'User-Agent: Happ/3.13.0',
            mono: true,
            maxLines: 7,
          ),
          const SizedBox(height: 6),
          Text(
            'One "Name: value" per line, sent whenever the subscription is fetched. '
            'The value auto is replaced with your public IP.',
            style: TextStyle(fontSize: 11, color: AppColors.label),
          ),
        ],
      ],
    );
  }
}

Future<void> showAddSubscriptionDialog(BuildContext context, AppController app, {String? initialUrl}) {
  return _show<void>(context, _AddSubscription(app: app, initialUrl: initialUrl));
}

class _AddSubscription extends StatefulWidget {
  const _AddSubscription({required this.app, this.initialUrl});
  final AppController app;
  final String? initialUrl;

  @override
  State<_AddSubscription> createState() => _AddSubscriptionState();
}

class _AddSubscriptionState extends State<_AddSubscription> {
  late final _url = TextEditingController(text: widget.initialUrl);
  final _name = TextEditingController();
  final _headers = TextEditingController();
  bool _showHeaders = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _name.dispose();
    _headers.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final problem = _headersProblem(_headers.text);
    if (problem != null) {
      setState(() {
        _showHeaders = true;
        _error = 'Request headers: $problem';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await widget.app.addSubscription(
        _url.text,
        name: _name.text,
        headers: parseHeaderLines(_headers.text),
      );
      if (!mounted) return;
      Navigator.pop(context);
      showToast(context, 'Added ${r.added} server${r.added == 1 ? '' : 's'}');
    } catch (e) {
      if (mounted) {
        final status = e is HttpException && e.message.startsWith('HTTP ')
            ? e.message
            : null;
        setState(() {
          _busy = false;
          if (status != null) {
            // The usual reason a provider refuses: it only answers its own app.
            _showHeaders = true;
            _error = '$status — check the URL, the request headers, or the '
                'HWID/IP they are tied to';
          } else {
            _error = e is FormatException ? e.message : '$e';
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogFrame(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dialogHeader(
            context,
            tr('Add subscription', ru: 'Добавить подписку', zh: '添加订阅'),
            subtitle: tr(
              'Share-link lists (plain or base64) and Xray JSON subscriptions are supported.',
              ru: 'Поддерживаются списки ссылок (plain/base64) и подписки в формате JSON Xray.',
              zh: '支持分享链接列表（明文或 Base64）及 Xray JSON 订阅。',
            ),
          ),
          const SizedBox(height: 16),
          _Field(controller: _url, hint: 'https://…', mono: true, autofocus: true, onSubmitted: _submit),
          const SizedBox(height: 10),
          _Field(
            controller: _name,
            hint: tr(
              'Name (optional — taken from the subscription)',
              ru: 'Название (необязательно — берётся из подписки)',
              zh: '名称（可选 — 默认取自订阅信息）',
            ),
            onSubmitted: _submit,
          ),
          const SizedBox(height: 14),
          _HeadersEditor(
            controller: _headers,
            app: widget.app,
            shown: _showHeaders,
            onToggle: () => setState(() => _showHeaders = !_showHeaders),
          ),
          _errorText(_error),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SmallButton(
                label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              _PrimaryAction(
                label: _busy
                    ? tr('Loading…', ru: 'Загрузка…', zh: '加载中…')
                    : tr('Add', ru: 'Добавить', zh: '添加'),
                busy: _busy,
                onTap: _submit,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showEditSubscriptionDialog(BuildContext context, AppController app, Subscription subscription) {
  return _show<void>(context, _EditSubscription(app: app, subscription: subscription));
}

/// Name, URL and request headers of an existing subscription. A changed URL
/// or header set is refetched right away; a rename only is not.
class _EditSubscription extends StatefulWidget {
  const _EditSubscription({required this.app, required this.subscription});
  final AppController app;
  final Subscription subscription;

  @override
  State<_EditSubscription> createState() => _EditSubscriptionState();
}

class _EditSubscriptionState extends State<_EditSubscription> {
  late final _url = TextEditingController(text: widget.subscription.url);
  late final _name = TextEditingController(text: widget.subscription.name);
  late final _headers = TextEditingController(text: formatHeaderLines(widget.subscription.headers));
  late bool _showHeaders = widget.subscription.headers.isNotEmpty;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    _name.dispose();
    _headers.dispose();
    super.dispose();
  }

  void _save() {
    final problem = _headersProblem(_headers.text);
    if (problem != null) {
      setState(() {
        _showHeaders = true;
        _error = 'Request headers: $problem';
      });
      return;
    }
    final sub = widget.subscription;
    final urlBefore = sub.url;
    final headersBefore = formatHeaderLines(sub.headers);
    final error = widget.app.updateSubscriptionSettings(
      sub.id,
      name: _name.text,
      url: _url.text,
      headers: parseHeaderLines(_headers.text),
    );
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final fetchChanged = sub.url != urlBefore || formatHeaderLines(sub.headers) != headersBefore;
    Navigator.pop(context);
    showToast(context, fetchChanged ? 'Saved — updating ${sub.name}…' : 'Saved ${sub.name}');
    if (fetchChanged) unawaited(widget.app.updateSubscription(sub.id));
  }

  @override
  Widget build(BuildContext context) {
    return _DialogFrame(
      width: 440,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dialogHeader(
            context,
            tr('Edit subscription', ru: 'Изменить подписку', zh: '编辑订阅'),
            subtitle: tr(
              'Headers are sent each time the subscription is fetched.',
              ru: 'Заголовки отправляются при каждом обновлении подписки.',
              zh: '每次拉取订阅时都会发送这些请求头。',
            ),
          ),
          const SizedBox(height: 16),
          _Field(
            controller: _name,
            hint: tr('Name', ru: 'Название', zh: '名称'),
            autofocus: true,
            onSubmitted: _save,
          ),
          const SizedBox(height: 10),
          _Field(controller: _url, hint: 'https://…', mono: true, onSubmitted: _save),
          const SizedBox(height: 14),
          _HeadersEditor(
            controller: _headers,
            app: widget.app,
            shown: _showHeaders,
            onToggle: () => setState(() => _showHeaders = !_showHeaders),
          ),
          _errorText(_error),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SmallButton(
                label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              _PrimaryAction(
                label: tr('Save', ru: 'Сохранить', zh: '保存'),
                onTap: _save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showPasteServersDialog(BuildContext context, AppController app) {
  return _show<void>(context, _PasteServers(app: app));
}

class _PasteServers extends StatefulWidget {
  const _PasteServers({required this.app});
  final AppController app;

  @override
  State<_PasteServers> createState() => _PasteServersState();
}

class _PasteServersState extends State<_PasteServers> {
  final _text = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    try {
      final r = widget.app.importText(_text.text);
      if (r.added == 0) {
        setState(() => _error = r.skipped.isNotEmpty ? r.skipped.first : 'No share links or Xray configs found');
        return;
      }
      Navigator.pop(context);
      showToast(context,
          'Imported ${r.added} server${r.added == 1 ? '' : 's'}${r.skipped.isEmpty ? '' : ' · ${r.skipped.length} skipped'}');
    } on FormatException catch (e) {
      setState(() => _error = 'Invalid JSON: ${e.message}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return _DialogFrame(
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dialogHeader(
            context,
            tr('Add servers', ru: 'Добавить серверы', zh: '添加服务器'),
            subtitle: tr(
              'Paste share links (one per line) or an Xray JSON config.',
              ru: 'Вставьте ссылки (по одной на строку) или JSON-конфиг Xray.',
              zh: '粘贴分享链接（每行一条）或 Xray JSON 配置。',
            ),
          ),
          const SizedBox(height: 16),
          _Field(controller: _text, hint: 'vless://…', mono: true, maxLines: 12, autofocus: true),
          _errorText(_error),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SmallButton(
                label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              _PrimaryAction(
                label: tr('Import', ru: 'Импорт', zh: '导入'),
                onTap: _submit,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> showConfigEditor(BuildContext context, AppController app, Server server) {
  return _show<void>(context, _ConfigEditor(app: app, server: server));
}

class _ConfigEditor extends StatefulWidget {
  const _ConfigEditor({required this.app, required this.server});
  final AppController app;
  final Server server;

  @override
  State<_ConfigEditor> createState() => _ConfigEditorState();
}

class _ConfigEditorState extends State<_ConfigEditor> {
  late final _text = TextEditingController(text: widget.server.prettyConfig());
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await widget.app.updateServerConfig(widget.server.id, _text.text);
      if (!mounted) return;
      Navigator.pop(context);
      showToast(context, 'Saved ${widget.server.name}');
    } on FormatException catch (e) {
      setState(() {
        _busy = false;
        _error = 'Invalid JSON: ${e.message}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.server;
    final size = MediaQuery.sizeOf(context);
    return _DialogFrame(
      width: (size.width - 80).clamp(400, 760),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dialogHeader(
            context,
            'Edit ${s.name}',
            subtitle: s.kind == ServerKind.json
                ? 'Full Xray config. Inbound ports, logging and stats are set by the app when connecting.'
                : 'Xray outbound. Routing and DNS come from Settings.'
                    '${s.subscriptionId != null ? ' Edits are replaced on the next subscription update.' : ''}',
          ),
          const SizedBox(height: 16),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: (size.height - 260).clamp(200, 640)),
            child: SingleChildScrollView(
              child: _Field(controller: _text, hint: '{ }', mono: true, maxLines: 24),
            ),
          ),
          _errorText(_error),
          const SizedBox(height: 18),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SmallButton(
                label: tr('Cancel', ru: 'Отмена', zh: '取消'),
                onTap: () => Navigator.pop(context),
              ),
              const SizedBox(width: 8),
              _PrimaryAction(
                label: tr('Save', ru: 'Сохранить', zh: '保存'),
                busy: _busy,
                onTap: _save,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
