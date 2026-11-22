import 'server.dart';

enum ServerSort {
  original('Original order'),
  fastest('Latency: fastest first'),
  slowest('Latency: slowest first');

  const ServerSort(this.label);
  final String label;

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
