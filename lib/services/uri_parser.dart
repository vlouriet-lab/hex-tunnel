import 'dart:convert';
import '../models/proxy_profile.dart';

/// URI-парсер прокси-ссылок.
/// Порт класса URIParser из SingBoxConfig.h (SOTA Segment).
///
/// Поддерживаемые протоколы:
///   vless://      — VLESS + TLS / Reality
///   ss://         — Shadowsocks (SIP002 и legacy)
///   trojan://     — Trojan
///   tuic://       — TUIC v5
///   vmess://      — VMess
///   hysteria://   — Hysteria v1
///   hy2://        — Hysteria2
///   hysteria2://  — Hysteria2
///   wireguard://  — WireGuard
///   wg://         — WireGuard (alias)
///   awg://        — AmneziaWG
///   socks5://     — SOCKS5 proxy
///   socks://      — SOCKS5 proxy (alias)
///   http://       — HTTP proxy (только с @-авторизацией)
///   ssh://        — SSH tunnel
class UriParser {
  UriParser._();

  static bool isSupported(String uri) {
    final t = uri.trim();
    final lower = t.toLowerCase();
    return lower.startsWith('vless://') ||
        lower.startsWith('ss://') ||
        lower.startsWith('trojan://') ||
        lower.startsWith('tuic://') ||
        lower.startsWith('vmess://') ||
        lower.startsWith('hysteria://') ||
        lower.startsWith('hy2://') ||
        lower.startsWith('hysteria2://') ||
        lower.startsWith('wireguard://') ||
        lower.startsWith('wg://') ||
        lower.startsWith('awg://') ||
        lower.startsWith('socks5://') ||
        lower.startsWith('socks://') ||
        lower.startsWith('ssh://') ||
        // http:// as proxy only when auth credentials present
        (lower.startsWith('http://') && t.contains('@'));
  }

  static ProxyProfile parse(String uri) {
    final t = uri.trim();
    final lower = t.toLowerCase();
    if (lower.startsWith('vless://')) return _parseVless(t);
    if (lower.startsWith('ss://')) return _parseShadowsocks(t);
    if (lower.startsWith('trojan://')) return _parseTrojan(t);
    if (lower.startsWith('tuic://')) return _parseTuic(t);
    if (lower.startsWith('vmess://')) return _parseVmess(t);
    if (lower.startsWith('hysteria://')) return _parseHysteria(t);
    if (lower.startsWith('hy2://') || lower.startsWith('hysteria2://')) {
      return _parseHysteria2(t);
    }
    if (lower.startsWith('wireguard://') || lower.startsWith('wg://')) {
      return _parseWireGuard(t);
    }
    if (lower.startsWith('awg://')) return _parseAmneziaWG(t);
    if (lower.startsWith('socks5://') || lower.startsWith('socks://')) {
      return _parseSocks(t);
    }
    if (lower.startsWith('http://') && t.contains('@')) {
      return _parseHttpProxy(t);
    }
    if (lower.startsWith('ssh://')) return _parseSsh(t);
    return ProxyProfile(protocol: '', server: '', rawUri: uri);
  }

  // ── VLESS ─────────────────────────────────────────────────────────────────
  // vless://uuid@server:port?params#name
  static ProxyProfile _parseVless(String uri) {
    try {
      String body = uri.substring(8);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));

      final params = _extractQuery(body);
      if (params != null) body = body.substring(0, body.indexOf('?'));

      final atIdx = body.indexOf('@');
      if (atIdx < 0) {
        return ProxyProfile(protocol: 'vless', server: '', rawUri: uri);
      }

      final uuid = _safeDecodeComponent(body.substring(0, atIdx));
      final (server, port) = _parseHostPort(body.substring(atIdx + 1));

      final security = (params?['security'] ?? 'tls').toLowerCase();
      final isReality = security == 'reality';
      final transport = (params?['type'] ?? 'tcp').toLowerCase();
      final isWebTransport = transport == 'ws' ||
          transport == 'xhttp' ||
          transport == 'httpupgrade' ||
          transport == 'splithttp' ||
          transport == 'h2' ||
          transport == 'http';

      return ProxyProfile(
        name: name ?? 'VLESS $server',
        protocol: 'vless',
        server: server,
        port: port,
        uuid: uuid,
        flow: params?['flow'] ?? '',
        tls: security == 'tls' || isReality,
        sni: params?['sni'] ?? params?['peer'] ?? '',
        fingerprint: params?['fp'] ?? 'chrome',
        alpn: params?['alpn'] ?? '',
        insecure: _parseBoolFlag(params?['allowInsecure'] ?? params?['insecure']),
        reality: isReality,
        realityPublicKey: params?['pbk'] ?? '',
        realityShortId: params?['sid'] ?? '',
        transport: transport,
        wsPath: isWebTransport ? (params?['path'] ?? '/') : '/',
        wsHost: isWebTransport ? (params?['host'] ?? '') : '',
        grpcServiceName:
            transport == 'grpc' ? (params?['serviceName'] ?? '') : '',
        rawUri: uri,
        isValid: server.isNotEmpty && uuid.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'vless', server: '', rawUri: uri);
    }
  }

  // ── Shadowsocks ───────────────────────────────────────────────────────────
  // SIP002: ss://base64(method:password)@server:port[/?plugin=...]#name
  // Legacy: ss://base64(method:password@server:port)#name
  static ProxyProfile _parseShadowsocks(String uri) {
    try {
      String body = uri.substring(5);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));

      String method = '';
      String password = '';
      String server = '';
      int port = 443;

      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        // SIP002 (base64 или plain method:password)
        final rawUserInfo = body.substring(0, atIdx);
        String userInfo = _base64Decode(rawUserInfo);
        if (!userInfo.contains(':')) {
          final decodedPlain = _safeDecodeComponent(rawUserInfo);
          if (decodedPlain.contains(':')) {
            userInfo = decodedPlain;
          }
        }
        String hostPort = body.substring(atIdx + 1);
        final qIdx = hostPort.indexOf('?');
        if (qIdx >= 0) hostPort = hostPort.substring(0, qIdx);
        if (hostPort.endsWith('/')) {
          hostPort = hostPort.substring(0, hostPort.length - 1);
        }
        final colonIdx = userInfo.indexOf(':');
        if (colonIdx >= 0) {
          method = userInfo.substring(0, colonIdx);
          password = userInfo.substring(colonIdx + 1);
        }
        (server, port) = _parseHostPort(hostPort);
      } else {
        // Legacy
        final qIdx = body.indexOf('?');
        if (qIdx >= 0) body = body.substring(0, qIdx);
        final decoded = _base64Decode(body);
        final at2 = decoded.lastIndexOf('@');
        if (at2 >= 0) {
          final userInfo = decoded.substring(0, at2);
          final colonIdx = userInfo.indexOf(':');
          if (colonIdx >= 0) {
            method = userInfo.substring(0, colonIdx);
            password = userInfo.substring(colonIdx + 1);
          }
          (server, port) = _parseHostPort(decoded.substring(at2 + 1));
        }
      }

      return ProxyProfile(
        name: name ?? 'SS $server',
        protocol: 'shadowsocks',
        server: server,
        port: port,
        password: password,
        method: method,
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty &&
            password.isNotEmpty &&
            method.isNotEmpty &&
            _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'shadowsocks', server: '', rawUri: uri);
    }
  }

  // ── Trojan ────────────────────────────────────────────────────────────────
  // trojan://password@server:port?params#name
  static ProxyProfile _parseTrojan(String uri) {
    try {
      String body = uri.substring(9);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));

      final params = _extractQuery(body);
      if (params != null) body = body.substring(0, body.indexOf('?'));

      final atIdx = body.lastIndexOf('@');
      if (atIdx < 0) {
        return ProxyProfile(protocol: 'trojan', server: '', rawUri: uri);
      }

      final password = _safeDecodeComponent(body.substring(0, atIdx));
      final (server, port) = _parseHostPort(body.substring(atIdx + 1));
      final transport = (params?['type'] ?? 'tcp').toLowerCase();
      final security = (params?['security'] ?? 'tls').toLowerCase();
      final isReality = security == 'reality';
      final isWebTransport = transport == 'ws' ||
          transport == 'xhttp' ||
          transport == 'httpupgrade' ||
          transport == 'splithttp' ||
          transport == 'h2' ||
          transport == 'http';

      return ProxyProfile(
        name: name ?? 'Trojan $server',
        protocol: 'trojan',
        server: server,
        port: port,
        password: password,
        tls: security != 'none',
        sni: params?['sni'] ?? params?['peer'] ?? server,
        fingerprint: params?['fp'] ?? 'chrome',
        alpn: params?['alpn'] ?? 'h2,http/1.1',
        insecure: _parseBoolFlag(params?['allowInsecure'] ?? params?['insecure']),
        reality: isReality,
        realityPublicKey: params?['pbk'] ?? '',
        realityShortId: params?['sid'] ?? '',
        transport: transport,
        wsPath: isWebTransport ? (params?['path'] ?? '/') : '/',
        wsHost: isWebTransport ? (params?['host'] ?? '') : '',
        grpcServiceName:
            transport == 'grpc' ? (params?['serviceName'] ?? '') : '',
        rawUri: uri,
        isValid: server.isNotEmpty && password.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'trojan', server: '', rawUri: uri);
    }
  }

  // ── TUIC ──────────────────────────────────────────────────────────────────
  // tuic://uuid:password@server:port?params#name
  static ProxyProfile _parseTuic(String uri) {
    try {
      String body = uri.substring(7);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));

      final params = _extractQuery(body);
      if (params != null) body = body.substring(0, body.indexOf('?'));

      final atIdx = body.indexOf('@');
      if (atIdx < 0) {
        return ProxyProfile(protocol: 'tuic', server: '', rawUri: uri);
      }

      final userInfo = body.substring(0, atIdx);
      final colonIdx = userInfo.indexOf(':');
      final uuid = _safeDecodeComponent(
        colonIdx >= 0 ? userInfo.substring(0, colonIdx) : userInfo,
      );
      final password = colonIdx >= 0
          ? _safeDecodeComponent(userInfo.substring(colonIdx + 1))
          : '';
      final (server, port) = _parseHostPort(body.substring(atIdx + 1));

      return ProxyProfile(
        name: name ?? 'TUIC $server',
        protocol: 'tuic',
        server: server,
        port: port,
        uuid: uuid,
        password: password,
        tls: true,
        sni: params?['sni'] ?? server,
        alpn: params?['alpn'] ?? 'h3',
        insecure: _parseBoolFlag(
          params?['allow_insecure'] ??
              params?['allowInsecure'] ??
              params?['insecure'],
        ),
        congestionControl: params?['congestion_control'] ?? 'bbr',
        udpRelayMode: params?['udp_relay_mode'] ?? 'native',
        rawUri: uri,
        isValid: server.isNotEmpty && uuid.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'tuic', server: '', rawUri: uri);
    }
  }

  // ── VMess ─────────────────────────────────────────────────────────────────
  // vmess://BASE64(JSON)
  static ProxyProfile _parseVmess(String uri) {
    try {
      final encoded = uri.substring('vmess://'.length).split('#').first;
      final decoded = _base64Decode(encoded);
      if (decoded.isEmpty) {
        return ProxyProfile(protocol: 'vmess', server: '', rawUri: uri);
      }
      final j = jsonDecode(decoded) as Map<String, dynamic>;
      final server = j['add'] as String? ?? '';
      final port = int.tryParse((j['port'] ?? '443').toString()) ?? -1;
      final uuid = j['id'] as String? ?? '';
      final alterId = int.tryParse((j['aid'] ?? '0').toString()) ?? 0;
      final security =
          j['scy'] as String? ?? j['security'] as String? ?? 'auto';
      final net = (j['net'] as String? ?? 'tcp').toLowerCase();
      final host = j['host'] as String? ?? '';
      final path = j['path'] as String? ?? '/';
      final tlsStr = (j['tls'] as String? ?? '').toLowerCase();
      final tls = tlsStr == 'tls' || tlsStr == 'reality';
      final isReality = tlsStr == 'reality';
      final sni = j['sni'] as String? ?? '';
      final fp = j['fp'] as String? ?? 'chrome';
      final alpn = j['alpn'] as String? ?? '';
      final name = _safeDecodeComponent(j['ps'] as String? ?? 'VMess $server');
      final pbk = j['pbk'] as String? ?? '';
      final sid = j['sid'] as String? ?? '';
      final flow = j['flow'] as String? ?? '';
      final insecure = _parseBoolFlag(j['allowInsecure']?.toString() ??
          j['skip-cert-verify']?.toString());
      return ProxyProfile(
        name: name,
        protocol: 'vmess',
        server: server,
        port: port,
        uuid: uuid,
        alterId: alterId,
        security: security,
        tls: tls,
        sni: sni,
        fingerprint: fp,
        alpn: alpn,
        insecure: insecure,
        reality: isReality,
        realityPublicKey: pbk,
        realityShortId: sid,
        flow: flow,
        transport: net,
        wsPath: (net == 'ws' || net == 'h2' || net == 'httpupgrade' || net == 'xhttp')
            ? path
            : '/',
        wsHost: (net == 'ws' || net == 'h2' || net == 'httpupgrade' || net == 'xhttp')
            ? host
            : '',
        grpcServiceName: net == 'grpc' ? path : '',
        rawUri: uri,
        isValid: server.isNotEmpty && uuid.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'vmess', server: '', rawUri: uri);
    }
  }

  // ── Hysteria ──────────────────────────────────────────────────────────────
  // hysteria://server:port?upmbps=100&downmbps=100&auth=pass&insecure=1&peer=sni#name
  static ProxyProfile _parseHysteria(String uri) {
    try {
      String body = uri.substring('hysteria://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      final params = _extractQuery(body) ?? {};
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));
      final (server, port) = _parseHostPort(body);
      return ProxyProfile(
        name: name ?? 'Hysteria $server',
        protocol: 'hysteria',
        server: server,
        port: port,
        password: params['auth'] ?? params['auth_str'] ?? '',
        tls: true,
        sni: params['peer'] ?? params['sni'] ?? server,
        alpn: params['alpn'] ?? 'h3',
        insecure: _parseBoolFlag(params['insecure']),
        upMbps: int.tryParse(params['upmbps'] ?? '0') ?? 0,
        downMbps: int.tryParse(params['downmbps'] ?? '0') ?? 0,
        obfsPassword: params['obfsParam'] ?? params['obfs-password'] ?? '',
        rawUri: uri,
        isValid: server.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'hysteria', server: '', rawUri: uri);
    }
  }

  // ── Hysteria2 ─────────────────────────────────────────────────────────────
  // hy2://auth@server:port?sni=SNI&insecure=1&obfs=salamander&obfs-password=pass#name
  static ProxyProfile _parseHysteria2(String uri) {
    try {
      final isHy2 = uri.toLowerCase().startsWith('hy2://');
      final schemeLen = isHy2 ? 'hy2://'.length : 'hysteria2://'.length;
      String body = uri.substring(schemeLen);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      final params = _extractQuery(body) ?? {};
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));
      String password = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        password = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
      }
      if (hostPort.endsWith('/')) {
        hostPort = hostPort.substring(0, hostPort.length - 1);
      }
      final (server, port) = _parseHostPort(hostPort);
      return ProxyProfile(
        name: name ?? 'Hysteria2 $server',
        protocol: 'hysteria2',
        server: server,
        port: port,
        password: password,
        tls: true,
        sni: params['sni'] ?? params['peer'] ?? server,
        alpn: params['alpn'] ?? '',
        insecure: _parseBoolFlag(params['insecure'] ?? params['allowInsecure']),
        obfsPassword: params['obfs-password'] ?? params['obfsParam'] ?? '',
        rawUri: uri,
        isValid: server.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'hysteria2', server: '', rawUri: uri);
    }
  }

  // ── WireGuard ─────────────────────────────────────────────────────────────
  // Стандартный формат (Happ/Hiddify/v2rayN):
  //   wireguard://PRIVATE_KEY@server:port?publickey=...&address=10.0.0.2/32&mtu=1408&reserved=1,2,3#name
  // Legacy-формат:
  //   wireguard://server:port?private_key=...&pub=...&psk=...&addr=10.0.0.2/32&mtu=1408#name
  static ProxyProfile _parseWireGuard(String uri) {
    try {
      final isWg = uri.toLowerCase().startsWith('wg://');
      String body =
          uri.substring(isWg ? 'wg://'.length : 'wireguard://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      final params = _extractQuery(body) ?? {};
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));

      String privateKey = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        privateKey = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
      }
      if (privateKey.isEmpty) {
        privateKey = params['private_key'] ??
            params['privateKey'] ??
            params['secretkey'] ??
            '';
      }
      if (hostPort.endsWith('/')) {
        hostPort = hostPort.substring(0, hostPort.length - 1);
      }
      final (server, port) = _parseHostPort(hostPort, defaultPort: 51820);
      final peerPublicKey = params['publickey'] ??
          params['public_key'] ??
          params['pub'] ??
          params['peer_public_key'] ??
          '';
      final psk = params['presharedkey'] ??
          params['pre_shared_key'] ??
          params['psk'] ??
          '';
      final localAddr =
          params['address'] ?? params['addr'] ?? params['ip'] ?? '10.0.0.2/32';
      return ProxyProfile(
        name: name ?? 'WireGuard $server',
        protocol: 'wireguard',
        server: server,
        port: port,
        wgPrivateKey: privateKey,
        wgPeerPublicKey: peerPublicKey,
        wgPreSharedKey: psk,
        wgLocalAddresses: localAddr,
        wgMtu: int.tryParse(params['mtu'] ?? '1408') ?? 1408,
        wgReserved: params['reserved'] ?? '',
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty &&
            _isValidPort(port) &&
            privateKey.isNotEmpty &&
            peerPublicKey.isNotEmpty,
      );
    } catch (_) {
      return ProxyProfile(protocol: 'wireguard', server: '', rawUri: uri);
    }
  }

  // ── AmneziaWG ─────────────────────────────────────────────────────────────
  // Поддерживает оба формата:
  //   awg://PRIVATE_KEY@server:port?publickey=...&address=...&jc=...&jmin=...&jmax=...&s1=...&s2=...&h1=...&h2=...&h3=...&h4=...#name
  //   awg://server:port?private_key=...&pub=...&junk_packet_count=...#name
  static ProxyProfile _parseAmneziaWG(String uri) {
    try {
      String body = uri.substring('awg://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      final params = _extractQuery(body) ?? {};
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));

      String privateKey = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        privateKey = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
      }
      if (privateKey.isEmpty) {
        privateKey = params['private_key'] ??
            params['privateKey'] ??
            params['secretkey'] ??
            '';
      }
      if (hostPort.endsWith('/')) {
        hostPort = hostPort.substring(0, hostPort.length - 1);
      }
      final (server, port) = _parseHostPort(hostPort, defaultPort: 51820);
      final peerPublicKey = params['publickey'] ??
          params['public_key'] ??
          params['pub'] ??
          params['peer_public_key'] ??
          '';
      final psk = params['presharedkey'] ??
          params['pre_shared_key'] ??
          params['psk'] ??
          '';
      final localAddr =
          params['address'] ?? params['addr'] ?? params['ip'] ?? '10.0.0.2/32';

      int parseIntParam(List<String> keys) {
        for (final k in keys) {
          final v = params[k];
          if (v != null && v.isNotEmpty) {
            final parsed = int.tryParse(v);
            if (parsed != null) return parsed;
          }
        }
        return 0;
      }

      return ProxyProfile(
        name: name ?? 'AWG $server',
        protocol: 'awg',
        server: server,
        port: port,
        wgPrivateKey: privateKey,
        wgPeerPublicKey: peerPublicKey,
        wgPreSharedKey: psk,
        wgLocalAddresses: localAddr,
        wgMtu: int.tryParse(params['mtu'] ?? '1408') ?? 1408,
        wgReserved: params['reserved'] ?? '',
        wgJunkPacketCount: parseIntParam(const ['junk_packet_count', 'jc', 'Jc']),
        wgJunkPacketMinSize:
            parseIntParam(const ['junk_packet_min_size', 'jmin', 'Jmin']),
        wgJunkPacketMaxSize:
            parseIntParam(const ['junk_packet_max_size', 'jmax', 'Jmax']),
        wgInitPacketJunkSize:
            parseIntParam(const ['init_packet_junk_size', 's1', 'S1']),
        wgResponsePacketJunkSize:
            parseIntParam(const ['response_packet_junk_size', 's2', 'S2']),
        // WireGuard типы пакетов: H1=Init (1), H2=Response (2), H3=Underload/Cookie (3), H4=Transport (4)
        wgInitPacketMagicHeader:
            parseIntParam(const ['init_packet_magic_header', 'h1', 'H1']),
        wgResponsePacketMagicHeader:
            parseIntParam(const ['response_packet_magic_header', 'h2', 'H2']),
        wgUnderloadPacketMagicHeader:
            parseIntParam(const ['underload_packet_magic_header', 'h3', 'H3']),
        wgTransportPacketMagicHeader:
            parseIntParam(const ['transport_packet_magic_header', 'h4', 'H4']),
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty &&
            _isValidPort(port) &&
            privateKey.isNotEmpty &&
            peerPublicKey.isNotEmpty,
      );
    } catch (_) {
      return ProxyProfile(protocol: 'awg', server: '', rawUri: uri);
    }
  }

  // ── SOCKS5 ────────────────────────────────────────────────────────────────
  // socks5://[user:pass@]server:port[#name]
  static ProxyProfile _parseSocks(String uri) {
    try {
      final isSocks5 = uri.toLowerCase().startsWith('socks5://');
      String body =
          uri.substring(isSocks5 ? 'socks5://'.length : 'socks://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));
      String user = '';
      String password = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        final userInfo = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
        final colonIdx = userInfo.indexOf(':');
        if (colonIdx >= 0) {
          user = userInfo.substring(0, colonIdx);
          password = userInfo.substring(colonIdx + 1);
        } else {
          user = userInfo;
        }
      }
      final (server, port) = _parseHostPort(hostPort, defaultPort: 1080);
      return ProxyProfile(
        name: name ?? 'SOCKS5 $server',
        protocol: 'socks',
        server: server,
        port: port,
        user: user,
        password: password,
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'socks', server: '', rawUri: uri);
    }
  }

  // ── HTTP Proxy ────────────────────────────────────────────────────────────
  // http://user:pass@server:port[#name]
  static ProxyProfile _parseHttpProxy(String uri) {
    try {
      String body = uri.substring('http://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));
      String user = '';
      String password = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        final userInfo = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
        final colonIdx = userInfo.indexOf(':');
        if (colonIdx >= 0) {
          user = userInfo.substring(0, colonIdx);
          password = userInfo.substring(colonIdx + 1);
        } else {
          user = userInfo;
        }
      }
      if (hostPort.contains('/')) {
        hostPort = hostPort.substring(0, hostPort.indexOf('/'));
      }
      final (server, port) = _parseHostPort(hostPort, defaultPort: 8080);
      return ProxyProfile(
        name: name ?? 'HTTP $server:$port',
        protocol: 'http',
        server: server,
        port: port,
        user: user,
        password: password,
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'http', server: '', rawUri: uri);
    }
  }

  // ── SSH ───────────────────────────────────────────────────────────────────
  // ssh://[user[:password]@]server:port[?pk=BASE64(privateKey)&hka=algo][#name]
  static ProxyProfile _parseSsh(String uri) {
    try {
      String body = uri.substring('ssh://'.length);
      final name = _extractFragment(body);
      if (name != null) body = body.substring(0, body.lastIndexOf('#'));
      final params = _extractQuery(body) ?? {};
      if (body.contains('?')) body = body.substring(0, body.indexOf('?'));
      String user = 'root';
      String password = '';
      String hostPort = body;
      final atIdx = body.lastIndexOf('@');
      if (atIdx >= 0) {
        final userInfo = _safeDecodeComponent(body.substring(0, atIdx));
        hostPort = body.substring(atIdx + 1);
        final colonIdx = userInfo.indexOf(':');
        if (colonIdx >= 0) {
          user = userInfo.substring(0, colonIdx);
          password = userInfo.substring(colonIdx + 1);
        } else {
          user = userInfo;
        }
      }
      final (server, port) = _parseHostPort(hostPort, defaultPort: 22);
      final pk = params['pk'];
      return ProxyProfile(
        name: name ?? 'SSH $server',
        protocol: 'ssh',
        server: server,
        port: port,
        user: user,
        password: password,
        sshPrivateKey: pk != null ? _base64Decode(pk) : '',
        sshHostKeyAlgo: params['hka'] ?? '',
        tls: false,
        rawUri: uri,
        isValid: server.isNotEmpty && _isValidPort(port),
      );
    } catch (_) {
      return ProxyProfile(protocol: 'ssh', server: '', rawUri: uri);
    }
  }

  // ── Утилиты ───────────────────────────────────────────────────────────────

  static bool _isValidPort(int port) => port >= 1 && port <= 65535;

  static bool _parseBoolFlag(String? value) {
    if (value == null) return false;
    final lower = value.trim().toLowerCase();
    return lower == '1' || lower == 'true' || lower == 'yes';
  }

  static String _safeDecodeComponent(String input) {
    try {
      return Uri.decodeComponent(input);
    } catch (_) {
      return input;
    }
  }

  static (String server, int port) _parseHostPort(
    String hostPort, {
    int defaultPort = 443,
  }) {
    final cleaned = hostPort.trim();
    if (cleaned.startsWith('[')) {
      // IPv6: [::1]:port
      final close = cleaned.indexOf(']');
      if (close < 0) return ('', -1);
      final host = cleaned.substring(1, close).trim();
      final rest = cleaned.substring(close + 1);
      if (rest.isEmpty) return (host, defaultPort);
      if (!rest.startsWith(':')) return ('', -1);
      final port = int.tryParse(rest.substring(1)) ?? -1;
      return (host, _isValidPort(port) ? port : -1);
    }
    final colonIdx = cleaned.lastIndexOf(':');
    if (colonIdx < 0) return (cleaned, defaultPort);
    final server = cleaned.substring(0, colonIdx).trim();
    final port = int.tryParse(cleaned.substring(colonIdx + 1)) ?? -1;
    return (server, _isValidPort(port) ? port : -1);
  }

  static String? _extractFragment(String body) {
    final idx = body.lastIndexOf('#');
    if (idx < 0) return null;
    final decoded = _safeDecodeComponent(body.substring(idx + 1)).trim();
    return decoded.isEmpty ? null : decoded;
  }

  static Map<String, String>? _extractQuery(String body) {
    final idx = body.indexOf('?');
    if (idx < 0) return null;
    final qs = body.substring(idx + 1);
    final map = <String, String>{};
    for (final part in qs.split('&')) {
      final eq = part.indexOf('=');
      if (eq < 0) continue;
      final k = _safeDecodeComponent(part.substring(0, eq));
      final v = _safeDecodeComponent(part.substring(eq + 1));
      map[k] = v;
    }
    return map.isEmpty ? null : map;
  }

  static String _base64Decode(String input) {
    // Normalize: url-safe → standard + padding
    String s = input.replaceAll('-', '+').replaceAll('_', '/');
    while (s.length % 4 != 0) {
      s += '=';
    }
    try {
      return utf8.decode(base64.decode(s));
    } catch (_) {
      return '';
    }
  }
}
