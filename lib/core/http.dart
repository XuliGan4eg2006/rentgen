import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _userAgent = 'Rentgen/0.1';

class HttpResult {
  HttpResult(this.statusCode, this.headers, this.bytes);
  final int statusCode;
  final HttpHeaders headers;
  final Uint8List bytes;

  String get text => utf8.decode(bytes, allowMalformed: true);
}

HttpClient _client(int? proxyPort, Duration timeout) {
  final c = HttpClient()
    ..connectionTimeout = timeout
    ..userAgent = _userAgent;
  if (proxyPort != null) {
    c.findProxy = (_) => 'PROXY 127.0.0.1:$proxyPort';
  }
  return c;
}

/// GET [uri], optionally through the local HTTP proxy on [proxyPort].
Future<HttpResult> httpGet(
  Uri uri, {
  int? proxyPort,
  Duration timeout = const Duration(seconds: 20),
  void Function(int received, int? total)? onProgress,
}) async {
  final client = _client(proxyPort, timeout);
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    final res = await req.close().timeout(timeout);
    final total = res.contentLength >= 0 ? res.contentLength : null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(timeout)) {
      builder.add(chunk);
      onProgress?.call(builder.length, total);
    }
    return HttpResult(res.statusCode, res.headers, builder.takeBytes());
  } finally {
    client.close(force: true);
  }
}

Future<String> httpGetString(Uri uri, {int? proxyPort, Duration timeout = const Duration(seconds: 20)}) async {
  final r = await httpGet(uri, proxyPort: proxyPort, timeout: timeout);
  if (r.statusCode != 200) throw HttpException('HTTP ${r.statusCode}', uri: uri);
  return r.text;
}
