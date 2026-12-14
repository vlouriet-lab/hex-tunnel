import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hex_decensor/services/smart_routing_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('SmartRoutingService', () {
    test('writes valid sing-box rule_set JSON and filters invalid lines',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('smart_routing_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final mockClient = MockClient((request) async {
        return http.Response(
          '# comment\n'
          'example.com\n'
          '*.blocked-site.org\n'
          '<html>not a domain</html>\n'
          'bad domain with spaces\n'
          'sub.domain.net\n',
          200,
        );
      });

      final service = SmartRoutingService();
      final count = await service.updateRuleSet(
        tempDir.path,
        client: mockClient,
      );

      expect(count, 3);
      expect(service.hasRuleSet(tempDir.path), isTrue);

      final file = File(service.getRuleSetPath(tempDir.path));
      final parsed = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      expect(parsed['version'], 1);
      final rules = (parsed['rules'] as List).single as Map<String, dynamic>;
      expect(
        rules['domain_suffix'],
        ['example.com', 'blocked-site.org', 'sub.domain.net'],
      );
    });

    test('rejects HTML captive portal without overwriting previous valid cache',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('smart_routing_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final service = SmartRoutingService();
      final goodClient = MockClient(
        (_) async => http.Response('valid.example.com\n', 200),
      );
      await service.updateRuleSet(tempDir.path, client: goodClient);
      expect(service.hasRuleSet(tempDir.path), isTrue);

      final portalClient = MockClient(
        (_) async => http.Response(
          '<!DOCTYPE html><html><body>Login required</body></html>',
          200,
        ),
      );
      await expectLater(
        service.updateRuleSet(tempDir.path, client: portalClient),
        throwsA(isA<FormatException>()),
      );

      // Previous valid dataset must still be intact
      expect(service.hasRuleSet(tempDir.path), isTrue);
      expect(
        File('${service.getRuleSetPath(tempDir.path)}.tmp').existsSync(),
        isFalse,
      );
    });
  });
}
