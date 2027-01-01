import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/system_proxy.dart';

void main() {
  test('gnomeIgnoreHostsLiteral formats GVariant string array cleanly', () {
    expect(
      SystemProxy.gnomeIgnoreHostsLiteral(['localhost', '127.0.0.1', '::1']),
      "['localhost', '127.0.0.1', '::1']",
    );
    final defaults = SystemProxy.gnomeIgnoreHostsLiteral();
    expect(defaults, startsWith("["));
    expect(defaults, endsWith("]"));
    expect(defaults, contains("'localhost'"));
    expect(defaults, contains("'192.168.0.0/16'"));
  });

  test('shellExportCommand includes http, https, and socks5h exports', () {
    final cmd = SystemProxy.shellExportCommand(httpPort: 10809, socksPort: 10808);
    expect(cmd, contains('http_proxy=http://127.0.0.1:10809'));
    expect(cmd, contains('https_proxy=http://127.0.0.1:10809'));
    expect(cmd, contains('all_proxy=socks5h://127.0.0.1:10808'));
  });
}
