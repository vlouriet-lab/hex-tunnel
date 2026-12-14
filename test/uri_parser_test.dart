import 'package:flutter_test/flutter_test.dart';
import 'package:hex_decensor/services/uri_parser.dart';

void main() {
  group('UriParser', () {
    test('parses VLESS Reality with transport and allowInsecure', () {
      const uri =
          'vless://11111111-1111-1111-1111-111111111111@edge.example.com:443'
          '?type=httpupgrade&security=reality&sni=google.com&fp=firefox'
          '&pbk=PUBKEY123&sid=abcd&path=%2Fws&host=cdn.example.com&flow=xtls-rprx-vision'
          '#DE%20Frankfurt';

      expect(UriParser.isSupported(uri), isTrue);
      final p = UriParser.parse(uri);
      expect(p.isValid, isTrue);
      expect(p.protocol, 'vless');
      expect(p.server, 'edge.example.com');
      expect(p.port, 443);
      expect(p.uuid, '11111111-1111-1111-1111-111111111111');
      expect(p.tls, isTrue);
      expect(p.reality, isTrue);
      expect(p.realityPublicKey, 'PUBKEY123');
      expect(p.realityShortId, 'abcd');
      expect(p.transport, 'httpupgrade');
      expect(p.wsPath, '/ws');
      expect(p.wsHost, 'cdn.example.com');
      expect(p.flow, 'xtls-rprx-vision');
      expect(p.name, 'DE Frankfurt');
      expect(p.isInsecureTransport, isFalse);
    });

    test('decodes URL-encoded Trojan password and marks allowInsecure', () {
      const uri =
          'trojan://p%40ss%2Fw%2Brd@tr.example.com:8443?sni=tr.example.com&allowInsecure=1#My%20Trojan';

      final p = UriParser.parse(uri);
      expect(p.isValid, isTrue);
      expect(p.password, 'p@ss/w+rd');
      expect(p.port, 8443);
      expect(p.insecure, isTrue);
      expect(p.isInsecureTransport, isTrue);
      expect(p.name, 'My Trojan');
    });

    test('parses standard WireGuard userinfo format and legacy query format', () {
      const standardUri =
          'wireguard://cHJpdmF0ZWtleQ%3D%3D@198.51.100.10:51820'
          '?publickey=cHVibGlja2V5&address=10.66.66.2/32,fd42::2/128&mtu=1380&reserved=1,2,3#WG%20Node';
      final p1 = UriParser.parse(standardUri);
      expect(p1.isValid, isTrue);
      expect(p1.protocol, 'wireguard');
      expect(p1.isEndpointProtocol, isTrue);
      expect(p1.wgPrivateKey, 'cHJpdmF0ZWtleQ==');
      expect(p1.wgPeerPublicKey, 'cHVibGlja2V5');
      expect(p1.wgLocalAddresses, '10.66.66.2/32,fd42::2/128');
      expect(p1.wgMtu, 1380);
      expect(p1.wgReserved, '1,2,3');
      expect(p1.name, 'WG Node');

      const legacyUri =
          'wg://198.51.100.11:51820?private_key=PRIV1&pub=PUB1&addr=10.0.0.2/32#LegacyWG';
      final p2 = UriParser.parse(legacyUri);
      expect(p2.isValid, isTrue);
      expect(p2.wgPrivateKey, 'PRIV1');
      expect(p2.wgPeerPublicKey, 'PUB1');
    });

    test('parses AmneziaWG short (jc/s1/h1..h4) and long parameter formats', () {
      const shortUri =
          'awg://PRIVKEY@203.0.113.5:51820?publickey=PUBKEY&address=10.8.0.2/32'
          '&jc=4&jmin=40&jmax=70&s1=52&s2=44&h1=111&h2=222&h3=333&h4=444#AWG%20RU';
      final p = UriParser.parse(shortUri);
      expect(p.isValid, isTrue);
      expect(p.protocol, 'awg');
      expect(p.isEndpointProtocol, isTrue);
      expect(p.wgJunkPacketCount, 4);
      expect(p.wgJunkPacketMinSize, 40);
      expect(p.wgJunkPacketMaxSize, 70);
      expect(p.wgInitPacketJunkSize, 52);
      expect(p.wgResponsePacketJunkSize, 44);
      expect(p.wgInitPacketMagicHeader, 111);
      expect(p.wgResponsePacketMagicHeader, 222);
      expect(p.wgUnderloadPacketMagicHeader, 333);
      expect(p.wgTransportPacketMagicHeader, 444);
    });

    test('rejects dead ssr:// protocol and invalid ports', () {
      expect(UriParser.isSupported('ssr://dGVzdA=='), isFalse);

      final badPort1 = UriParser.parse(
        'vless://11111111-1111-1111-1111-111111111111@example.com:70000#Bad',
      );
      expect(badPort1.isValid, isFalse);

      final badPort2 = UriParser.parse(
        'vless://11111111-1111-1111-1111-111111111111@example.com:0#Zero',
      );
      expect(badPort2.isValid, isFalse);
    });

    test('parses IPv6 host:port correctly', () {
      const uri =
          'vless://11111111-1111-1111-1111-111111111111@[2001:db8::1]:8443?security=tls#IPv6';
      final p = UriParser.parse(uri);
      expect(p.isValid, isTrue);
      expect(p.server, '2001:db8::1');
      expect(p.port, 8443);
    });
  });
}
