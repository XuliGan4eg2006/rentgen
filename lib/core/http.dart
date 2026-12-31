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
  } else {
    c.findProxy = (_) => 'DIRECT';
  }
  return c;
}

/// GET [uri], optionally through the local HTTP proxy on [proxyPort].
/// Custom [headers] are set on the request; a `User-Agent` entry replaces the
/// default one.
Future<HttpResult> httpGet(
  Uri uri, {
  int? proxyPort,
  Duration timeout = const Duration(seconds: 20),
  void Function(int received, int? total)? onProgress,
  Map<String, String> headers = const {},
}) async {
  final client = _client(proxyPort, timeout);
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(timeout);
    final total = res.contentLength >= 0 ? res.contentLength : null;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(timeout)) {
      builder.add(chunk);
      onProgress?.call(builder.length, total);
    }
    return HttpResult(
      res.statusCode,
      res.headers,
      _decodeBody(builder.takeBytes(), res.headers.value('content-encoding')),
    );
  } finally {
    client.close(force: true);
  }
}

/// `dart:io` inflates `gzip` itself; a `deflate` body (which a custom
/// `Accept-Encoding` can ask for) is unpacked here.
Uint8List _decodeBody(Uint8List bytes, String? contentEncoding) {
  if (contentEncoding?.trim().toLowerCase() != 'deflate' || bytes.isEmpty) {
    return bytes;
  }
  for (final codec in [zlib, ZLibCodec(raw: true)]) {
    try {
      return Uint8List.fromList(codec.decoder.convert(bytes));
    } catch (_) {
      // Try the other deflate framing.
    }
  }
  return bytes;
}

Future<String> httpGetString(
  Uri uri, {
  int? proxyPort,
  Duration timeout = const Duration(seconds: 20),
  Map<String, String> headers = const {},
}) async {
  final r = await httpGet(
    uri,
    proxyPort: proxyPort,
    timeout: timeout,
    headers: headers,
  );
  if (r.statusCode != 200) {
    throw HttpException('HTTP ${r.statusCode}', uri: uri);
  }
  return r.text;
}

/// Header name `HttpClient` cannot set on a request; it is computed from the
/// body and setting it makes `dart:io` expect one.
const _blockedRequestHeaders = {'content-length'};

final _headerNameRe = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
final _headerValueRe = RegExp(r'^[\x20-\x7E\t]*$');

/// Validates a request-header [name]: an RFC 9110 token. Returns it
/// lowercased, or null when invalid.
String? normalizeHeaderName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty || !_headerNameRe.hasMatch(trimmed)) return null;
  return trimmed.toLowerCase();
}

/// Validates a header value: printable ASCII only, no CR/LF (header injection).
bool isValidHeaderValue(String value) => _headerValueRe.hasMatch(value);

/// First problem with a `Name: value` line, or null when it is acceptable.
String? headerLineError(String line) {
  final i = line.indexOf(':');
  if (i <= 0) return 'Use "Name: value", one header per line';
  if (normalizeHeaderName(line.substring(0, i)) == null) {
    return 'Invalid header name "${line.substring(0, i).trim()}"';
  }
  if (!isValidHeaderValue(line.substring(i + 1).trim())) {
    return 'Invalid value for "${line.substring(0, i).trim()}"';
  }
  return null;
}

/// Parses `Name: value` lines into a header map with lowercase names.
/// Lines without a colon, invalid names and invalid values are skipped.
Map<String, String> parseHeaderLines(String text) {
  final out = <String, String>{};
  for (final raw in const LineSplitter().convert(text)) {
    final line = raw.trim();
    if (line.isEmpty || headerLineError(line) != null) continue;
    final i = line.indexOf(':');
    out[normalizeHeaderName(line.substring(0, i))!] = line
        .substring(i + 1)
        .trim();
  }
  return out;
}

/// Inverse of [parseHeaderLines]: one `Name: value` per line, sorted by
/// name and shown with the customary capitalization (`User-Agent`).
String formatHeaderLines(Map<String, String> headers) {
  final names = headers.keys.toList()..sort();
  return [
    for (final name in names)
      if (isValidHeaderValue(headers[name]!))
        '${_headerDisplayName(name)}: ${headers[name]}',
  ].join('\n');
}

String _headerDisplayName(String name) => [
  for (final part in name.split('-'))
    part.isEmpty ? part : '${part[0].toUpperCase()}${part.substring(1)}',
].join('-');

/// Headers that are safe to send on a request: valid names and values, with
/// the ones `dart:io` owns removed.
Map<String, String> sanitizeRequestHeaders(Map<String, String> headers) {
  final out = <String, String>{};
  headers.forEach((key, value) {
    final name = normalizeHeaderName(key);
    if (name == null ||
        _blockedRequestHeaders.contains(name) ||
        !isValidHeaderValue(value)) {
      return;
    }
    out[name] = value;
  });
  return out;
}
