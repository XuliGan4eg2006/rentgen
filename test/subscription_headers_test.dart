import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rentgen/core/geo.dart';
import 'package:rentgen/core/http.dart';
import 'package:rentgen/core/subscription_headers.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/app_controller.dart';
import 'package:rentgen/state/log_store.dart';
import 'package:rentgen/state/settings.dart';
import 'package:rentgen/theme/tokens.dart';
import 'package:rentgen/ui/servers/servers_screen.dart';
import 'package:rentgen/ui/widgets/dialogs.dart';

import 'support/fake_core.dart';

const _link = 'vless://00000000-0000-4000-8000-000000000001@127.0.0.1:443#Test';

class _RealHttp extends HttpOverrides {}

final _realHttp = _RealHttp();

/// The test binding replaces `HttpClient` with a mock that answers 400;
/// this runs [body] with the real one.
T withRealHttp<T>(T Function() body) =>
    HttpOverrides.runWithHttpOverrides(body, _realHttp);

/// A subscription endpoint that remembers the headers of every request.
class _SubServer {
  late final HttpServer _server;
  final requests = <Map<String, String>>[];
  int status = 200;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      requests.add(_headersOf(request.headers));
      request.response
        ..statusCode = status
        ..write(_link);
      await request.response.close();
    });
  }

  String get url => 'http://127.0.0.1:${_server.port}/sub';
  Future<void> close() => _server.close(force: true);
}

Map<String, String> _headersOf(HttpHeaders headers) {
  final out = <String, String>{};
  headers.forEach(
    (name, values) => out[name.toLowerCase()] = values.join(', '),
  );
  return out;
}

AppController _app() => AppController(
  core: FakeCore(),
  settings: SettingsStore(),
  logs: LogStore(persist: false),
  enableSystemIntegration: false,
);

/// Waits (in real time) until [done] holds, pumping frames on the way.
Future<void> _until(WidgetTester tester, bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!done() && DateTime.now().isBefore(deadline)) {
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue, reason: 'The condition was not reached in time');
}

/// Lets a toast finish its stay so no timer is left pending.
Future<void> _finishToast(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 2500));
  await tester.pumpAndSettle();
}

/// The text field whose text is exactly [text].
Finder _fieldHolding(String text) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.controller?.text == text,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('header helpers parse, format and sanitize request headers', () {
    const text =
        'User-Agent: Happ/3.13.0\n\nx-hwid : 0123abcd  \n'
        'no colon here\nBad Name: x\nX-Test: ok\r\n';
    expect(parseHeaderLines(text), {
      'user-agent': 'Happ/3.13.0',
      'x-hwid': '0123abcd',
      'x-test': 'ok',
    });
    expect(
      formatHeaderLines({
        'x-hwid': '0123abcd',
        'user-agent': 'Happ/3.13.0',
        'x-device-os': 'Android',
      }),
      'User-Agent: Happ/3.13.0\nX-Device-Os: Android\nX-Hwid: 0123abcd',
    );
    expect(
      sanitizeRequestHeaders({
        ' User-Agent ': 'Happ/3.13.0',
        'Content-Length': '9',
        'X-Hwid': 'abc\ninjected',
        'bad name': 'x',
      }),
      {'user-agent': 'Happ/3.13.0'},
    );
    expect(headerLineError('X-Test: ok'), isNull);
    expect(headerLineError('X-Test: a\r\nb'), isNotNull);
    expect(
      headerLineError('no colon'),
      'Use "Name: value", one header per line',
    );
    expect(headerLineError('bad name: x'), 'Invalid header name "bad name"');
    expect(normalizeHeaderName('X-Hwid'), 'x-hwid');
    expect(normalizeHeaderName(''), isNull);
    expect(isValidHeaderValue('Happ/3.13.0'), isTrue);
    expect(isValidHeaderValue('a\tb'), isTrue);
    expect(isValidHeaderValue('a\nb'), isFalse);
    expect(isValidHeaderValue('привет'), isFalse);
  });

  test('Happ header preset carries the device id', () {
    expect(happRequestHeaders('0123456789abcdef'), {
      ...kHappRequestHeaders,
      'x-hwid': '0123456789abcdef',
    });
    expect(kHappRequestHeaders['user-agent'], 'Happ/3.13.0');
    expect(
      formatHeaderLines(happRequestHeaders('0123456789abcdef')).split('\n'),
      [
        'Accept-Encoding: gzip',
        'Connection: close',
        'User-Agent: Happ/3.13.0',
        'X-Device-Locale: ru',
        'X-Device-Model: ELP-NX1',
        'X-Device-Os: Android',
        'X-Hwid: 0123456789abcdef',
        'X-Ver-Os: 15',
      ],
    );
  });

  test('subscription JSON keeps headers and tolerates older files', () {
    final sub = Subscription(
      id: '1',
      name: 'n',
      url: 'https://example.test/sub',
      headers: {'user-agent': 'Happ/3.13.0'},
    );
    final json = jsonDecode(jsonEncode(sub.toJson())) as Map<String, dynamic>;
    expect(Subscription.fromJson(json).headers, {'user-agent': 'Happ/3.13.0'});

    const base = {'id': '1', 'name': 'n', 'url': 'https://example.test/sub'};
    expect(Subscription.fromJson(base).headers, isEmpty);
    expect(
      Subscription.fromJson({...base, 'headers': 'garbage'}).headers,
      isEmpty,
    );
    expect(
      Subscription.fromJson({
        ...base,
        'headers': {'a': 1, 'b': 'x'},
      }).headers,
      {'b': 'x'},
    );
  });

  test('device id is hex, made once and kept unless replaced', () {
    final app = _app();
    addTearDown(app.dispose);
    final id = app.deviceId;
    expect(id, matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(app.deviceId, id);
    expect(app.settings.deviceId, id);

    app.settings.deviceId = 'DEADBEEF';
    expect(app.deviceId, 'DEADBEEF');
    expect(SettingsStore.isValidDeviceId(''), isTrue);
    expect(SettingsStore.isValidDeviceId(' 0123abcd '), isTrue);
    expect(SettingsStore.isValidDeviceId('xyz'), isFalse);
    expect(SettingsStore.isValidDeviceId('a' * 65), isFalse);
  });

  test(
    'subscription requests carry the saved headers',
    () => withRealHttp(() async {
      final server = _SubServer();
      await server.start();
      final app = _app();
      addTearDown(() async {
        app.dispose();
        await server.close();
      });

      await app.addSubscription(server.url);
      expect(app.subscriptions.single.headers, isEmpty);
      expect(server.requests.single['user-agent'], 'Rentgen/0.1');

      await app.addSubscription(
        server.url,
        headers: {
          'User-Agent': 'Happ/3.13.0',
          'X-Hwid': 'abc123',
          'Content-Length': '9',
        },
      );
      final sub = app.subscriptions.last;
      expect(sub.headers, {'user-agent': 'Happ/3.13.0', 'x-hwid': 'abc123'});
      expect(server.requests.last['user-agent'], 'Happ/3.13.0');
      expect(server.requests.last['x-hwid'], 'abc123');
      expect(server.requests.last, isNot(contains('content-length')));

      // An update sends them again; after an edit only the new set goes out.
      await app.updateSubscription(sub.id);
      expect(server.requests.last['x-hwid'], 'abc123');
      expect(sub.lastError, isNull);

      expect(
        app.updateSubscriptionSettings(
          sub.id,
          name: 'Renamed',
          url: server.url,
          headers: {'X-Device-Os': 'Android'},
        ),
        isNull,
      );
      expect(sub.name, 'Renamed');
      await app.updateSubscription(sub.id);
      expect(server.requests.last['x-device-os'], 'Android');
      expect(server.requests.last['user-agent'], 'Rentgen/0.1');
      expect(server.requests.last, isNot(contains('x-hwid')));
      expect(sub.lastError, isNull);
      expect(app.sourceName(app.servers.last), 'Renamed');
      expect(app.servers.last.subscriptionId, sub.id);
    }),
  );

  test(
    'an auto header value is the public IP, and nothing while unknown',
    () => withRealHttp(() async {
      final server = _SubServer();
      await server.start();
      final app = _app();
      addTearDown(() async {
        app.dispose();
        await server.close();
      });

      await app.addSubscription(
        server.url,
        headers: {'X-Real-Ip': 'auto', 'X-Keep': 'yes'},
      );
      expect(server.requests.single, isNot(contains('x-real-ip')));
      expect(server.requests.single['x-keep'], 'yes');

      app.userGeo = const IpGeo(ip: '203.0.113.7', lat: 0, lon: 0);
      await app.updateSubscription(app.subscriptions.single.id);
      expect(server.requests.last['x-real-ip'], '203.0.113.7');
    }),
  );

  test(
    'editing a subscription validates before changing anything',
    () => withRealHttp(() async {
      final server = _SubServer();
      await server.start();
      final app = _app();
      addTearDown(() async {
        app.dispose();
        await server.close();
      });

      await app.addSubscription(
        server.url,
        headers: {'user-agent': 'Happ/3.13.0'},
      );
      final sub = app.subscriptions.single;

      expect(
        app.updateSubscriptionSettings(sub.id, name: ' ', url: server.url),
        'Enter a name',
      );
      expect(
        app.updateSubscriptionSettings(
          sub.id,
          name: 'n',
          url: 'ftp://example.test/s',
        ),
        'Enter an http(s) subscription URL',
      );
      expect(
        app.updateSubscriptionSettings(
          sub.id,
          name: 'n',
          url: 'example.test/s',
        ),
        'Enter an http(s) subscription URL',
      );
      expect(sub.name, '127.0.0.1');
      expect(sub.headers, {'user-agent': 'Happ/3.13.0'});

      expect(
        app.updateSubscriptionSettings('missing', name: 'n', url: server.url),
        isNotNull,
      );
      expect(server.requests, hasLength(1));
    }),
  );

  test(
    'httpGet sends custom headers and decodes deflate bodies',
    () => withRealHttp(() async {
      final seen = <Map<String, String>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        seen.add(_headersOf(request.headers));
        if (request.uri.path == '/deflate') {
          request.response.headers.set('content-encoding', 'deflate');
          request.response.add(
            zlib.encode(utf8.encode('zlib-wrapped deflate')),
          );
        } else {
          request.response.write('ok');
        }
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
      final base = 'http://127.0.0.1:${server.port}';

      expect((await httpGet(Uri.parse('$base/plain'))).text, 'ok');
      expect(seen.last['user-agent'], 'Rentgen/0.1');

      await httpGet(
        Uri.parse('$base/custom'),
        headers: {
          'User-Agent': 'Happ/3.13.0',
          'Accept-Encoding': 'gzip',
          'Connection': 'close',
        },
      );
      expect(seen.last['user-agent'], 'Happ/3.13.0');
      expect(seen.last['accept-encoding'], 'gzip');
      expect(seen.last['connection'], contains('close'));

      expect(
        await httpGetString(
          Uri.parse('$base/custom'),
          headers: {'X-Hwid': 'abc'},
        ),
        'ok',
      );
      expect(seen.last['x-hwid'], 'abc');

      expect(
        (await httpGet(Uri.parse('$base/deflate'))).text,
        'zlib-wrapped deflate',
      );
    }),
  );

  test(
    'httpGet unwraps a raw deflate body',
    () => withRealHttp(() async {
      final body = Uint8List.fromList(
        ZLibCodec(raw: true).encode(utf8.encode('raw deflate')),
      );
      final server = await ServerSocket.bind('127.0.0.1', 0);
      server.listen((socket) async {
        final input = StreamIterator(socket.expand((bytes) => bytes));
        final request = <int>[];
        while (!String.fromCharCodes(request).endsWith('\r\n\r\n') &&
            await input.moveNext()) {
          request.add(input.current);
        }
        socket.add(
          ascii.encode(
            'HTTP/1.1 200 OK\r\nContent-Length: ${body.length}\r\n'
            'Content-Encoding: deflate\r\nConnection: close\r\n\r\n',
          ),
        );
        socket.add(body);
        await socket.flush();
        socket.destroy();
        await input.cancel();
      });
      addTearDown(() => server.close());
      final result = await httpGet(
        Uri.parse('http://127.0.0.1:${server.port}/'),
      );
      expect(result.text, 'raw deflate');
    }),
  );

  Future<void> pumpOpener(WidgetTester tester, AppController app) async {
    tester.view.physicalSize = const Size(1200, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showAddSubscriptionDialog(context, app),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Add subscription'), findsOneWidget);
  }

  testWidgets(
    'add subscription dialog sends the edited request headers',
    (tester) => withRealHttp(() async {
      final server = _SubServer();
      await tester.runAsync(server.start);
      final app = _app();

      await pumpOpener(tester, app);
      expect(find.text('Show'), findsOneWidget);
      expect(find.text('Use Happ headers'), findsNothing);

      await tester.enterText(find.byType(TextField).first, server.url);
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Use Happ headers'));
      await tester.pumpAndSettle();
      expect(find.textContaining('X-Ver-Os: 15'), findsOneWidget);
      expect(find.textContaining('X-Hwid: ${app.deviceId}'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('Add'));
        await _until(tester, () => app.subscriptions.isNotEmpty);
      });
      await tester.pumpAndSettle();

      expect(app.subscriptions.single.headers['user-agent'], 'Happ/3.13.0');
      expect(app.servers.single.name, 'Test');
      expect(server.requests.single['user-agent'], 'Happ/3.13.0');
      expect(server.requests.single['x-device-os'], 'Android');
      expect(server.requests.single['x-hwid'], app.deviceId);
      expect(find.text('Add subscription'), findsNothing);
      expect(find.text('Added 1 server'), findsOneWidget);

      await _finishToast(tester);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.runAsync(server.close);
    }),
  );

  testWidgets(
    'add subscription dialog rejects a bad header line and explains HTTP errors',
    (tester) => withRealHttp(() async {
      final server = _SubServer();
      await tester.runAsync(server.start);
      final app = _app();

      await pumpOpener(tester, app);
      await tester.enterText(find.byType(TextField).first, server.url);

      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Not-A-Header');
      await tester.tap(find.text('Hide'));
      await tester.pumpAndSettle();
      // Hidden, the editor still reports what it holds.
      expect(find.text('Show · 1 set'), findsOneWidget);
      await tester.tap(find.text('Show · 1 set'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Not-A-Header'), findsOneWidget);

      await tester.tap(find.text('Add'));
      await tester.pump();
      expect(
        find.text('Request headers: Use "Name: value", one header per line'),
        findsOneWidget,
      );
      expect(find.text('Use Happ headers'), findsOneWidget);
      expect(server.requests, isEmpty);

      await tester.enterText(
        find.byType(TextField).last,
        'X-Device-Os: Android',
      );
      server.status = 403;
      await tester.runAsync(() async {
        await tester.tap(find.text('Add'));
        await _until(
          tester,
          () => find.textContaining('HTTP 403').evaluate().isNotEmpty,
        );
      });
      await tester.pumpAndSettle();

      expect(app.subscriptions, isEmpty);
      expect(server.requests.single['x-device-os'], 'Android');
      expect(
        find.textContaining(
          'HTTP 403 — check the URL, the request headers, or the HWID/IP',
        ),
        findsOneWidget,
      );
      expect(find.text('Use Happ headers'), findsOneWidget);
      expect(find.text('Add'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.runAsync(server.close);
    }),
  );

  testWidgets(
    'subscription menu edits the request headers and refetches',
    (tester) => withRealHttp(() async {
      final server = _SubServer();
      await tester.runAsync(server.start);
      final app = _app();
      await tester.runAsync(() => app.addSubscription(server.url));

      // Wide enough for the filter row even with the test font (square glyphs).
      tester.view.physicalSize = const Size(1800, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(body: ServersScreen(app: app)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('127.0.0.1 · 1'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Subscription actions'), findsOneWidget);
      await tester.tap(find.byTooltip('Subscription actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit…'));
      await tester.pumpAndSettle();

      expect(find.text('Edit subscription'), findsOneWidget);
      expect(find.text('Show'), findsOneWidget);
      await tester.tap(find.text('Show'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'User-Agent: Happ/3.13.0\nX-Hwid: deadbeefdeadbeef',
      );
      final serverBefore = app.servers.single;
      await tester.runAsync(() async {
        await tester.tap(find.text('Save'));
        await _until(
          tester,
          () =>
              !identical(app.servers.single, serverBefore) ||
              server.requests.length > 2 ||
              app.subscriptions.single.lastError != null,
        );
      });
      await tester.pumpAndSettle();

      final sub = app.subscriptions.single;
      expect(sub.headers, {
        'user-agent': 'Happ/3.13.0',
        'x-hwid': 'deadbeefdeadbeef',
      });
      expect(sub.lastError, isNull);
      expect(server.requests, hasLength(2));
      expect(server.requests.last['user-agent'], 'Happ/3.13.0');
      expect(server.requests.last['x-hwid'], 'deadbeefdeadbeef');
      expect(find.text('Saved — updating 127.0.0.1…'), findsOneWidget);

      // A rename alone is saved without a request. (The page has its own
      // search field, so the dialog's fields are found by what they hold.)
      await tester.tap(find.byTooltip('Subscription actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit…'));
      await tester.pumpAndSettle();
      expect(find.textContaining('X-Hwid: deadbeefdeadbeef'), findsOneWidget);
      await tester.enterText(_fieldHolding('127.0.0.1'), 'My sub');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(sub.name, 'My sub');
      expect(find.text('Saved My sub'), findsOneWidget);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      expect(server.requests, hasLength(2));

      await _finishToast(tester);
      await tester.pumpWidget(const SizedBox());
      app.dispose();
      await tester.runAsync(server.close);
    }),
  );
}
