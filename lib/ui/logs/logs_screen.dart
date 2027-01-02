import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_strings.dart';
import '../../models/log_entry.dart';
import '../../state/app_controller.dart';
import '../../theme/tokens.dart';
import '../widgets/app_icon.dart';
import '../widgets/controls.dart';
import '../widgets/toast.dart';
import '../widgets/toolbar.dart';

Color levelColor(LogLevel l) => switch (l) {
  LogLevel.debug => AppColors.disabledPin,
  LogLevel.info => AppColors.primary,
  LogLevel.warning => AppColors2.warning,
  LogLevel.error => AppColors2.error,
};

String _thousands(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

String _plural(int n, String word) => '$n $word${n == 1 ? '' : 's'}';

class LogsScreen extends StatefulWidget {
  const LogsScreen({super.key, required this.app});
  final AppController app;

  @override
  State<LogsScreen> createState() => _LogsScreenState();
}

class _LogsScreenState extends State<LogsScreen> {
  LogSource _source = LogSource.core;
  LogLevel _minLevel = LogLevel.info;
  String _query = '';

  /// When paused, only lines up to this sequence number are shown.
  int? _pausedAt;

  AppController get app => widget.app;

  List<LogEntry> _visible() {
    final q = _query.toLowerCase();
    return [
      for (final e in app.logs.entries)
        if (e.source == _source &&
            e.level.index >= _minLevel.index &&
            (_pausedAt == null || e.seq <= _pausedAt!) &&
            (q.isEmpty ||
                e.message.toLowerCase().contains(q) ||
                e.module.toLowerCase().contains(q)))
          e,
    ];
  }

  void _togglePause() =>
      setState(() => _pausedAt = _pausedAt == null ? app.logs.lastSeq : null);

  void _copyAll() {
    final lines = _visible();
    Clipboard.setData(ClipboardData(text: lines.join('\n')));
    showToast(
      context,
      tr(
        'Copied ${_plural(lines.length, 'line')}',
        ru: 'Скопировано: ${L10n.lineCount(lines.length, '${lines.length}')}',
        zh: '已复制 ${lines.length} 行',
      ),
    );
  }

  Future<void> _openFolder() async {
    final dir = app.logs.directory;
    if (dir == null) {
      showToast(
        context,
        tr(
          'Log file is not available on this platform',
          ru: 'Файл логов недоступен на этой платформе',
          zh: '此平台不支持日志文件',
        ),
      );
      return;
    }
    try {
      final cmd = Platform.isWindows
          ? 'explorer'
          : Platform.isMacOS
          ? 'open'
          : 'xdg-open';
      await Process.run(cmd, [dir]);
    } catch (_) {
      if (mounted) {
        showToast(
          context,
          tr(
            'Could not open $dir',
            ru: 'Не удалось открыть $dir',
            zh: '无法打开 $dir',
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([app, app.logs, app.settings]),
      builder: (context, _) {
        final lines = _visible();
        final running = app.isConnected;
        final live = running && _pausedAt == null;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PageToolbar(
              title: tr('Logs', ru: 'Журнал', zh: '日志'),
              search: SearchField(
                hint: tr('Filter', ru: 'Фильтр', zh: '筛选'),
                width: 200,
                onChanged: (v) => setState(() => _query = v),
              ),
              actions: [
                ToolbarButton(
                  icon: _pausedAt == null ? AppIcons.pause : AppIcons.play,
                  tooltip: _pausedAt == null
                      ? tr(
                          'Pause live updates',
                          ru: 'Приостановить обновление',
                          zh: '暂停实时更新',
                        )
                      : tr(
                          'Resume live updates',
                          ru: 'Возобновить обновление',
                          zh: '恢复实时更新',
                        ),
                  active: _pausedAt != null,
                  onTap: _togglePause,
                ),
                ToolbarButton(
                  icon: AppIcons.copy,
                  tooltip: tr('Copy all', ru: 'Копировать всё', zh: '复制全部'),
                  onTap: _copyAll,
                ),
                if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS))
                  ToolbarButton(
                    icon: AppIcons.folder,
                    tooltip: tr(
                      'Open log folder',
                      ru: 'Открыть папку логов',
                      zh: '打开日志文件夹',
                    ),
                    onTap: _openFolder,
                  ),
                ToolbarButton(
                  icon: AppIcons.trash,
                  tooltip: tr('Clear log', ru: 'Очистить журнал', zh: '清空日志'),
                  onTap: app.logs.clear,
                ),
              ],
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Wrap(
                            spacing: 12,
                            runSpacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Segmented<LogSource>(
                                values: LogSource.values,
                                selected: _source,
                                label: (s) => s.label,
                                onChanged: (s) => setState(() => _source = s),
                              ),
                              Segmented<LogLevel>(
                                values: LogLevel.values,
                                selected: _minLevel,
                                label: (l) => switch (l) {
                                  LogLevel.debug => tr(
                                    'Debug',
                                    ru: 'Отладка',
                                    zh: '调试',
                                  ),
                                  LogLevel.info => tr(
                                    'Info',
                                    ru: 'Инфо',
                                    zh: '信息',
                                  ),
                                  LogLevel.warning => tr(
                                    'Warning',
                                    ru: 'Предупреждения',
                                    zh: '警告',
                                  ),
                                  LogLevel.error => tr(
                                    'Error',
                                    ru: 'Ошибки',
                                    zh: '错误',
                                  ),
                                },
                                onChanged: (l) => setState(() => _minLevel = l),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        _LiveBadge(live: live, paused: _pausedAt != null),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Expanded(child: _Console(lines: lines)),
                    const SizedBox(height: 12),
                    DefaultTextStyle(
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.label,
                      ),
                      child: Wrap(
                        spacing: 14,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            running
                                ? (app.corePid != null
                                      ? '${tr('Xray-core running', ru: 'Xray-core запущен', zh: 'Xray-core 运行中')} · PID ${app.corePid}'
                                      : tr(
                                          'Xray-core running',
                                          ru: 'Xray-core запущен',
                                          zh: 'Xray-core 运行中',
                                        ))
                                : tr(
                                    'Xray-core stopped',
                                    ru: 'Xray-core остановлен',
                                    zh: 'Xray-core 已停止',
                                  ),
                          ),
                          Text(
                            L10n.lineCount(
                              app.logs.totalLines,
                              _thousands(app.logs.totalLines),
                            ),
                          ),
                          Text(
                            '${L10n.warningCount(app.logs.warnings)} · ${L10n.errorCount(app.logs.errors)}',
                          ),
                          Text(
                            app.logs.displayPath,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LiveBadge extends StatelessWidget {
  const _LiveBadge({required this.live, required this.paused});
  final bool live;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          StatusDot(on: live),
          const SizedBox(width: 8),
          Text(
            paused
                ? tr('Paused', ru: 'Пауза', zh: '已暂停')
                : (live
                      ? tr('Live', ru: 'В реальном времени', zh: '实时')
                      : tr('Idle', ru: 'Ожидание', zh: '空闲')),
            style: TextStyle(fontSize: 12, color: AppColors.label),
          ),
        ],
      ),
    );
  }
}

class _Console extends StatelessWidget {
  const _Console({required this.lines});
  final List<LogEntry> lines;

  @override
  Widget build(BuildContext context) {
    final mono = kMono.copyWith(fontSize: 12, height: 18 / 12);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors2.consoleBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.sidebarBorder),
      ),
      child: lines.isEmpty
          ? Center(
              child: Text(
                tr('No log lines yet', ru: 'Записей пока нет', zh: '暂无日志'),
                style: TextStyle(fontSize: 13, color: AppColors.label),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 680;
                return SelectionArea(
                  // reverse: newest line sits at the bottom and stays in view.
                  child: ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    itemExtent: compact ? null : 24,
                    itemCount: lines.length,
                    itemBuilder: (context, i) {
                      final e = lines[lines.length - 1 - i];
                      final c = levelColor(e.level);
                      final rowBg = e.level == LogLevel.error
                          ? AppColors2.error.withValues(alpha: 0.06)
                          : null;
                      if (compact) {
                        return Container(
                          decoration: BoxDecoration(
                            color: rowBg,
                            border: Border(
                              bottom: BorderSide(
                                color: AppColors2.toolbarBorder,
                                width: 0.5,
                              ),
                            ),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(
                                    e.timeLabel,
                                    style: mono.copyWith(
                                      fontSize: 11,
                                      color: AppColors2.logTime,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: c.withValues(
                                        alpha: e.level == LogLevel.info
                                            ? 0.12
                                            : 0.14,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                    child: Text(
                                      e.level.tag,
                                      style: mono.copyWith(
                                        fontSize: 10.5,
                                        height: 15 / 10.5,
                                        color: c,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      e.module,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: mono.copyWith(
                                        fontSize: 11,
                                        color: AppColors2.logModule,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                e.message,
                                style: mono.copyWith(
                                  color: AppColors.onSurface,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return Container(
                        color: rowBg,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 3,
                        ),
                        child: Row(
                          children: [
                            Text(
                              e.timeLabel,
                              style: mono.copyWith(color: AppColors2.logTime),
                            ),
                            const SizedBox(width: 12),
                            Container(
                              width: 64,
                              alignment: Alignment.center,
                              padding: const EdgeInsets.symmetric(vertical: 1),
                              decoration: BoxDecoration(
                                color: c.withValues(
                                  alpha: e.level == LogLevel.info ? 0.12 : 0.14,
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Text(
                                e.level.tag,
                                style: mono.copyWith(
                                  fontSize: 11,
                                  height: 16 / 11,
                                  color: c,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            SizedBox(
                              width: 84,
                              child: Text(
                                e.module,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: mono.copyWith(
                                  color: AppColors2.logModule,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: Text(
                                  e.message,
                                  maxLines: 1,
                                  style: mono.copyWith(
                                    color: AppColors.onSurface,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
    );
  }
}
