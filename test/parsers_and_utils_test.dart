import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rentgen/core/core_installer.dart';
import 'package:rentgen/core/geo.dart';
import 'package:rentgen/core/latency.dart';
import 'package:rentgen/core/paths.dart';
import 'package:rentgen/core/share_link.dart';
import 'package:rentgen/core/subscription_parser.dart';
import 'package:rentgen/models/log_entry.dart';
import 'package:rentgen/models/server.dart';
import 'package:rentgen/state/log_store.dart';

void main() {
  group('share_link parsing & round-trip', () {
    test('looksLikeShareLink and tryDecodeBase64 handle valid and invalid inputs', () {
      expect(looksLikeShareLink('vless://abc@1.2.3.4:443'), isTrue);
      expect(looksLikeShareLink('  VMESS://eyJ2IjoiMiJ9'), isTrue);
      expect(looksLikeShareLink('trojan://pw@h:443'), isTrue);
      expect(looksLikeShareLink('ss://YWVzOjEyMw@1.2.3.4:8388'), isTrue);
      expect(looksLikeShareLink('hysteria2://pw@h:443'), isTrue);
      expect(looksLikeShareLink('https://example.com'), isFalse);

      expect(tryDecodeBase64(''), isNull);
      expect(tryDecodeBase64('not base64!@#'), isNull);
      final encoded = base64Url.encode(utf8.encode('hello world')).replaceAll('=', '');
      expect(tryDecodeBase64(encoded), 'hello world');
    });

    test('parses VLESS across transports (Reality, WS, gRPC, HTTPUpgrade, XHTTP, KCP, HTTP, TCP http-header)', () {
      // VLESS + Reality + flow + IPv6 + spx + pqv
      final reality = parseShareLink(
        'vless://11111111-1111-1111-1111-111111111111@[2001:db8::1]:443'
        '?type=tcp&security=reality&sni=www.example.com&fp=firefox&pbk=PUBKEY&sid=abcd&spx=%2F&pqv=PQV&flow=xtls-rprx-vision#EU%20Reality',
      );
      expect(reality.name, 'EU Reality');
      expect(reality.outbound['protocol'], 'vless');
      final rSettings = reality.outbound['settings'] as Map;
      expect(rSettings['address'], '2001:db8::1');
      expect(rSettings['port'], 443);
      expect(rSettings['flow'], 'xtls-rprx-vision');
      final rStream = reality.outbound['streamSettings'] as Map;
      expect(rStream['security'], 'reality');
      expect((rStream['realitySettings'] as Map)['publicKey'], 'PUBKEY');
      expect((rStream['realitySettings'] as Map)['mldsa65Verify'], 'PQV');

      // Round-trip outboundToLink for Reality + IPv6
      final relink = outboundToLink(reality.outbound, reality.name);
      expect(relink, isNotNull);
      expect(relink, contains('[2001:db8::1]:443'));
      expect(relink, contains('pbk=PUBKEY'));
      expect(relink, contains('flow=xtls-rprx-vision'));
      final reparsed = parseShareLink(relink!);
      expect((reparsed.outbound['settings'] as Map)['address'], '2001:db8::1');

      // VLESS + splithttp (mapped to xhttp) + extra JSON + TLS + allowInsecure + alpn
      final xhttp = parseShareLink(
        'vless://uuid@x.example.com:8443?type=splithttp&security=tls&path=%2Fxh&host=cdn.example.com'
        '&mode=packet-up&alpn=h2,http/1.1&allowInsecure=1&extra=${Uri.encodeQueryComponent('{"scMaxEachPostBytes":1000000}')}#XHTTP',
      );
      final xStream = xhttp.outbound['streamSettings'] as Map;
      expect(xStream['network'], 'xhttp');
      expect((xStream['xhttpSettings'] as Map)['mode'], 'packet-up');
      expect(((xStream['xhttpSettings'] as Map)['extra'] as Map)['scMaxEachPostBytes'], 1000000);
      expect((xStream['tlsSettings'] as Map)['allowInsecure'], isTrue);
      expect((xStream['tlsSettings'] as Map)['alpn'], ['h2', 'http/1.1']);
      expect(outboundToLink(xhttp.outbound, 'XHTTP'), contains('type=xhttp'));

      // VLESS + WS / HTTPUpgrade / gRPC / KCP / h2 / TCP http-header
      final ws = parseShareLink('vless://u@h:443?type=ws&path=%2Fws&host=w.test&security=tls#WS');
      expect((ws.outbound['streamSettings'] as Map)['wsSettings'], {'path': '/ws', 'host': 'w.test'});
      expect(outboundToLink(ws.outbound, 'WS'), contains('type=ws'));

      final hu = parseShareLink('vless://u@h:443?type=httpupgrade&path=%2Fup&host=u.test#HU');
      expect((hu.outbound['streamSettings'] as Map)['httpupgradeSettings'], {'path': '/up', 'host': 'u.test'});
      expect(outboundToLink(hu.outbound, 'HU'), contains('type=httpupgrade'));

      final grpc = parseShareLink('vless://u@h:443?type=grpc&serviceName=svc&authority=auth&mode=multi#GRPC');
      expect((grpc.outbound['streamSettings'] as Map)['grpcSettings'], {
        'serviceName': 'svc',
        'authority': 'auth',
        'multiMode': true,
      });
      expect(outboundToLink(grpc.outbound, 'GRPC'), contains('mode=multi'));

      final kcp = parseShareLink('vless://u@h:443?type=kcp&headerType=srtp&seed=sec#KCP');
      expect((kcp.outbound['streamSettings'] as Map)['kcpSettings'], {
        'header': {'type': 'srtp'},
        'seed': 'sec',
      });

      final h2 = parseShareLink('vless://u@h:443?type=h2&path=%2Fh2&host=a.test,b.test#H2');
      expect((h2.outbound['streamSettings'] as Map)['network'], 'http');
      expect((h2.outbound['streamSettings'] as Map)['httpSettings'], {
        'path': '/h2',
        'host': ['a.test', 'b.test'],
      });

      final tcpHttp = parseShareLink('vless://u@h:80?type=tcp&headerType=http&path=%2Fp&host=a.test,b.test#TCP');
      expect((((tcpHttp.outbound['streamSettings'] as Map)['tcpSettings'] as Map)['header'] as Map)['type'], 'http');
    });

    test('parses and round-trips Trojan, VMess, and Shadowsocks (SIP002 + legacy)', () {
      // Trojan defaults to TLS
      final trojan = parseShareLink('trojan://my%20pass@t.example.com:443?sni=sni.test#TrojanNode');
      expect(trojan.name, 'TrojanNode');
      expect((trojan.outbound['settings'] as Map)['password'], 'my pass');
      expect((trojan.outbound['streamSettings'] as Map)['security'], 'tls');
      final trojanLink = outboundToLink(trojan.outbound, 'TrojanNode');
      expect(trojanLink, startsWith('trojan://my%20pass@t.example.com:443'));

      // VMess JSON base64
      final vmessJson = jsonEncode({
        'v': '2',
        'ps': 'Tokyo VMess',
        'add': 'vm.example.com',
        'port': '443',
        'id': '22222222-2222-2222-2222-222222222222',
        'aid': '0',
        'scy': 'chacha20-poly1305',
        'net': 'ws',
        'type': 'none',
        'host': 'cdn.vm.test',
        'path': '/v',
        'tls': 'tls',
        'sni': 'sni.vm.test',
      });
      final vmess = parseShareLink('vmess://${base64.encode(utf8.encode(vmessJson))}');
      expect(vmess.name, 'Tokyo VMess');
      expect(vmess.outbound['protocol'], 'vmess');
      expect((vmess.outbound['settings'] as Map)['security'], 'chacha20-poly1305');
      final vmessOut = outboundToLink(vmess.outbound, 'Tokyo VMess');
      expect(vmessOut, startsWith('vmess://'));
      expect(parseShareLink(vmessOut!).name, 'Tokyo VMess');

      // Shadowsocks SIP002 base64 userInfo + IPv6 + plugin query stripped
      final ssB64 = base64Url.encode(utf8.encode('aes-256-gcm:s3cr:et')).replaceAll('=', '');
      final ss1 = parseShareLink('ss://$ssB64@[2001:db8::2]:8388/?plugin=obfs#SS%20IPv6');
      expect(ss1.name, 'SS IPv6');
      expect(ss1.outbound['settings'], {
        'address': '2001:db8::2',
        'port': 8388,
        'method': 'aes-256-gcm',
        'password': 's3cr:et',
      });
      final ssOut = outboundToLink(ss1.outbound, 'SS IPv6');
      expect(ssOut, contains('[2001:db8::2]:8388'));

      // Shadowsocks legacy full-base64
      final ssLegacy = base64.encode(utf8.encode('chacha20-ietf-poly1305:pw@1.2.3.4:9000'));
      final ss2 = parseShareLink('ss://$ssLegacy#LegacySS');
      expect((ss2.outbound['settings'] as Map)['address'], '1.2.3.4');
      expect((ss2.outbound['settings'] as Map)['port'], 9000);

      // Shadowsocks plain user:pass@host:port
      final ss3 = parseShareLink('ss://aes-128-gcm:pass@5.6.7.8:1234');
      expect(ss3.name, '5.6.7.8');
      expect((ss3.outbound['settings'] as Map)['method'], 'aes-128-gcm');
    });

    test('outboundToLink supports legacy vnext/servers format and returns null for unknown/incomplete', () {
      final legacyVless = {
        'protocol': 'vless',
        'settings': {
          'vnext': [
            {
              'address': 'v.test',
              'port': 443,
              'users': [
                {'id': 'uid', 'encryption': 'none'},
              ],
            },
          ],
        },
      };
      expect(outboundToLink(legacyVless, 'Old'), startsWith('vless://uid@v.test:443'));
      expect(outboundToLink({'protocol': 'freedom', 'settings': {}}, 'Direct'), isNull);
      expect(outboundToLink({'protocol': 'vless', 'settings': {}}, 'Empty'), isNull);
      expect(outboundToLink({'protocol': 'trojan', 'settings': {}}, 'Empty'), isNull);
      expect(outboundToLink({'protocol': 'shadowsocks', 'settings': {}}, 'Empty'), isNull);
      expect(outboundToLink({'protocol': 'vmess', 'settings': {}}, 'Empty'), isNull);
    });

    test('throws ShareLinkException on unsupported or malformed links', () {
      expect(() => parseShareLink('hysteria2://pw@1.2.3.4:443'), throwsA(isA<ShareLinkException>()));
      expect(() => parseShareLink('vless://1.2.3.4:443'), throwsA(isA<ShareLinkException>()));
      expect(() => parseShareLink('vless://id@1.2.3.4'), throwsA(isA<ShareLinkException>()));
      expect(() => parseShareLink('vmess://not-json'), throwsA(isA<ShareLinkException>()));
      expect(() => parseShareLink('vmess://${base64.encode(utf8.encode('{"add":""}'))}'), throwsA(isA<ShareLinkException>()));
      expect(() => parseShareLink('ss://aes-128-gcm:pw@1.2.3.4:badport'), throwsA(isA<ShareLinkException>()));
    });
  });

  group('subscription_parser', () {
    test('parses JSON array, single JSON config, skips invalid entries, and strips BOM', () {
      final body = '\ufeff${jsonEncode([
        {
          'remarks': 'Node A',
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'vless', 'settings': {'address': '1.1.1.1', 'port': 443, 'id': 'u'}},
          ],
        },
        {
          'remarks': 'Node A',
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'trojan', 'settings': {'address': '2.2.2.2', 'port': 443, 'password': 'p'}},
          ],
        },
        {'remarks': 'Only Direct', 'outbounds': [{'tag': 'direct', 'protocol': 'freedom'}]},
        {'notAnXrayConfig': true},
      ])}';

      final res = parseProfiles(body, subscriptionId: 'sub-1');
      expect(res.servers, hasLength(2));
      expect(res.servers[0].id, isNot(res.servers[1].id));
      expect(res.servers[0].subscriptionId, 'sub-1');
      expect(res.skipped, hasLength(2));
      expect(res.skipped[0], contains('no proxy outbounds'));
      expect(res.skipped[1], contains('not an Xray config'));

      // Single JSON object without remarks gets fallback name
      final single = parseProfiles(jsonEncode({
        'outbounds': [{'tag': 'proxy', 'protocol': 'vless', 'settings': {'address': 'a', 'port': 443, 'id': 'u'}}],
      }));
      expect(single.servers.single.name, 'Config 1');
    });

    test('parses base64 and plain link lists, numbers duplicates, and records skipped links', () {
      final links = [
        'vless://u1@a.test:443#Same',
        'vless://u2@b.test:443#Same',
        'hysteria2://pw@c.test:443#Unsupported',
        'not a link at all',
        'trojan://pw@d.test:443#Unique',
      ].join('\n');

      final res = parseProfiles(base64.encode(utf8.encode(links)));
      expect(res.servers.map((s) => s.name), ['Same #1', 'Same #2', 'Unique']);
      expect(res.skipped, ['Unsupported protocol: hysteria2']);
    });

    test('parseSubscriptionHeaders decodes plain/base64 titles, interval, and userinfo', () {
      final headers = {
        'profile-title': 'base64:${base64.encode(utf8.encode('My Fast Sub'))}',
        'profile-update-interval': '12',
        'subscription-userinfo': 'upload=1024; download=2048; total=1048576; expire=1800000000',
      };
      final meta = parseSubscriptionHeaders((k) => headers[k]);
      expect(meta.title, 'My Fast Sub');
      expect(meta.updateIntervalHours, 12);
      expect(meta.upload, 1024);
      expect(meta.download, 2048);
      expect(meta.total, 1048576);
      expect(meta.expire, DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000));

      final plain = parseSubscriptionHeaders((k) => k == 'profile-title' ? 'Plain Title' : null);
      expect(plain.title, 'Plain Title');
      expect(plain.expire, isNull);
    });
  });

  group('geo helpers', () {
    test('countryByCode, countryCodeFromFlag, stripFlags, and IpGeo JSON round-trip', () {
      expect(countryByCode('nl')?.name, 'Netherlands');
      expect(countryByCode('DE')?.code, 'DE');
      expect(countryByCode('ZZ'), isNull);
      expect(countryByCode(null), isNull);

      expect(countryCodeFromFlag('🇩🇪 Frankfurt'), 'DE');
      expect(countryCodeFromFlag('AUTO 🇫🇮 Helsinki'), 'FI');
      expect(countryCodeFromFlag('No Flag Here'), isNull);
      expect(stripFlags('🇩🇪 Frankfurt'), 'Frankfurt');

      const geo = IpGeo(
        ip: '1.2.3.4',
        lat: 52.37,
        lon: 4.90,
        city: 'Amsterdam',
        countryCode: 'NL',
        country: 'Netherlands',
      );
      final restored = IpGeo.fromJson(geo.toJson());
      expect(restored?.ip, '1.2.3.4');
      expect(restored?.city, 'Amsterdam');
      expect(restored?.countryCode, 'NL');
      expect(IpGeo.fromJson(null), isNull);
      expect(IpGeo.fromJson({'ip': '1.2.3.4'}), isNull);
    });
  });

  group('CoreInstaller', () {
    late Directory root;
    late AppPaths paths;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('rentgen-inst-');
      AppPaths.overrideForTests(root);
      paths = await AppPaths.get();
    });

    tearDown(() async {
      await root.delete(recursive: true);
    });

    test('seedFromBundle seeds binary + geo assets, skips on repeat, and updates on version bump', () async {
      final bundle = Directory('${root.path}/bundle')..createSync(recursive: true);
      final binName = Platform.isWindows ? 'xray.exe' : 'xray';
      File('${bundle.path}/$binName').writeAsStringSync('#!/bin/sh\necho "Xray 26.12.31"\n');
      File('${bundle.path}/geoip.dat').writeAsStringSync('geoip-v1');
      File('${bundle.path}/geosite.dat').writeAsStringSync('geosite-v1');
      File('${bundle.path}/VERSION').writeAsStringSync('26.12.31\n');

      AppPaths.overrideForTests(root, bundledCoreDir: bundle);
      final p = await AppPaths.get();
      final installer = CoreInstaller(p);
      expect(installer.isInstalled, isFalse);
      expect(installer.hasGeoip, isFalse);
      expect(installer.hasGeosite, isFalse);
      expect(installer.geoUpdatedAt, isNull);
      expect(await installer.installedVersion(), isNull);

      expect(await installer.seedFromBundle(), isTrue);
      expect(installer.isInstalled, isTrue);
      expect(installer.hasGeoip, isTrue);
      expect(installer.hasGeosite, isTrue);
      expect(installer.geoUpdatedAt, isNotNull);
      if (!Platform.isWindows) {
        expect(await installer.installedVersion(), '26.12.31');
      }

      // Second call with same VERSION is a no-op.
      expect(await installer.seedFromBundle(), isFalse);

      // Bumping VERSION re-seeds updated assets.
      File('${bundle.path}/geosite.dat').writeAsStringSync('geosite-v2');
      File('${bundle.path}/VERSION').writeAsStringSync('26.13.0\n');
      expect(await installer.seedFromBundle(), isTrue);
      expect(File(p.geosite).readAsStringSync(), 'geosite-v2');
    });

    test('install downloads zip, verifies SHA-256 digest, extracts files, and rejects bad checksum', () async {
      final archive = Archive()
        ..addFile(ArchiveFile('xray', 4, utf8.encode('XRAY')))
        ..addFile(ArchiveFile('geoip.dat', 5, utf8.encode('GEOIP')))
        ..addFile(ArchiveFile('geosite.dat', 7, utf8.encode('GEOSITE')))
        ..addFile(ArchiveFile('README.md', 4, utf8.encode('SKIP')));
      final zipBytes = ZipEncoder().encode(archive);
      final goodSha = sha256.convert(zipBytes).toString();

      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(server.close);
      server.listen((req) async {
        if (req.uri.path == '/xray.zip') {
          req.response.headers.contentLength = zipBytes.length;
          req.response.add(zipBytes);
        } else if (req.uri.path == '/good.dgst') {
          req.response.write('SHA2-256= $goodSha\n');
        } else if (req.uri.path == '/bad.dgst') {
          req.response.write('SHA2-256= ${'0' * 64}\n');
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      final installer = CoreInstaller(paths);
      final base = 'http://127.0.0.1:${server.port}';
      final rel = CoreRelease('v26.12.31', '$base/xray.zip', '$base/good.dgst');
      expect(rel.version, '26.12.31');

      final progress = <double>[];
      await installer.install(rel, onProgress: progress.add);
      expect(File('${paths.coreDir.path}/xray').readAsStringSync(), 'XRAY');
      expect(File(paths.geoip).readAsStringSync(), 'GEOIP');
      expect(File(paths.geosite).readAsStringSync(), 'GEOSITE');
      expect(File('${paths.coreDir.path}/README.md').existsSync(), isFalse);
      expect(progress, isNotEmpty);

      // Checksum mismatch throws StateError.
      await expectLater(
        installer.install(CoreRelease('v26.12.31', '$base/xray.zip', '$base/bad.dgst')),
        throwsStateError,
      );

      // HTTP 404 throws HttpException.
      await expectLater(
        installer.install(CoreRelease('v26.12.31', '$base/missing.zip', null)),
        throwsA(isA<HttpException>()),
      );
    });
  });

  group('LogStore persistence, ring buffer, and rotation', () {
    test('evicts over capacity, tracks counts, persists and rotates files', () async {
      final dir = await Directory.systemTemp.createTemp('rentgen-logstore-');
      addTearDown(() => dir.delete(recursive: true));
      final logPath = '${dir.path}/core.log';

      final store = LogStore(
        capacity: 3,
        persist: true,
        maxFileBytes: 120,
        logFilePath: logPath,
      );
      addTearDown(store.dispose);

      expect(store.directory, dir.path);
      expect(store.displayPath, isNot('—'));

      var notifications = 0;
      store.addListener(() => notifications++);

      store.log(LogLevel.info, 'core', 'line one with enough text to fill');
      store.log(LogLevel.warning, 'dns', 'line two warning message here');
      store.log(LogLevel.error, 'vpn', 'line three error message here');
      store.log(LogLevel.info, 'core', 'line four forces eviction and rotation');
      await Future<void>.delayed(Duration.zero);

      // Coalesced into a single notification despite 4 synchronous adds.
      expect(notifications, 1);
      expect(store.entries, hasLength(3));
      expect(store.entries.first.message, 'line two warning message here');
      expect(store.totalLines, 4);
      expect(store.warnings, 1);
      expect(store.errors, 1);
      expect(File('$logPath.1').existsSync(), isTrue);

      store.clear();
      expect(store.entries, isEmpty);
      expect(store.totalLines, 0);
      expect(store.warnings, 0);
      expect(store.errors, 0);
    });
  });

  group('latency helpers & HTTP probe edge cases', () {
    test('isValidProbeUrl, buildPingConfig, and buildBatchPingConfig', () {
      expect(isValidProbeUrl('http://cp.cloudflare.com/generate_204'), isTrue);
      expect(isValidProbeUrl('https://1.1.1.1/'), isTrue);
      expect(isValidProbeUrl('ftp://example.com'), isFalse);
      expect(isValidProbeUrl('not a url'), isFalse);

      // JSON server preserving internal portless dokodemo-door loopback inbound
      final jsonServer = Server(
        id: 'j1',
        name: 'Tiered',
        kind: ServerKind.json,
        config: {
          'remarks': 'Strip me',
          'metrics': {'tag': 'metrics'},
          'api': {'tag': 'api'},
          'inbounds': [
            {'tag': 'socks', 'protocol': 'socks', 'port': 10808},
            {'tag': 'lo-in-1', 'protocol': 'dokodemo-door', 'port': 0},
          ],
          'outbounds': [
            {'tag': 'proxy', 'protocol': 'freedom'},
          ],
        },
      );
      final pingCfg = buildPingConfig(jsonServer, 23456);
      expect(pingCfg.containsKey('metrics'), isFalse);
      expect(pingCfg.containsKey('api'), isFalse);
      expect(pingCfg.containsKey('remarks'), isFalse);
      final inbounds = (pingCfg['inbounds'] as List).cast<Map>();
      expect(inbounds.map((i) => i['tag']), ['socks', 'lo-in-1']);
      expect(inbounds.first['port'], 23456);

      // Batch ping config creates 1:1 inbound -> outbound routing rules
      final batch = buildBatchPingConfig([
        (
          server: Server(id: 'a', name: 'A', kind: ServerKind.link, config: {'protocol': 'freedom'}),
          port: 30001,
        ),
        (
          server: Server(id: 'b', name: 'B', kind: ServerKind.link, config: {'protocol': 'freedom'}),
          port: 30002,
        ),
      ]);
      expect((batch['inbounds'] as List), hasLength(2));
      expect((batch['outbounds'] as List), hasLength(2));
      expect(((batch['routing'] as Map)['rules'] as List), hasLength(2));
    });

    test('directPing and socksPing handle chunked, Content-Length, Connection:close, and SOCKS errors', () async {
      // Local HTTP target supporting chunked and content-length responses
      final httpServer = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(httpServer.close);
      httpServer.listen((req) async {
        if (req.uri.path == '/close') {
          req.response.statusCode = 200;
          req.response.headers.set('connection', 'close');
          req.response.write('ok');
        } else {
          req.response.statusCode = 204;
        }
        await req.response.close();
      });

      final directMs = await directPing('http://127.0.0.1:${httpServer.port}/204');
      expect(directMs, greaterThan(0));
      await expectLater(directPing('ftp://invalid'), throwsFormatException);

      // Mock SOCKS5 server returning chunked body, then Content-Length, then SOCKS failure
      var mode = 'chunked';
      final socks = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(socks.close);
      socks.listen((socket) async {
        final input = StreamIterator(socket.expand((b) => b));
        Future<List<int>> read(int n) async {
          final out = <int>[];
          for (var i = 0; i < n; i++) {
            if (!await input.moveNext()) throw StateError('eof');
            out.add(input.current);
          }
          return out;
        }

        try {
          await read(3);
          if (mode == 'reject-greeting') {
            socket.add([5, 0xff]);
            await socket.flush();
            return;
          }
          socket.add([5, 0]);
          await socket.flush();
          final hdr = await read(5);
          await read(hdr[4] + 2);
          if (mode == 'reject-connect') {
            socket.add([5, 4, 0, 1, 0, 0, 0, 0, 0, 0]);
            await socket.flush();
            return;
          }
          socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
          await socket.flush();
          for (var r = 0; r < 2; r++) {
            var req = '';
            while (!req.endsWith('\r\n\r\n')) {
              req += String.fromCharCode((await read(1)).single);
            }
            if (mode == 'chunked') {
              socket.add(
                'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n'
                    .codeUnits,
              );
            } else if (mode == 'cl') {
              socket.add('HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok'.codeUnits);
            } else if (mode == 'close') {
              socket.add('HTTP/1.1 200 OK\r\nConnection: close\r\nContent-Length: 2\r\n\r\nok'.codeUnits);
              await socket.flush();
              return;
            }
            await socket.flush();
          }
        } catch (_) {
        } finally {
          socket.destroy();
          await input.cancel();
        }
      });

      mode = 'chunked';
      expect(await socksPing(socks.port, url: 'http://example.com/a', attempts: 2), greaterThan(0));
      mode = 'cl';
      expect(await socksPing(socks.port, url: 'http://example.com/b', attempts: 2), greaterThan(0));
      mode = 'close';
      expect(await socksPing(socks.port, url: 'http://example.com/c', attempts: 2), greaterThan(0));
      mode = 'reject-greeting';
      await expectLater(socksPing(socks.port, url: 'http://example.com/d'), throwsA(isA<SocketException>()));
      mode = 'reject-connect';
      await expectLater(socksPing(socks.port, url: 'http://example.com/e'), throwsA(isA<SocketException>()));
    });
  });
}
