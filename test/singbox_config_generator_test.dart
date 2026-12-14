import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:hex_decensor/config/singbox_config_generator.dart';
import 'package:hex_decensor/models/proxy_profile.dart';
import 'package:hex_decensor/models/routing_mode.dart';

void main() {
  const vlessProfile = ProxyProfile(
    name: 'Test VLESS',
    protocol: 'vless',
    server: 'vpn.example.com',
    port: 443,
    uuid: '11111111-1111-1111-1111-111111111111',
    tls: true,
    sni: 'vpn.example.com',
    transport: 'ws',
    wsPath: '/ws',
    rawUri: 'vless://test',
    isValid: true,
  );

  group('SingBoxConfigGenerator DNS leak prevention (SEC-02)', () {
    for (final mode in [
      RoutingMode.global,
      RoutingMode.bypassLan,
      RoutingMode.ruleBased,
    ]) {
      test('${mode.name} routes default DNS through dns-remote (no ISP leak)',
          () {
        final cfg = jsonDecode(
          SingBoxConfigGenerator.generate(
            vlessProfile,
            mode,
            smartRoutingDatasetPath: '/tmp/smart_routing_rules.json',
          ),
        ) as Map<String, dynamic>;

        final dns = cfg['dns'] as Map<String, dynamic>;
        expect(dns['final'], 'dns-remote');

        final route = cfg['route'] as Map<String, dynamic>;
        // rule_set must NOT be loaded in non-smart modes
        expect(route.containsKey('rule_set'), isFalse);
      });
    }

    test('smart mode routes smart-routing DNS via dns-remote and loads rule_set',
        () {
      final cfg = jsonDecode(
        SingBoxConfigGenerator.generate(
          vlessProfile,
          RoutingMode.smart,
          smartRoutingDatasetPath: '/tmp/smart_routing_rules.json',
        ),
      ) as Map<String, dynamic>;

      final dns = cfg['dns'] as Map<String, dynamic>;
      expect(dns['final'], 'dns-direct');
      final dnsRules = (dns['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        dnsRules.any(
          (r) =>
              r['server'] == 'dns-remote' &&
              (r['rule_set'] as List?)?.contains('smart-routing') == true,
        ),
        isTrue,
      );

      final route = cfg['route'] as Map<String, dynamic>;
      expect(route['final'], 'direct');
      expect(route['rule_set'], isA<List>());
    });

    test('ruleBasedRu keeps default DNS direct and RU DNS remote', () {
      final cfg = jsonDecode(
        SingBoxConfigGenerator.generate(vlessProfile, RoutingMode.ruleBasedRu),
      ) as Map<String, dynamic>;

      final dns = cfg['dns'] as Map<String, dynamic>;
      expect(dns['final'], 'dns-direct');
      final dnsRules = (dns['rules'] as List).cast<Map<String, dynamic>>();
      expect(
        dnsRules.any(
          (r) => r['server'] == 'dns-remote' && r.containsKey('domain_suffix'),
        ),
        isTrue,
      );
    });
  });

  group('SingBoxConfigGenerator WireGuard & AmneziaWG endpoints', () {
    const awgProfile = ProxyProfile(
      name: 'AWG Test',
      protocol: 'awg',
      server: '203.0.113.42',
      port: 51820,
      wgPrivateKey: 'PRIV_KEY',
      wgPeerPublicKey: 'PUB_KEY',
      wgPreSharedKey: 'PSK_KEY',
      wgLocalAddresses: '10.8.0.2,fd00::2',
      wgMtu: 1360,
      wgReserved: '10,20,30',
      wgJunkPacketCount: 5,
      wgJunkPacketMinSize: 40,
      wgJunkPacketMaxSize: 80,
      wgInitPacketJunkSize: 20,
      wgResponsePacketJunkSize: 30,
      wgInitPacketMagicHeader: 1001,
      wgResponsePacketMagicHeader: 1002,
      wgUnderloadPacketMagicHeader: 1003,
      wgTransportPacketMagicHeader: 1004,
      tls: false,
      rawUri: 'awg://test',
      isValid: true,
    );

    test('emits AmneziaWG in root endpoints array (sing-box 1.11+)', () {
      final cfg = jsonDecode(
        SingBoxConfigGenerator.generate(awgProfile, RoutingMode.global),
      ) as Map<String, dynamic>;

      final endpoints = (cfg['endpoints'] as List).cast<Map<String, dynamic>>();
      expect(endpoints.length, 1);
      final ep = endpoints.single;
      expect(ep['type'], 'wireguard');
      expect(ep['tag'], 'proxy');
      expect(ep['address'], ['10.8.0.2/32', 'fd00::2/128']);
      expect(ep['private_key'], 'PRIV_KEY');
      expect(ep['mtu'], 1360);
      expect(ep['junk_packet_count'], 5);
      expect(ep['init_packet_magic_header'], 1001);
      expect(ep['underload_packet_magic_header'], 1003);
      expect(ep['transport_packet_magic_header'], 1004);

      final peer = (ep['peers'] as List).single as Map<String, dynamic>;
      expect(peer['address'], '203.0.113.42');
      expect(peer['port'], 51820);
      expect(peer['public_key'], 'PUB_KEY');
      expect(peer['pre_shared_key'], 'PSK_KEY');
      expect(peer['reserved'], [10, 20, 30]);
      expect(peer['allowed_ips'], ['0.0.0.0/0', '::/0']);

      // Must NOT duplicate proxy outbound inside outbounds
      final outbounds = (cfg['outbounds'] as List).cast<Map<String, dynamic>>();
      expect(outbounds.any((o) => o['tag'] == 'proxy'), isFalse);
      expect((cfg['route'] as Map<String, dynamic>)['final'], 'proxy');
    });

    test('handles mixed VLESS + AWG pool in coreUrltest mode', () {
      final cfg = jsonDecode(
        SingBoxConfigGenerator.generate(
          vlessProfile,
          RoutingMode.bypassLan,
          enableCoreUrltest: true,
          coreUrltestCandidates: [vlessProfile, awgProfile],
        ),
      ) as Map<String, dynamic>;

      final endpoints = (cfg['endpoints'] as List).cast<Map<String, dynamic>>();
      expect(endpoints.length, 1);
      expect(endpoints.single['tag'], 'proxy-2');

      final outbounds = (cfg['outbounds'] as List).cast<Map<String, dynamic>>();
      expect(outbounds.any((o) => o['tag'] == 'proxy-1'), isTrue);
      final auto = outbounds.firstWhere((o) => o['tag'] == 'auto');
      expect(auto['outbounds'], ['proxy-1', 'proxy-2']);
    });
  });
}
