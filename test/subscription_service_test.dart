import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex_decensor/models/custom_key_source.dart';
import 'package:hex_decensor/models/routing_mode.dart';
import 'package:hex_decensor/services/subscription_service.dart';

void main() {
  group('SubscriptionService URL normalization & deep links', () {
    test('normalizes happ://, hextunnel://, v2raytun://, sub://, ssconf://', () {
      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'happ://add/https://sub.example.com/u/secret123',
        ),
        'https://sub.example.com/u/secret123',
      );
      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'happ://add/https%3A%2F%2Fsub.example.com%2Fu%2Ftoken%3Ffoo%3D1',
        ),
        'https://sub.example.com/u/token?foo=1',
      );
      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'hextunnel://import/https://panel.example.com/sub/xyz',
        ),
        'https://panel.example.com/sub/xyz',
      );
      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'v2raytun://import/https://panel.example.com/sub/abc',
        ),
        'https://panel.example.com/sub/abc',
      );

      final encodedUrl = base64Url
          .encode(utf8.encode('https://panel.example.com/sub/b64token'))
          .replaceAll('=', '');
      expect(
        SubscriptionService.normalizeSubscriptionUrl('sub://$encodedUrl'),
        'https://panel.example.com/sub/b64token',
      );

      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'ssconf://outline.example.com/keys/123#MyOutline',
        ),
        'https://outline.example.com/keys/123',
      );
    });

    test('blocks plaintext http:// by default and explains happ://crypt', () {
      expect(
        () => SubscriptionService.normalizeSubscriptionUrl(
          'http://insecure.example.com/sub/token',
        ),
        throwsA(isA<SubscriptionException>()),
      );
      expect(
        SubscriptionService.normalizeSubscriptionUrl(
          'http://insecure.example.com/sub/token',
          allowInsecureHttp: true,
        ),
        'http://insecure.example.com/sub/token',
      );
      expect(
        () => SubscriptionService.normalizeSubscriptionUrl(
          'happ://crypt3/abcdef123456',
        ),
        throwsA(
          isA<SubscriptionException>().having(
            (e) => e.message,
            'message',
            contains('happ://crypt'),
          ),
        ),
      );
    });

    test('masks secret tokens in CustomKeySource.maskedUrl', () {
      final src = CustomKeySource(
        id: '1',
        name: 'My VPN',
        type: CustomSourceType.subscription,
        url: 'https://sub.provider.example/sub/super_secret_token_9f2a',
        listType: KeyListType.blackList,
      );
      expect(src.maskedUrl, isNot(contains('super_secret_token')));
      expect(src.maskedUrl, 'https://sub.provider.example/••••9f2a');
    });
  });

  group('SubscriptionService Happ headers & multi-format parser', () {
    test('parses Happ headers including base64 Profile-Title and Userinfo', () {
      final titleB64 = base64Encode(utf8.encode('Быстрый VPN 🚀'));
      final announceB64 = base64Encode(utf8.encode('Новые серверы в Нидерландах'));
      final meta = SubscriptionService.parseHeaders({
        'Subscription-Userinfo':
            'upload=1073741824; download=2147483648; total=107374182400; expire=1900000000',
        'Profile-Title': 'base64:$titleB64',
        'Profile-Update-Interval': '12',
        'Profile-Web-Page-Url': 'https://panel.example.com/user',
        'Support-Url': 'https://t.me/example_support',
        'Announce': 'base64:$announceB64',
      });

      expect(meta.profileTitle, 'Быстрый VPN 🚀');
      expect(meta.uploadBytes, 1073741824);
      expect(meta.downloadBytes, 2147483648);
      expect(meta.totalBytes, 107374182400);
      expect(meta.expireTimestampSec, 1900000000);
      expect(meta.updateIntervalHours, 12);
      expect(meta.webPageUrl, 'https://panel.example.com/user');
      expect(meta.supportUrl, 'https://t.me/example_support');
      expect(meta.announce, 'Новые серверы в Нидерландах');
    });

    test('parses Base64 URI subscription with inline metadata comments', () {
      const rawLines = '''
#profile-title: Demo Sub
#subscription-userinfo: upload=100; download=200; total=1000; expire=1900000000
vless://11111111-1111-1111-1111-111111111111@de.example.com:443?security=reality&pbk=PBK1&sid=01&sni=google.com#DE%201
trojan://secret%40pass@nl.example.com:443?sni=nl.example.com#NL%201
''';
      final b64 = base64Encode(utf8.encode(rawLines));
      final parsed = SubscriptionService.parsePayload(b64);

      expect(parsed.format, 'base64-uri-list');
      expect(parsed.profiles.length, 2);
      expect(parsed.profiles[0].protocol, 'vless');
      expect(parsed.profiles[0].realityPublicKey, 'PBK1');
      expect(parsed.profiles[1].protocol, 'trojan');
      expect(parsed.profiles[1].password, 'secret@pass');
      expect(parsed.inlineMetadata.profileTitle, 'Demo Sub');
      expect(parsed.inlineMetadata.totalBytes, 1000);
    });

    test('parses Sing-box JSON with outbounds and AmneziaWG endpoints', () {
      final singboxJson = jsonEncode({
        'endpoints': [
          {
            'type': 'wireguard',
            'tag': 'AWG-Finland',
            'address': ['10.8.0.2/32'],
            'private_key': 'PRIV_AWG',
            'jc': 4,
            'jmin': 40,
            'jmax': 70,
            's1': 15,
            's2': 25,
            'h1': 11,
            'h2': 22,
            'h3': 33,
            'h4': 44,
            'peers': [
              {
                'address': '198.51.100.77',
                'port': 51820,
                'public_key': 'PUB_AWG',
                'reserved': [1, 2, 3],
              }
            ],
          }
        ],
        'outbounds': [
          {'type': 'direct', 'tag': 'direct'},
          {
            'type': 'vless',
            'tag': 'VLESS-DE',
            'server': 'de2.example.com',
            'server_port': 443,
            'uuid': '22222222-2222-2222-2222-222222222222',
            'flow': 'xtls-rprx-vision',
            'tls': {
              'enabled': true,
              'server_name': 'yahoo.com',
              'utls': {'enabled': true, 'fingerprint': 'chrome'},
              'reality': {
                'enabled': true,
                'public_key': 'SB_PBK',
                'short_id': 'ff01',
              },
            },
          },
        ],
      });

      final parsed = SubscriptionService.parsePayload(singboxJson);
      expect(parsed.format, 'singbox-json');
      expect(parsed.profiles.length, 2);
      expect(parsed.profiles[0].protocol, 'awg');
      expect(parsed.profiles[0].wgJunkPacketCount, 4);
      expect(parsed.profiles[0].wgReserved, '1,2,3');
      expect(parsed.profiles[1].protocol, 'vless');
      expect(parsed.profiles[1].realityPublicKey, 'SB_PBK');
    });

    test('parses Clash/Mihomo YAML with VLESS Reality, Trojan, and WG', () {
      const yaml = '''
proxies:
  - name: "DE Reality"
    type: vless
    server: de.example.com
    port: 443
    uuid: 33333333-3333-3333-3333-333333333333
    tls: true
    servername: www.microsoft.com
    flow: xtls-rprx-vision
    client-fingerprint: firefox
    reality-opts:
      public-key: CLASH_PBK
      short-id: a1b2
  - name: "TR WS"
    type: trojan
    server: tr.example.com
    port: 443
    password: "p@ss/word"
    sni: tr.example.com
    network: ws
    ws-opts:
      path: /tr
      headers:
        Host: cdn.tr.example.com
  - name: "HY2 Fast"
    type: hysteria2
    server: hy.example.com
    port: 8443
    password: hy2password
    sni: hy.example.com
    obfs: salamander
    obfs-password: sala
''';
      final parsed = SubscriptionService.parsePayload(yaml);
      expect(parsed.format, 'clash-yaml');
      expect(parsed.profiles.length, 3);
      expect(parsed.profiles[0].realityPublicKey, 'CLASH_PBK');
      expect(parsed.profiles[0].flow, 'xtls-rprx-vision');
      expect(parsed.profiles[1].password, 'p@ss/word');
      expect(parsed.profiles[1].wsPath, '/tr');
      expect(parsed.profiles[1].wsHost, 'cdn.tr.example.com');
      expect(parsed.profiles[1].name, 'TR WS');
      expect(parsed.profiles[2].protocol, 'hysteria2');
      expect(parsed.profiles[2].obfsPassword, 'sala');
    });

    test('fetches live subscription with Happ headers and HTML fallback retry',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      final seenAgents = <String>[];
      server.listen((req) async {
        final ua = req.headers.value(HttpHeaders.userAgentHeader) ?? '';
        seenAgents.add(ua);
        if (req.uri.path == '/sub/happ') {
          req.response.headers.set(
            'Subscription-Userinfo',
            'upload=500; download=1500; total=10000; expire=1900000000',
          );
          req.response.headers.set('Profile-Title', 'Happ Test Plan');
          req.response.headers.set('Profile-Update-Interval', '6');
          req.response.write(
            base64Encode(
              utf8.encode(
                'vless://11111111-1111-1111-1111-111111111111@node.example.com:443?security=tls&sni=node.example.com#Node1',
              ),
            ),
          );
          await req.response.close();
          return;
        }
        if (req.uri.path == '/sub/html-fallback') {
          if (ua.contains('Happ')) {
            req.response.headers.contentType = ContentType.html;
            req.response.write('<html><body>Dashboard without keys</body></html>');
          } else {
            req.response.write(
              'trojan://pw123@fallback.example.com:443?sni=fallback.example.com#Fallback1',
            );
          }
          await req.response.close();
          return;
        }
        req.response.statusCode = 404;
        await req.response.close();
      });

      const service = SubscriptionService(allowPrivateAddresses: true);
      final res = await service.fetchSubscription(
        'http://127.0.0.1:${server.port}/sub/happ',
        allowInsecureHttp: true,
      );
      expect(res.profiles.length, 1);
      expect(res.metadata.profileTitle, 'Happ Test Plan');
      expect(res.metadata.totalBytes, 10000);
      expect(res.metadata.updateIntervalHours, 6);
      expect(seenAgents.first, contains('Happ'));

      final fallbackRes = await service.fetchSubscription(
        'http://127.0.0.1:${server.port}/sub/html-fallback',
        allowInsecureHttp: true,
      );
      expect(fallbackRes.profiles.length, 1);
      expect(fallbackRes.profiles.single.server, 'fallback.example.com');
      expect(seenAgents.last, contains('v2rayNG'));
    });
  });
}
