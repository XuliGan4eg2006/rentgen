import '../l10n/app_strings.dart';
import 'server.dart';

enum ServerSort {
  original,
  fastest,
  slowest;

  String get label => switch (this) {
    ServerSort.original => tr(
      'Original order',
      ru: 'Исходный порядок',
      zh: '原始顺序',
    ),
    ServerSort.fastest => tr(
      'Latency: fastest first',
      ru: 'Задержка: сначала быстрые',
      zh: '延迟：从低到高',
    ),
    ServerSort.slowest => tr(
      'Latency: slowest first',
      ru: 'Задержка: сначала медленные',
      zh: '延迟：从高到低',
    ),
  };

  /// Stable sorting keeps equal/unknown results in their original order.
  List<Server> apply(Iterable<Server> servers) {
    final indexed = servers.indexed.toList();
    if (this != original) {
      indexed.sort((a, b) {
        final left = a.$2.pingFailed ? null : a.$2.pingMs;
        final right = b.$2.pingFailed ? null : b.$2.pingMs;
        if (left == null && right != null) return 1;
        if (left != null && right == null) return -1;
        final comparison = left == null || right == null
            ? 0
            : (this == fastest ? left.compareTo(right) : right.compareTo(left));
        return comparison == 0 ? a.$1.compareTo(b.$1) : comparison;
      });
    }
    return indexed.map((entry) => entry.$2).toList();
  }
}
