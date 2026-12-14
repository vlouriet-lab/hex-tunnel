import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import '../models/proxy_profile.dart';
import 'uri_parser.dart';

/// Исключение при загрузке или разборе подписки.
class SubscriptionException implements Exception {
  final String message;
  const SubscriptionException(this.message);

  @override
  String toString() => message;
}

/// Метаданные подписки (стандарт Happ / Hiddify / Marzban / Remnawave / 3X-UI / v2rayN).
class SubscriptionMetadata {
  final String? profileTitle;
  final int? uploadBytes;
  final int? downloadBytes;
  final int? totalBytes;
  final int? expireTimestampSec;
  final int? updateIntervalHours;
  final String? webPageUrl;
  final String? supportUrl;
  final String? announce;

  const SubscriptionMetadata({
    this.profileTitle,
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireTimestampSec,
    this.updateIntervalHours,
    this.webPageUrl,
    this.supportUrl,
    this.announce,
  });

  bool get isEmpty =>
      profileTitle == null &&
      uploadBytes == null &&
      downloadBytes == null &&
      totalBytes == null &&
      expireTimestampSec == null &&
      updateIntervalHours == null &&
      webPageUrl == null &&
      supportUrl == null &&
      announce == null;

  SubscriptionMetadata mergeMissing(SubscriptionMetadata fallback) {
    return SubscriptionMetadata(
      profileTitle: profileTitle ?? fallback.profileTitle,
      uploadBytes: uploadBytes ?? fallback.uploadBytes,
      downloadBytes: downloadBytes ?? fallback.downloadBytes,
      totalBytes: totalBytes ?? fallback.totalBytes,
      expireTimestampSec: expireTimestampSec ?? fallback.expireTimestampSec,
      updateIntervalHours: updateIntervalHours ?? fallback.updateIntervalHours,
      webPageUrl: webPageUrl ?? fallback.webPageUrl,
      supportUrl: supportUrl ?? fallback.supportUrl,
      announce: announce ?? fallback.announce,
    );
  }
}

/// Результат загрузки и парсинга подписки.
class SubscriptionFetchResult {
  final String resolvedUrl;
  final List<ProxyProfile> profiles;
  final SubscriptionMetadata metadata;
  final String detectedFormat;

  const SubscriptionFetchResult({
    required this.resolvedUrl,
    required this.profiles,
    required this.metadata,
    required this.detectedFormat,
  });
}

/// Сервис работы с Happ-совместимыми подписками и ссылками с токеном.
///
/// Поддерживает:
/// - Схемы и deep links: `https://...`, `happ://add/...`, `hextunnel://import/...`,
///   `v2raytun://import/...`, `sub://<base64>`, `ssconf://<host/path>`
/// - Безопасную потоковую загрузку: HTTPS по умолчанию, запрет downgrade-редиректов
///   `https -> http`, защиту от SSRF на loopback/private IP, жёсткий лимит 5 МБ
/// - Заголовки Happ: `Subscription-Userinfo`, `Profile-Title` (plain / `base64:`),
///   `Profile-Update-Interval`, `Profile-Web-Page-Url`, `Support-Url`, `Announce`,
///   `Content-Disposition` + комментарии `#profile-title:` / `#subscription-userinfo:` в теле
/// - Форматы тела: URI-список, Base64/URL-safe Base64, Sing-box JSON (`outbounds` +
///   `endpoints`), Xray/V2Ray JSON, SIP008 (Outline) JSON, Clash/Mihomo YAML, HTML fallback
class SubscriptionService {
  static const int maxBodyBytes = 5 * 1024 * 1024; // 5 MB
  static const int maxRedirects = 5;
  static const Duration requestTimeout = Duration(seconds: 20);
  static const String primaryUserAgent = 'Happ/2.4.0 HexTunnel/2.1.0';
  static const String fallbackUserAgent = 'v2rayNG/1.9.16';

  final bool _allowPrivateAddresses;

  const SubscriptionService({
    @visibleForTesting bool allowPrivateAddresses = false,
  }) : _allowPrivateAddresses = allowPrivateAddresses;

  /// Проверяет, похожа ли строка на ссылку подписки или поддерживаемый deep link.
  static bool isSubscriptionLink(String input) {
    final t = input.trim();
    if (t.isEmpty) return false;
    // Если это прокси-ключ (например, http://user:pass@host:port), это не подписка
    if (UriParser.isSupported(t)) return false;
    final lower = t.toLowerCase();
    return lower.startsWith('https://') ||
        lower.startsWith('http://') ||
        lower.startsWith('happ://') ||
        lower.startsWith('hextunnel://') ||
        lower.startsWith('v2raytun://') ||
        lower.startsWith('sub://') ||
        lower.startsWith('ssconf://');
  }

  /// Нормализует входную ссылку/deep link в конечный HTTP(S) URL подписки.
  ///
  /// Может бросить [SubscriptionException] для неподдерживаемых схем (например `happ://crypt...`)
  /// или небезопасного `http://` при `allowInsecureHttp == false`.
  static String normalizeSubscriptionUrl(
    String rawInput, {
    bool allowInsecureHttp = false,
  }) {
    var trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      throw const SubscriptionException('Пустая ссылка подписки');
    }

    // Удаляем обрамляющие кавычки/угловые скобки при копировании из мессенджеров
    if ((trimmed.startsWith('<') && trimmed.endsWith('>')) ||
        (trimmed.startsWith('"') && trimmed.endsWith('"')) ||
        (trimmed.startsWith("'") && trimmed.endsWith("'"))) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }

    final lower = trimmed.toLowerCase();

    // Проприетарные зашифрованные ссылки Happ
    if (lower.startsWith('happ://crypt')) {
      throw const SubscriptionException(
        'Зашифрованные ссылки happ://crypt поддерживаются только самим приложением Happ. '
        'Скопируйте у провайдера обычную https:// ссылку подписки.',
      );
    }

    // happ://add/<url> | hextunnel://import/<url> | hextunnel://add/<url> | v2raytun://import/<url>
    String? unwrapped;
    for (final prefix in const [
      'happ://add/',
      'hextunnel://import/',
      'hextunnel://add/',
      'v2raytun://import/',
    ]) {
      if (lower.startsWith(prefix)) {
        unwrapped = trimmed.substring(prefix.length).trim();
        break;
      }
    }

    if (unwrapped == null &&
        (lower.startsWith('hextunnel://') ||
            lower.startsWith('happ://') ||
            lower.startsWith('v2raytun://'))) {
      final parsedDeep = Uri.tryParse(trimmed);
      final qUrl = parsedDeep?.queryParameters['url'] ??
          parsedDeep?.queryParameters['link'] ??
          parsedDeep?.queryParameters['sub'];
      if (qUrl != null && qUrl.trim().isNotEmpty) {
        unwrapped = qUrl.trim();
      }
    }

    if (unwrapped != null) {
      final decoded = _safeDecodeComponent(unwrapped);
      if (decoded.toLowerCase().startsWith('http://') ||
          decoded.toLowerCase().startsWith('https://') ||
          decoded.toLowerCase().startsWith('sub://') ||
          decoded.toLowerCase().startsWith('ssconf://')) {
        return normalizeSubscriptionUrl(
          decoded,
          allowInsecureHttp: allowInsecureHttp,
        );
      }
      if (unwrapped.toLowerCase().startsWith('http://') ||
          unwrapped.toLowerCase().startsWith('https://')) {
        return normalizeSubscriptionUrl(
          unwrapped,
          allowInsecureHttp: allowInsecureHttp,
        );
      }
      throw const SubscriptionException(
        'Не удалось извлечь URL подписки из deep-link',
      );
    }

    // sub://<base64>
    if (lower.startsWith('sub://')) {
      final payload = trimmed.substring('sub://'.length).split('#').first.trim();
      final decoded = _tryDecodeBase64Utf8(payload)?.trim() ?? '';
      if (decoded.isEmpty) {
        throw const SubscriptionException(
          'Некорректная Base64-ссылка sub://',
        );
      }
      return normalizeSubscriptionUrl(
        decoded,
        allowInsecureHttp: allowInsecureHttp,
      );
    }

    // ssconf://<host/path> -> https://<host/path> (Outline / SIP008)
    if (lower.startsWith('ssconf://')) {
      final rest = trimmed.substring('ssconf://'.length).trim();
      final withoutFragment = rest.split('#').first.trim();
      if (withoutFragment.isEmpty) {
        throw const SubscriptionException('Пустая ссылка ssconf://');
      }
      return normalizeSubscriptionUrl(
        'https://$withoutFragment',
        allowInsecureHttp: allowInsecureHttp,
      );
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      throw const SubscriptionException('Некорректный URL подписки');
    }

    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'http' && !allowInsecureHttp) {
      throw const SubscriptionException(
        'Для защиты токена подписки требуется HTTPS (https://). '
        'Незашифрованный HTTP запрещён по умолчанию.',
      );
    }
    if (scheme != 'https' && scheme != 'http') {
      throw SubscriptionException('Неподдерживаемая схема URL: $scheme://');
    }

    return uri.toString();
  }

  /// Загружает подписку по URL/deep link, парсит Happ-заголовки и все форматы ключей.
  Future<SubscriptionFetchResult> fetchSubscription(
    String rawUrlOrDeepLink, {
    bool allowInsecureHttp = false,
  }) async {
    final normalizedUrl = normalizeSubscriptionUrl(
      rawUrlOrDeepLink,
      allowInsecureHttp: allowInsecureHttp,
    );

    final primaryResp = await _httpGetSafe(
      Uri.parse(normalizedUrl),
      userAgent: primaryUserAgent,
      allowInsecureHttp: allowInsecureHttp,
    );

    final headerMeta = parseHeaders(primaryResp.headers);
    final parsed = parsePayload(
      primaryResp.body,
      contentType: primaryResp.contentType,
    );

    if (parsed.profiles.isNotEmpty) {
      return SubscriptionFetchResult(
        resolvedUrl: normalizedUrl,
        profiles: parsed.profiles,
        metadata: headerMeta.mergeMissing(parsed.inlineMetadata),
        detectedFormat: parsed.format,
      );
    }

    // Если панель отдала HTML-страницу (например, веб-кабинет) с встроенной ссылкой
    // подписки или не распознала Happ UA — делаем одну повторную попытку с v2rayNG UA.
    if (parsed.format == 'html' || primaryResp.contentType.contains('text/html')) {
      final retryResp = await _httpGetSafe(
        Uri.parse(normalizedUrl),
        userAgent: fallbackUserAgent,
        allowInsecureHttp: allowInsecureHttp,
      );
      final retryMeta = parseHeaders(retryResp.headers).mergeMissing(headerMeta);
      final retryParsed = parsePayload(
        retryResp.body,
        contentType: retryResp.contentType,
      );
      if (retryParsed.profiles.isNotEmpty) {
        return SubscriptionFetchResult(
          resolvedUrl: normalizedUrl,
          profiles: retryParsed.profiles,
          metadata: retryMeta.mergeMissing(retryParsed.inlineMetadata),
          detectedFormat: retryParsed.format,
        );
      }
    }

    throw const SubscriptionException(
      'Подписка загружена, но не содержит поддерживаемых VPN-ключей',
    );
  }

  /// Разбирает HTTP-заголовки подписки (Happ / Hiddify / Marzban / Remnawave / 3X-UI).
  static SubscriptionMetadata parseHeaders(Map<String, String> rawHeaders) {
    final headers = <String, String>{
      for (final entry in rawHeaders.entries)
        entry.key.toLowerCase().trim(): entry.value.trim(),
    };

    String? title = _decodeMetadataString(headers['profile-title']);
    if (title == null || title.isEmpty) {
      title = _extractFilenameFromContentDisposition(
        headers['content-disposition'],
      );
    }

    final userInfo = parseSubscriptionUserinfo(headers['subscription-userinfo']);

    int? updateIntervalHours;
    final rawInterval = headers['profile-update-interval'];
    if (rawInterval != null && rawInterval.isNotEmpty) {
      final parsed = int.tryParse(rawInterval.trim());
      if (parsed != null && parsed > 0) {
        updateIntervalHours = parsed.clamp(1, 720);
      }
    }

    final webPageUrl = _sanitizeExternalUrl(headers['profile-web-page-url']);
    final supportUrl = _sanitizeExternalUrl(
      headers['support-url'],
      allowTelegram: true,
    );
    final announce = _decodeMetadataString(headers['announce']);

    return SubscriptionMetadata(
      profileTitle: title,
      uploadBytes: userInfo.upload,
      downloadBytes: userInfo.download,
      totalBytes: userInfo.total,
      expireTimestampSec: userInfo.expire,
      updateIntervalHours: updateIntervalHours,
      webPageUrl: webPageUrl,
      supportUrl: supportUrl,
      announce: announce,
    );
  }

  /// Парсит строку `Subscription-Userinfo: upload=123; download=456; total=789; expire=1700000000`.
  static ({int? upload, int? download, int? total, int? expire})
      parseSubscriptionUserinfo(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return (upload: null, download: null, total: null, expire: null);
    }
    int? upload;
    int? download;
    int? total;
    int? expire;

    for (final segment in raw.split(';')) {
      final eq = segment.indexOf('=');
      if (eq < 0) continue;
      final key = segment.substring(0, eq).trim().toLowerCase();
      final valStr = segment.substring(eq + 1).trim();
      final parsed = int.tryParse(valStr) ?? double.tryParse(valStr)?.round();
      if (parsed == null || parsed < 0) continue;
      switch (key) {
        case 'upload':
          upload = parsed;
          break;
        case 'download':
          download = parsed;
          break;
        case 'total':
          total = parsed;
          break;
        case 'expire':
          expire = parsed;
          break;
      }
    }
    return (upload: upload, download: download, total: total, expire: expire);
  }

  /// Разбирает тело ответа подписки (любой формат) без сетевых вызовов.
  static ({
    List<ProxyProfile> profiles,
    SubscriptionMetadata inlineMetadata,
    String format,
  }) parsePayload(
    String rawBody, {
    String contentType = '',
  }) {
    final trimmed = rawBody.trim();
    if (trimmed.isEmpty) {
      return (
        profiles: const <ProxyProfile>[],
        inlineMetadata: const SubscriptionMetadata(),
        format: 'empty',
      );
    }

    // 1. JSON (Sing-box / Xray / V2Ray / SIP008 Outline)
    if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
      final jsonProfiles = _tryParseJsonPayload(trimmed);
      if (jsonProfiles != null) {
        return (
          profiles: _dedupeProfiles(jsonProfiles.profiles),
          inlineMetadata: const SubscriptionMetadata(),
          format: jsonProfiles.format,
        );
      }
    }

    // 2. Clash / Mihomo YAML
    if (_looksLikeClashYaml(trimmed)) {
      final yamlProfiles = _parseClashYaml(trimmed);
      if (yamlProfiles.isNotEmpty) {
        return (
          profiles: _dedupeProfiles(yamlProfiles),
          inlineMetadata: _parseInlineCommentMetadata(trimmed),
          format: 'clash-yaml',
        );
      }
    }

    // 3. Plain URI list (с поддержкой #profile-title: и #subscription-userinfo: комментариев)
    final inlineMeta = _parseInlineCommentMetadata(trimmed);
    final plainProfiles = _extractProfilesFromTextLines(trimmed);
    if (plainProfiles.isNotEmpty) {
      return (
        profiles: _dedupeProfiles(plainProfiles),
        inlineMetadata: inlineMeta,
        format: 'uri-list',
      );
    }

    // 4. Base64 / URL-safe Base64 декодирование (стандарт v2ray/Happ подписок)
    final decodedBase64 = _tryDecodeSubscriptionBase64(trimmed);
    if (decodedBase64 != null && decodedBase64.isNotEmpty) {
      // Base64 мог кодировать JSON или Clash YAML, либо список URI
      final nestedTrimmed = decodedBase64.trim();
      if (nestedTrimmed.startsWith('{') || nestedTrimmed.startsWith('[')) {
        final jsonProfiles = _tryParseJsonPayload(nestedTrimmed);
        if (jsonProfiles != null && jsonProfiles.profiles.isNotEmpty) {
          return (
            profiles: _dedupeProfiles(jsonProfiles.profiles),
            inlineMetadata: inlineMeta,
            format: 'base64+${jsonProfiles.format}',
          );
        }
      }
      if (_looksLikeClashYaml(nestedTrimmed)) {
        final yamlProfiles = _parseClashYaml(nestedTrimmed);
        if (yamlProfiles.isNotEmpty) {
          return (
            profiles: _dedupeProfiles(yamlProfiles),
            inlineMetadata:
                inlineMeta.mergeMissing(_parseInlineCommentMetadata(nestedTrimmed)),
            format: 'base64+clash-yaml',
          );
        }
      }
      final b64InlineMeta = _parseInlineCommentMetadata(nestedTrimmed);
      final b64Profiles = _extractProfilesFromTextLines(nestedTrimmed);
      if (b64Profiles.isNotEmpty) {
        return (
          profiles: _dedupeProfiles(b64Profiles),
          inlineMetadata: inlineMeta.mergeMissing(b64InlineMeta),
          format: 'base64-uri-list',
        );
      }
    }

    // 5. HTML landing-page fallback (извлекаем встроенные URI из HTML/JS)
    if (contentType.toLowerCase().contains('text/html') ||
        trimmed.toLowerCase().contains('<html') ||
        trimmed.toLowerCase().contains('<!doctype')) {
      final htmlProfiles = _extractProfilesFromHtml(trimmed);
      return (
        profiles: _dedupeProfiles(htmlProfiles),
        inlineMetadata: inlineMeta,
        format: 'html',
      );
    }

    return (
      profiles: const <ProxyProfile>[],
      inlineMetadata: inlineMeta,
      format: 'unknown',
    );
  }

  // ── Безопасная потоковая HTTP-загрузка ───────────────────────────────────

  Future<_SafeHttpResponse> _httpGetSafe(
    Uri initialUri, {
    required String userAgent,
    required bool allowInsecureHttp,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = requestTimeout
      ..idleTimeout = const Duration(seconds: 10)
      ..autoUncompress = true;

    try {
      var currentUri = initialUri;
      for (var hop = 0; hop <= maxRedirects; hop++) {
        await _assertSafeTargetHost(
          currentUri,
          allowInsecureHttp: allowInsecureHttp,
        );

        final request = await client.getUrl(currentUri).timeout(requestTimeout);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
        request.headers.set(HttpHeaders.acceptHeader, '*/*');

        final response = await request.close().timeout(requestTimeout);

        // Ручная обработка редиректов с запретом downgrade https -> http
        if (response.isRedirect &&
            (response.statusCode == 301 ||
                response.statusCode == 302 ||
                response.statusCode == 303 ||
                response.statusCode == 307 ||
                response.statusCode == 308)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          await response.drain<void>();
          if (location == null || location.trim().isEmpty) {
            throw const SubscriptionException('Пустой Location при редиректе');
          }
          final nextUri = currentUri.resolve(location.trim());
          if (currentUri.scheme.toLowerCase() == 'https' &&
              nextUri.scheme.toLowerCase() != 'https') {
            throw const SubscriptionException(
              'Заблокирован небезопасный редирект с HTTPS на HTTP',
            );
          }
          currentUri = nextUri;
          continue;
        }

        if (response.statusCode < 200 || response.statusCode >= 300) {
          await response.drain<void>();
          throw SubscriptionException('HTTP ${response.statusCode}');
        }

        // Потоковое чтение с жёстким лимитом размера (защита от OOM)
        final builder = BytesBuilder(copy: false);
        var totalBytes = 0;
        await for (final chunk in response.timeout(requestTimeout)) {
          totalBytes += chunk.length;
          if (totalBytes > maxBodyBytes) {
            throw SubscriptionException(
              'Ответ подписки превышает лимит ${maxBodyBytes ~/ (1024 * 1024)} МБ',
            );
          }
          builder.add(chunk);
        }

        final headers = <String, String>{};
        response.headers.forEach((name, values) {
          if (values.isNotEmpty) {
            headers[name.toLowerCase()] = values.join(', ');
          }
        });

        final contentType =
            response.headers.contentType?.mimeType.toLowerCase() ?? '';
        final body = utf8.decode(builder.takeBytes(), allowMalformed: true);

        return _SafeHttpResponse(
          statusCode: response.statusCode,
          headers: headers,
          contentType: contentType,
          body: body,
        );
      }

      throw const SubscriptionException('Слишком много редиректов (более 5)');
    } on SubscriptionException {
      rethrow;
    } on TimeoutException {
      throw const SubscriptionException('Таймаут загрузки подписки (20с)');
    } on SocketException catch (e) {
      throw SubscriptionException('Ошибка сети: ${e.message}');
    } on HandshakeException catch (e) {
      throw SubscriptionException('Ошибка TLS-сертификата: ${e.message}');
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _assertSafeTargetHost(
    Uri uri, {
    required bool allowInsecureHttp,
  }) async {
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && !(allowInsecureHttp && scheme == 'http')) {
      throw const SubscriptionException(
        'Требуется HTTPS-ссылка подписки',
      );
    }

    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty) {
      throw const SubscriptionException('Некорректный хост подписки');
    }

    if (_allowPrivateAddresses) return;

    if (host == 'localhost' || host.endsWith('.local') || host.endsWith('.internal')) {
      throw const SubscriptionException(
        'Заблокирован доступ к локальному хосту',
      );
    }

    final literalIp = InternetAddress.tryParse(host);
    if (literalIp != null) {
      if (_isRestrictedAddress(literalIp)) {
        throw const SubscriptionException(
          'Заблокирован доступ к локальному или приватному IP',
        );
      }
      return;
    }

    try {
      final resolved = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 6));
      if (resolved.isNotEmpty && resolved.every(_isRestrictedAddress)) {
        throw const SubscriptionException(
          'Домен подписки резолвится в локальный/приватный IP',
        );
      }
    } on SubscriptionException {
      rethrow;
    } catch (_) {
      // Если DNS-lookup временно недоступен — пусть штатный Socket/HttpClient обработает ошибку
    }
  }

  static bool _isRestrictedAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) return true;
    final raw = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4 && raw.length == 4) {
      final b0 = raw[0];
      final b1 = raw[1];
      if (b0 == 0 || b0 == 10 || b0 == 127) return true;
      if (b0 == 169 && b1 == 254) return true;
      if (b0 == 172 && b1 >= 16 && b1 <= 31) return true;
      if (b0 == 192 && b1 == 168) return true;
      if (b0 == 100 && b1 >= 64 && b1 <= 127) return true; // CGNAT 100.64/10
    } else if (addr.type == InternetAddressType.IPv6 && raw.length == 16) {
      final allZero = raw.every((b) => b == 0);
      if (allZero) return true;
      if ((raw[0] & 0xfe) == 0xfc) return true; // fc00::/7 ULA
      if (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80) return true; // fe80::/10
    }
    return false;
  }

  // ── Парсинг метаданных ───────────────────────────────────────────────────

  static SubscriptionMetadata _parseInlineCommentMetadata(String body) {
    final syntheticHeaders = <String, String>{};
    final lines = const LineSplitter().convert(body);
    final limit = lines.length < 30 ? lines.length : 30;
    for (var i = 0; i < limit; i++) {
      final line = lines[i].trim();
      if (!line.startsWith('#')) continue;
      final rest = line.substring(1).trim();
      final colon = rest.indexOf(':');
      if (colon <= 0) continue;
      final key = rest.substring(0, colon).trim().toLowerCase();
      final val = rest.substring(colon + 1).trim();
      if (val.isEmpty) continue;
      if (key == 'profile-title' ||
          key == 'subscription-userinfo' ||
          key == 'profile-update-interval' ||
          key == 'profile-web-page-url' ||
          key == 'support-url' ||
          key == 'announce') {
        syntheticHeaders[key] = val;
      }
    }
    if (syntheticHeaders.isEmpty) return const SubscriptionMetadata();
    return parseHeaders(syntheticHeaders);
  }

  static String? _decodeMetadataString(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.toLowerCase().startsWith('base64:')) {
      final decoded = _tryDecodeBase64Utf8(trimmed.substring(7).trim());
      if (decoded != null && decoded.trim().isNotEmpty) {
        return decoded.trim();
      }
    }
    final urlDecoded = _safeDecodeComponent(trimmed).trim();
    return urlDecoded.isEmpty ? null : urlDecoded;
  }

  static String? _extractFilenameFromContentDisposition(String? header) {
    if (header == null || header.trim().isEmpty) return null;
    final utf8Match =
        RegExp(r"filename\*\s*=\s*UTF-8''([^;\r\n]+)", caseSensitive: false)
            .firstMatch(header);
    if (utf8Match != null) {
      final val = _safeDecodeComponent(utf8Match.group(1)!.trim());
      if (val.isNotEmpty) return _stripFileExtension(val);
    }
    final plainMatch = RegExp(
      r'filename\s*=\s*"?([^";\r\n]+)"?',
      caseSensitive: false,
    ).firstMatch(header);
    if (plainMatch != null) {
      final val = _safeDecodeComponent(plainMatch.group(1)!.trim());
      if (val.isNotEmpty) return _stripFileExtension(val);
    }
    return null;
  }

  static String _stripFileExtension(String filename) {
    return filename.replaceFirst(
      RegExp(r'\.(txt|json|yaml|yml|conf|sub)$', caseSensitive: false),
      '',
    );
  }

  static String? _sanitizeExternalUrl(
    String? raw, {
    bool allowTelegram = false,
  }) {
    if (raw == null || raw.trim().isEmpty) return null;
    final uri = Uri.tryParse(raw.trim());
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'https' && uri.host.isNotEmpty) return uri.toString();
    if (allowTelegram && scheme == 'tg') return uri.toString();
    return null;
  }

  // ── Парсинг URI-строк и HTML ─────────────────────────────────────────────

  static List<ProxyProfile> _extractProfilesFromTextLines(String text) {
    final result = <ProxyProfile>[];
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#') || trimmed.startsWith('//')) {
        continue;
      }
      if (!UriParser.isSupported(trimmed)) continue;
      final profile = UriParser.parse(trimmed);
      if (profile.isValid) {
        result.add(profile);
      }
    }
    return result;
  }

  static List<ProxyProfile> _extractProfilesFromHtml(String html) {
    final unescaped = html
        .replaceAll('&amp;', '&')
        .replaceAll('&#38;', '&')
        .replaceAll('&quot;', '"');
    final pattern = RegExp(
      r'''(?:vless|vmess|trojan|ss|tuic|hysteria2?|hy2|wireguard|wg|awg|socks5?|ssh)://[^\s"'<>\\]+''',
      caseSensitive: false,
    );
    final result = <ProxyProfile>[];
    for (final match in pattern.allMatches(unescaped)) {
      final candidate = match.group(0)?.trim() ?? '';
      if (candidate.isEmpty || !UriParser.isSupported(candidate)) continue;
      final profile = UriParser.parse(candidate);
      if (profile.isValid) {
        result.add(profile);
      }
    }
    return result;
  }

  // ── Парсинг JSON (Sing-box / Xray / V2Ray / SIP008) ──────────────────────

  static ({List<ProxyProfile> profiles, String format})? _tryParseJsonPayload(
    String trimmed,
  ) {
    dynamic decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }

    if (decoded is Map) {
      final map = Map<String, dynamic>.from(decoded);

      // SIP008 / Outline: {"servers": [...]} или одиночный {"server", "server_port", "method", "password"}
      if (map['servers'] is List) {
        final profiles = <ProxyProfile>[];
        for (final entry in map['servers'] as List) {
          if (entry is Map) {
            final p = _parseSip008Server(Map<String, dynamic>.from(entry));
            if (p != null && p.isValid) profiles.add(p);
          }
        }
        return (profiles: profiles, format: 'sip008-json');
      }
      if (map.containsKey('server') &&
          map.containsKey('server_port') &&
          map.containsKey('method') &&
          map.containsKey('password') &&
          !map.containsKey('outbounds')) {
        final p = _parseSip008Server(map);
        if (p != null && p.isValid) {
          return (profiles: [p], format: 'sip008-json');
        }
      }

      // Sing-box JSON (outbounds + endpoints) или Xray/V2Ray JSON (outbounds)
      final outbounds = map['outbounds'];
      final endpoints = map['endpoints'];
      if (outbounds is List || endpoints is List) {
        final profiles = <ProxyProfile>[];
        var isXray = false;

        if (endpoints is List) {
          for (final item in endpoints) {
            if (item is Map) {
              final p = _parseSingBoxEndpoint(Map<String, dynamic>.from(item));
              if (p != null && p.isValid) profiles.add(p);
            }
          }
        }

        if (outbounds is List) {
          for (final item in outbounds) {
            if (item is! Map) continue;
            final ob = Map<String, dynamic>.from(item);
            if (ob.containsKey('protocol') && ob.containsKey('settings')) {
              isXray = true;
              profiles.addAll(_parseXrayOutbound(ob));
            } else if (ob.containsKey('type')) {
              final p = _parseSingBoxOutbound(ob);
              if (p != null && p.isValid) profiles.add(p);
            }
          }
        }

        return (
          profiles: profiles,
          format: isXray ? 'xray-json' : 'singbox-json',
        );
      }
    } else if (decoded is List) {
      // Массив объектов (например, список sing-box outbounds или SIP008 серверов)
      final profiles = <ProxyProfile>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final ob = Map<String, dynamic>.from(item);
        final p = ob.containsKey('type')
            ? _parseSingBoxOutbound(ob)
            : _parseSip008Server(ob);
        if (p != null && p.isValid) profiles.add(p);
      }
      if (profiles.isNotEmpty) {
        return (profiles: profiles, format: 'json-array');
      }
    }
    return null;
  }

  static ProxyProfile? _parseSip008Server(Map<String, dynamic> m) {
    final server = (m['server'] ?? '').toString().trim();
    final port = _asInt(m['server_port']) ?? -1;
    final method = (m['method'] ?? '').toString().trim();
    final password = (m['password'] ?? '').toString();
    final name = (m['remarks'] ?? m['name'] ?? 'SS $server').toString().trim();
    if (server.isEmpty || port < 1 || port > 65535 || method.isEmpty || password.isEmpty) {
      return null;
    }
    final userInfo = base64Url.encode(utf8.encode('$method:$password')).replaceAll('=', '');
    final rawUri = 'ss://$userInfo@$server:$port#${Uri.encodeComponent(name)}';
    return ProxyProfile(
      name: name,
      protocol: 'shadowsocks',
      server: server,
      port: port,
      method: method,
      password: password,
      tls: false,
      rawUri: rawUri,
      isValid: true,
    );
  }

  static ProxyProfile? _parseSingBoxEndpoint(Map<String, dynamic> ep) {
    final type = (ep['type'] ?? '').toString().toLowerCase().trim();
    if (type != 'wireguard' && type != 'awg') return null;

    final tag = (ep['tag'] ?? '').toString().trim();
    final privateKey = (ep['private_key'] ?? '').toString().trim();
    final rawAddresses = ep['address'] ?? ep['local_address'];
    final localAddresses = rawAddresses is List
        ? rawAddresses.map((e) => e.toString().trim()).where((s) => s.isNotEmpty).join(',')
        : (rawAddresses?.toString().trim() ?? '10.0.0.2/32');
    final mtu = _asInt(ep['mtu']) ?? 1408;

    String server = (ep['server'] ?? '').toString().trim();
    int port = _asInt(ep['server_port']) ?? 51820;
    String peerPublicKey = (ep['peer_public_key'] ?? '').toString().trim();
    String psk = (ep['pre_shared_key'] ?? '').toString().trim();
    String reserved = _reservedToString(ep['reserved']);

    final peers = ep['peers'];
    if (peers is List && peers.isNotEmpty && peers.first is Map) {
      final peer = Map<String, dynamic>.from(peers.first as Map);
      server = (peer['address'] ?? peer['server'] ?? server).toString().trim();
      port = _asInt(peer['port']) ?? _asInt(peer['server_port']) ?? port;
      peerPublicKey = (peer['public_key'] ?? peerPublicKey).toString().trim();
      psk = (peer['pre_shared_key'] ?? psk).toString().trim();
      if (reserved.isEmpty) {
        reserved = _reservedToString(peer['reserved']);
      }
    }

    if (server.isEmpty ||
        port < 1 ||
        port > 65535 ||
        privateKey.isEmpty ||
        peerPublicKey.isEmpty) {
      return null;
    }

    final amneziaMap = ep['amnezia'] is Map
        ? Map<String, dynamic>.from(ep['amnezia'] as Map)
        : ep;
    final jc = _asInt(amneziaMap['junk_packet_count']) ?? _asInt(amneziaMap['jc']) ?? 0;
    final jmin = _asInt(amneziaMap['junk_packet_min_size']) ?? _asInt(amneziaMap['jmin']) ?? 0;
    final jmax = _asInt(amneziaMap['junk_packet_max_size']) ?? _asInt(amneziaMap['jmax']) ?? 0;
    final s1 = _asInt(amneziaMap['init_packet_junk_size']) ?? _asInt(amneziaMap['s1']) ?? 0;
    final s2 = _asInt(amneziaMap['response_packet_junk_size']) ?? _asInt(amneziaMap['s2']) ?? 0;
    final h1 = _asInt(amneziaMap['init_packet_magic_header']) ?? _asInt(amneziaMap['h1']) ?? 0;
    final h2 = _asInt(amneziaMap['response_packet_magic_header']) ?? _asInt(amneziaMap['h2']) ?? 0;
    final h3 = _asInt(amneziaMap['underload_packet_magic_header']) ?? _asInt(amneziaMap['h3']) ?? 0;
    final h4 = _asInt(amneziaMap['transport_packet_magic_header']) ?? _asInt(amneziaMap['h4']) ?? 0;

    final isAwg = type == 'awg' || jc > 0 || s1 > 0 || h1 > 0;
    final scheme = isAwg ? 'awg' : 'wireguard';
    final name = tag.isNotEmpty ? tag : '${scheme.toUpperCase()} $server';
    final query = <String, String>{
      'publickey': peerPublicKey,
      'address': localAddresses,
      'mtu': '$mtu',
      if (psk.isNotEmpty) 'presharedkey': psk,
      if (reserved.isNotEmpty) 'reserved': reserved,
      if (jc > 0) 'jc': '$jc',
      if (jmin > 0) 'jmin': '$jmin',
      if (jmax > 0) 'jmax': '$jmax',
      if (s1 > 0) 's1': '$s1',
      if (s2 > 0) 's2': '$s2',
      if (h1 > 0) 'h1': '$h1',
      if (h2 > 0) 'h2': '$h2',
      if (h3 > 0) 'h3': '$h3',
      if (h4 > 0) 'h4': '$h4',
    };
    final rawUri =
        '$scheme://${Uri.encodeComponent(privateKey)}@$server:$port?${Uri(queryParameters: query).query}#${Uri.encodeComponent(name)}';

    return ProxyProfile(
      name: name,
      protocol: isAwg ? 'awg' : 'wireguard',
      server: server,
      port: port,
      wgPrivateKey: privateKey,
      wgPeerPublicKey: peerPublicKey,
      wgPreSharedKey: psk,
      wgLocalAddresses: localAddresses,
      wgMtu: mtu,
      wgReserved: reserved,
      wgJunkPacketCount: jc,
      wgJunkPacketMinSize: jmin,
      wgJunkPacketMaxSize: jmax,
      wgInitPacketJunkSize: s1,
      wgResponsePacketJunkSize: s2,
      wgInitPacketMagicHeader: h1,
      wgResponsePacketMagicHeader: h2,
      wgUnderloadPacketMagicHeader: h3,
      wgTransportPacketMagicHeader: h4,
      tls: false,
      rawUri: rawUri,
      isValid: true,
    );
  }

  static ProxyProfile? _parseSingBoxOutbound(Map<String, dynamic> ob) {
    final type = (ob['type'] ?? '').toString().toLowerCase().trim();
    // Пропускаем служебные outbounds sing-box
    if (type.isEmpty ||
        type == 'direct' ||
        type == 'block' ||
        type == 'dns' ||
        type == 'selector' ||
        type == 'urltest') {
      return null;
    }
    if (type == 'wireguard' || type == 'awg') {
      return _parseSingBoxEndpoint(ob);
    }

    final tag = (ob['tag'] ?? '').toString().trim();
    final server = (ob['server'] ?? '').toString().trim();
    final port = _asInt(ob['server_port']) ?? -1;
    if (server.isEmpty || port < 1 || port > 65535) return null;

    final tlsMap = ob['tls'] is Map
        ? Map<String, dynamic>.from(ob['tls'] as Map)
        : const <String, dynamic>{};
    final tlsEnabled = tlsMap['enabled'] == true;
    final sni = (tlsMap['server_name'] ?? '').toString().trim();
    final insecure = tlsMap['insecure'] == true;
    final alpnList = tlsMap['alpn'] is List
        ? (tlsMap['alpn'] as List).map((e) => e.toString().trim()).where((s) => s.isNotEmpty).join(',')
        : '';
    final utlsMap = tlsMap['utls'] is Map
        ? Map<String, dynamic>.from(tlsMap['utls'] as Map)
        : const <String, dynamic>{};
    final fp = (utlsMap['fingerprint'] ?? 'chrome').toString().trim();
    final realityMap = tlsMap['reality'] is Map
        ? Map<String, dynamic>.from(tlsMap['reality'] as Map)
        : const <String, dynamic>{};
    final realityEnabled = realityMap['enabled'] == true;
    final pbk = (realityMap['public_key'] ?? '').toString().trim();
    final sid = (realityMap['short_id'] ?? '').toString().trim();

    final transportMap = ob['transport'] is Map
        ? Map<String, dynamic>.from(ob['transport'] as Map)
        : const <String, dynamic>{};
    var transport = (transportMap['type'] ?? 'tcp').toString().toLowerCase().trim();
    if (transport == 'http') transport = 'h2';
    final wsPath = (transportMap['path'] ?? '/').toString();
    String wsHost = (transportMap['host'] ?? '').toString();
    if (transportMap['host'] is List && (transportMap['host'] as List).isNotEmpty) {
      wsHost = (transportMap['host'] as List).first.toString();
    }
    if (wsHost.isEmpty && transportMap['headers'] is Map) {
      final headers = Map<String, dynamic>.from(transportMap['headers'] as Map);
      wsHost = (headers['Host'] ?? headers['host'] ?? '').toString();
    }
    final grpcService = (transportMap['service_name'] ?? '').toString();

    final displayName = tag.isNotEmpty ? tag : '${type.toUpperCase()} $server';

    switch (type) {
      case 'vless':
        final uuid = (ob['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final flow = (ob['flow'] ?? '').toString().trim();
        final q = <String, String>{
          'type': transport,
          'security': realityEnabled ? 'reality' : (tlsEnabled ? 'tls' : 'none'),
          if (sni.isNotEmpty) 'sni': sni,
          if (fp.isNotEmpty) 'fp': fp,
          if (alpnList.isNotEmpty) 'alpn': alpnList,
          if (flow.isNotEmpty) 'flow': flow,
          if (insecure) 'allowInsecure': '1',
          if (realityEnabled && pbk.isNotEmpty) 'pbk': pbk,
          if (realityEnabled && sid.isNotEmpty) 'sid': sid,
          if (transport == 'ws' || transport == 'httpupgrade' || transport == 'xhttp') ...{
            'path': wsPath,
            if (wsHost.isNotEmpty) 'host': wsHost,
          },
          if (transport == 'grpc' && grpcService.isNotEmpty)
            'serviceName': grpcService,
        };
        final rawUri =
            'vless://${Uri.encodeComponent(uuid)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(displayName)}';
        return ProxyProfile(
          name: displayName,
          protocol: 'vless',
          server: server,
          port: port,
          uuid: uuid,
          flow: flow,
          tls: tlsEnabled || realityEnabled,
          sni: sni,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpnList,
          insecure: insecure,
          reality: realityEnabled,
          realityPublicKey: pbk,
          realityShortId: sid,
          transport: transport,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri: rawUri,
          isValid: true,
        );

      case 'trojan':
        final password = (ob['password'] ?? '').toString();
        if (password.isEmpty) return null;
        final q = <String, String>{
          'type': transport,
          'security': realityEnabled ? 'reality' : (tlsEnabled ? 'tls' : 'none'),
          if (sni.isNotEmpty) 'sni': sni,
          if (fp.isNotEmpty) 'fp': fp,
          if (alpnList.isNotEmpty) 'alpn': alpnList,
          if (insecure) 'allowInsecure': '1',
          if (realityEnabled && pbk.isNotEmpty) 'pbk': pbk,
          if (realityEnabled && sid.isNotEmpty) 'sid': sid,
          if (transport == 'ws' || transport == 'httpupgrade') ...{
            'path': wsPath,
            if (wsHost.isNotEmpty) 'host': wsHost,
          },
          if (transport == 'grpc' && grpcService.isNotEmpty)
            'serviceName': grpcService,
        };
        final rawUri =
            'trojan://${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(displayName)}';
        return ProxyProfile(
          name: displayName,
          protocol: 'trojan',
          server: server,
          port: port,
          password: password,
          tls: tlsMap.isEmpty ? true : (tlsEnabled || realityEnabled),
          sni: sni.isNotEmpty ? sni : server,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpnList,
          insecure: insecure,
          reality: realityEnabled,
          realityPublicKey: pbk,
          realityShortId: sid,
          transport: transport,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri: rawUri,
          isValid: true,
        );

      case 'shadowsocks':
        final method = (ob['method'] ?? '').toString().trim();
        final password = (ob['password'] ?? '').toString();
        if (method.isEmpty || password.isEmpty) return null;
        final userInfo =
            base64Url.encode(utf8.encode('$method:$password')).replaceAll('=', '');
        final rawUri =
            'ss://$userInfo@$server:$port#${Uri.encodeComponent(displayName)}';
        return ProxyProfile(
          name: displayName,
          protocol: 'shadowsocks',
          server: server,
          port: port,
          method: method,
          password: password,
          tls: false,
          rawUri: rawUri,
          isValid: true,
        );

      case 'vmess':
        final uuid = (ob['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final security = (ob['security'] ?? 'auto').toString();
        final alterId = _asInt(ob['alter_id']) ?? 0;
        final vmessJson = jsonEncode({
          'v': '2',
          'ps': displayName,
          'add': server,
          'port': port,
          'id': uuid,
          'aid': alterId,
          'scy': security,
          'net': transport,
          'host': wsHost,
          'path': transport == 'grpc' ? grpcService : wsPath,
          'tls': tlsEnabled ? 'tls' : '',
          'sni': sni,
          'fp': fp,
          'alpn': alpnList,
          if (insecure) 'allowInsecure': 1,
        });
        final rawUri = 'vmess://${base64Encode(utf8.encode(vmessJson))}';
        return ProxyProfile(
          name: displayName,
          protocol: 'vmess',
          server: server,
          port: port,
          uuid: uuid,
          alterId: alterId,
          security: security,
          tls: tlsEnabled,
          sni: sni,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpnList,
          insecure: insecure,
          transport: transport,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri: rawUri,
          isValid: true,
        );

      case 'hysteria2':
        final password = (ob['password'] ?? '').toString();
        final obfsMap = ob['obfs'] is Map
            ? Map<String, dynamic>.from(ob['obfs'] as Map)
            : const <String, dynamic>{};
        final obfsPass = (obfsMap['password'] ?? '').toString();
        final q = <String, String>{
          if (sni.isNotEmpty) 'sni': sni,
          if (alpnList.isNotEmpty) 'alpn': alpnList,
          if (insecure) 'insecure': '1',
          if (obfsPass.isNotEmpty) ...{
            'obfs': (obfsMap['type'] ?? 'salamander').toString(),
            'obfs-password': obfsPass,
          },
        };
        final rawUri =
            'hysteria2://${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(displayName)}';
        return ProxyProfile(
          name: displayName,
          protocol: 'hysteria2',
          server: server,
          port: port,
          password: password,
          tls: true,
          sni: sni.isNotEmpty ? sni : server,
          alpn: alpnList,
          insecure: insecure,
          obfsPassword: obfsPass,
          rawUri: rawUri,
          isValid: true,
        );

      case 'tuic':
        final uuid = (ob['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final password = (ob['password'] ?? '').toString();
        final cc = (ob['congestion_control'] ?? 'bbr').toString();
        final udpMode = (ob['udp_relay_mode'] ?? 'native').toString();
        final q = <String, String>{
          if (sni.isNotEmpty) 'sni': sni,
          if (alpnList.isNotEmpty) 'alpn': alpnList,
          'congestion_control': cc,
          'udp_relay_mode': udpMode,
          if (insecure) 'allow_insecure': '1',
        };
        final rawUri =
            'tuic://${Uri.encodeComponent(uuid)}:${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(displayName)}';
        return ProxyProfile(
          name: displayName,
          protocol: 'tuic',
          server: server,
          port: port,
          uuid: uuid,
          password: password,
          tls: true,
          sni: sni.isNotEmpty ? sni : server,
          alpn: alpnList.isNotEmpty ? alpnList : 'h3',
          insecure: insecure,
          congestionControl: cc,
          udpRelayMode: udpMode,
          rawUri: rawUri,
          isValid: true,
        );

      case 'socks':
        final user = (ob['username'] ?? '').toString();
        final pass = (ob['password'] ?? '').toString();
        final auth = user.isNotEmpty
            ? '${Uri.encodeComponent(user)}:${Uri.encodeComponent(pass)}@'
            : '';
        return ProxyProfile(
          name: displayName,
          protocol: 'socks',
          server: server,
          port: port,
          user: user,
          password: pass,
          tls: false,
          rawUri: 'socks5://$auth$server:$port#${Uri.encodeComponent(displayName)}',
          isValid: true,
        );

      default:
        return null;
    }
  }

  static List<ProxyProfile> _parseXrayOutbound(Map<String, dynamic> ob) {
    final protocol = (ob['protocol'] ?? '').toString().toLowerCase().trim();
    final tag = (ob['tag'] ?? '').toString().trim();
    final settings = ob['settings'] is Map
        ? Map<String, dynamic>.from(ob['settings'] as Map)
        : const <String, dynamic>{};
    final stream = ob['streamSettings'] is Map
        ? Map<String, dynamic>.from(ob['streamSettings'] as Map)
        : const <String, dynamic>{};

    final network = (stream['network'] ?? 'tcp').toString().toLowerCase();
    final security = (stream['security'] ?? 'none').toString().toLowerCase();
    final tlsSettings = stream['tlsSettings'] is Map
        ? Map<String, dynamic>.from(stream['tlsSettings'] as Map)
        : const <String, dynamic>{};
    final realitySettings = stream['realitySettings'] is Map
        ? Map<String, dynamic>.from(stream['realitySettings'] as Map)
        : const <String, dynamic>{};
    final wsSettings = stream['wsSettings'] is Map
        ? Map<String, dynamic>.from(stream['wsSettings'] as Map)
        : (stream['xhttpSettings'] is Map
            ? Map<String, dynamic>.from(stream['xhttpSettings'] as Map)
            : (stream['httpupgradeSettings'] is Map
                ? Map<String, dynamic>.from(stream['httpupgradeSettings'] as Map)
                : const <String, dynamic>{}));
    final grpcSettings = stream['grpcSettings'] is Map
        ? Map<String, dynamic>.from(stream['grpcSettings'] as Map)
        : const <String, dynamic>{};

    final isReality = security == 'reality';
    final isTls = security == 'tls' || isReality;
    final sni = (realitySettings['serverName'] ??
            tlsSettings['serverName'] ??
            '')
        .toString()
        .trim();
    final fp = (realitySettings['fingerprint'] ??
            tlsSettings['fingerprint'] ??
            'chrome')
        .toString()
        .trim();
    final insecure = tlsSettings['allowInsecure'] == true;
    final alpn = tlsSettings['alpn'] is List
        ? (tlsSettings['alpn'] as List).join(',')
        : '';
    final pbk = (realitySettings['publicKey'] ?? '').toString().trim();
    final sid = (realitySettings['shortId'] ?? '').toString().trim();
    final wsPath = (wsSettings['path'] ?? '/').toString();
    String wsHost = (wsSettings['host'] ?? '').toString();
    if (wsHost.isEmpty && wsSettings['headers'] is Map) {
      final h = Map<String, dynamic>.from(wsSettings['headers'] as Map);
      wsHost = (h['Host'] ?? h['host'] ?? '').toString();
    }
    final grpcService = (grpcSettings['serviceName'] ?? '').toString();

    final results = <ProxyProfile>[];
    if ((protocol == 'vless' || protocol == 'vmess') && settings['vnext'] is List) {
      for (final rawNode in settings['vnext'] as List) {
        if (rawNode is! Map) continue;
        final node = Map<String, dynamic>.from(rawNode);
        final server = (node['address'] ?? '').toString().trim();
        final port = _asInt(node['port']) ?? -1;
        final users = node['users'];
        if (server.isEmpty || port < 1 || port > 65535 || users is! List || users.isEmpty) {
          continue;
        }
        final user = Map<String, dynamic>.from(users.first as Map);
        final uuid = (user['id'] ?? '').toString().trim();
        if (uuid.isEmpty) continue;
        final flow = (user['flow'] ?? '').toString().trim();
        final name = tag.isNotEmpty ? tag : '${protocol.toUpperCase()} $server';
        if (protocol == 'vless') {
          final q = <String, String>{
            'type': network,
            'security': security,
            if (sni.isNotEmpty) 'sni': sni,
            if (fp.isNotEmpty) 'fp': fp,
            if (alpn.isNotEmpty) 'alpn': alpn,
            if (flow.isNotEmpty) 'flow': flow,
            if (insecure) 'allowInsecure': '1',
            if (isReality && pbk.isNotEmpty) 'pbk': pbk,
            if (isReality && sid.isNotEmpty) 'sid': sid,
            if (network == 'ws' || network == 'xhttp' || network == 'httpupgrade') ...{
              'path': wsPath,
              if (wsHost.isNotEmpty) 'host': wsHost,
            },
            if (network == 'grpc' && grpcService.isNotEmpty)
              'serviceName': grpcService,
          };
          final rawUri =
              'vless://${Uri.encodeComponent(uuid)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}';
          results.add(ProxyProfile(
            name: name,
            protocol: 'vless',
            server: server,
            port: port,
            uuid: uuid,
            flow: flow,
            tls: isTls,
            sni: sni,
            fingerprint: fp.isNotEmpty ? fp : 'chrome',
            alpn: alpn,
            insecure: insecure,
            reality: isReality,
            realityPublicKey: pbk,
            realityShortId: sid,
            transport: network,
            wsPath: wsPath,
            wsHost: wsHost,
            grpcServiceName: grpcService,
            rawUri: rawUri,
            isValid: true,
          ));
        } else {
          final scy = (user['security'] ?? 'auto').toString();
          final aid = _asInt(user['alterId']) ?? 0;
          final payload = jsonEncode({
            'v': '2',
            'ps': name,
            'add': server,
            'port': port,
            'id': uuid,
            'aid': aid,
            'scy': scy,
            'net': network,
            'host': wsHost,
            'path': network == 'grpc' ? grpcService : wsPath,
            'tls': isTls ? 'tls' : '',
            'sni': sni,
            'fp': fp,
            'alpn': alpn,
          });
          results.add(ProxyProfile(
            name: name,
            protocol: 'vmess',
            server: server,
            port: port,
            uuid: uuid,
            alterId: aid,
            security: scy,
            tls: isTls,
            sni: sni,
            fingerprint: fp.isNotEmpty ? fp : 'chrome',
            alpn: alpn,
            insecure: insecure,
            transport: network,
            wsPath: wsPath,
            wsHost: wsHost,
            grpcServiceName: grpcService,
            rawUri: 'vmess://${base64Encode(utf8.encode(payload))}',
            isValid: true,
          ));
        }
      }
    } else if ((protocol == 'trojan' || protocol == 'shadowsocks') &&
        settings['servers'] is List) {
      for (final rawNode in settings['servers'] as List) {
        if (rawNode is! Map) continue;
        final node = Map<String, dynamic>.from(rawNode);
        final server = (node['address'] ?? '').toString().trim();
        final port = _asInt(node['port']) ?? -1;
        final password = (node['password'] ?? '').toString();
        if (server.isEmpty || port < 1 || port > 65535 || password.isEmpty) {
          continue;
        }
        final name = tag.isNotEmpty ? tag : '${protocol.toUpperCase()} $server';
        if (protocol == 'trojan') {
          final q = <String, String>{
            'type': network,
            if (sni.isNotEmpty) 'sni': sni,
            if (fp.isNotEmpty) 'fp': fp,
            if (insecure) 'allowInsecure': '1',
          };
          results.add(ProxyProfile(
            name: name,
            protocol: 'trojan',
            server: server,
            port: port,
            password: password,
            tls: true,
            sni: sni.isNotEmpty ? sni : server,
            fingerprint: fp.isNotEmpty ? fp : 'chrome',
            alpn: alpn,
            insecure: insecure,
            transport: network,
            wsPath: wsPath,
            wsHost: wsHost,
            grpcServiceName: grpcService,
            rawUri:
                'trojan://${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
            isValid: true,
          ));
        } else {
          final method = (node['method'] ?? '').toString().trim();
          if (method.isEmpty) continue;
          final userInfo = base64Url
              .encode(utf8.encode('$method:$password'))
              .replaceAll('=', '');
          results.add(ProxyProfile(
            name: name,
            protocol: 'shadowsocks',
            server: server,
            port: port,
            method: method,
            password: password,
            tls: false,
            rawUri: 'ss://$userInfo@$server:$port#${Uri.encodeComponent(name)}',
            isValid: true,
          ));
        }
      }
    }
    return results;
  }

  // ── Парсинг Clash / Mihomo YAML ──────────────────────────────────────────

  static bool _looksLikeClashYaml(String body) {
    return RegExp(r'^proxies\s*:', multiLine: true).hasMatch(body);
  }

  /// Полноценный разбор секции `proxies:` из Clash/Mihomo YAML (поддерживает
  /// flow-style `{...}`, block-style с вложенными `reality-opts`, `ws-opts`,
  /// `grpc-opts`, `headers`, `amnezia-wg-option`, списками `alpn` и `reserved`).
  static List<ProxyProfile> _parseClashYaml(String yamlText) {
    final lines = const LineSplitter().convert(yamlText);
    var inProxies = false;
    var proxiesIndent = -1;
    final rawBlocks = <List<String>>[];
    List<String>? currentBlock;
    var itemIndent = -1;

    for (final rawLine in lines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;

      final indent = rawLine.length - rawLine.trimLeft().length;

      if (!inProxies) {
        if (RegExp(r'^proxies\s*:').hasMatch(trimmed)) {
          inProxies = true;
          proxiesIndent = indent;
        }
        continue;
      }

      // Выход из секции proxies при появлении нового top-level ключа
      if (indent <= proxiesIndent && !trimmed.startsWith('-')) {
        break;
      }

      if (trimmed.startsWith('-')) {
        if (itemIndent < 0 || indent <= itemIndent) {
          itemIndent = indent;
          if (currentBlock != null) rawBlocks.add(currentBlock);
          currentBlock = [rawLine];
          continue;
        }
      }

      currentBlock?.add(rawLine);
    }
    if (currentBlock != null) rawBlocks.add(currentBlock);

    final profiles = <ProxyProfile>[];
    for (final block in rawBlocks) {
      final map = _parseClashProxyBlock(block);
      if (map.isEmpty) continue;
      final profile = _clashMapToProfile(map);
      if (profile != null && profile.isValid) {
        profiles.add(profile);
      }
    }
    return profiles;
  }

  static Map<String, dynamic> _parseClashProxyBlock(List<String> blockLines) {
    final firstTrimmed = blockLines.first.trim();
    final afterDash = firstTrimmed.substring(1).trim();

    // Flow-style: - { name: ..., type: vless, server: ..., reality-opts: { public-key: ... } }
    if (afterDash.startsWith('{')) {
      final combined = blockLines.map((l) => l.trim()).join(' ');
      final start = combined.indexOf('{');
      final end = combined.lastIndexOf('}');
      if (start >= 0 && end > start) {
        return _parseYamlFlowObject(combined.substring(start + 1, end));
      }
    }

    // Block-style YAML с поддержкой 2 уровней вложенности (например, ws-opts -> headers -> Host)
    final root = <String, dynamic>{};
    final stack = <({int indent, Map<String, dynamic> map})>[
      (indent: -1, map: root),
    ];
    String? pendingListKey;
    int pendingListIndent = -1;

    for (var i = 0; i < blockLines.length; i++) {
      var line = blockLines[i];
      var indent = line.length - line.trimLeft().length;
      var content = line.trim();
      if (content.isEmpty || content.startsWith('#')) continue;

      if (i == 0 && content.startsWith('-')) {
        content = content.substring(1).trim();
        indent += 2;
      } else if (content.startsWith('- ') && pendingListKey != null && indent >= pendingListIndent) {
        final target = stack.last.map;
        final list = (target[pendingListKey] as List<String>?) ?? <String>[];
        list.add(_unquoteYaml(content.substring(2).trim()));
        target[pendingListKey] = list;
        continue;
      }

      pendingListKey = null;
      pendingListIndent = -1;

      while (stack.length > 1 && indent <= stack.last.indent) {
        stack.removeLast();
      }

      final colon = _findYamlColon(content);
      if (colon <= 0) continue;

      final key = _unquoteYaml(content.substring(0, colon).trim());
      final rawVal = _stripInlineYamlComment(content.substring(colon + 1).trim());

      if (rawVal.isEmpty) {
        // Может быть вложенный объект или список — проверяем следующую значимую строку
        final nextContent = _peekNextNonEmpty(blockLines, i + 1);
        if (nextContent != null && nextContent.trimLeft().startsWith('- ')) {
          stack.last.map[key] = <String>[];
          pendingListKey = key;
          pendingListIndent = indent;
        } else {
          final child = <String, dynamic>{};
          stack.last.map[key] = child;
          stack.add((indent: indent, map: child));
        }
      } else if (rawVal.startsWith('{') && rawVal.endsWith('}')) {
        stack.last.map[key] =
            _parseYamlFlowObject(rawVal.substring(1, rawVal.length - 1));
      } else if (rawVal.startsWith('[') && rawVal.endsWith(']')) {
        stack.last.map[key] = _splitFlowItems(
          rawVal.substring(1, rawVal.length - 1),
        ).map(_unquoteYaml).where((s) => s.isNotEmpty).toList();
      } else {
        stack.last.map[key] = _unquoteYaml(rawVal);
      }
    }

    return root;
  }

  static String? _peekNextNonEmpty(List<String> lines, int start) {
    for (var i = start; i < lines.length; i++) {
      final t = lines[i].trim();
      if (t.isNotEmpty && !t.startsWith('#')) return lines[i];
    }
    return null;
  }

  static Map<String, dynamic> _parseYamlFlowObject(String inner) {
    final map = <String, dynamic>{};
    for (final item in _splitFlowItems(inner)) {
      final colon = _findYamlColon(item);
      if (colon <= 0) continue;
      final key = _unquoteYaml(item.substring(0, colon).trim());
      final val = item.substring(colon + 1).trim();
      if (val.startsWith('{') && val.endsWith('}')) {
        map[key] = _parseYamlFlowObject(val.substring(1, val.length - 1));
      } else if (val.startsWith('[') && val.endsWith(']')) {
        map[key] = _splitFlowItems(val.substring(1, val.length - 1))
            .map(_unquoteYaml)
            .where((s) => s.isNotEmpty)
            .toList();
      } else {
        map[key] = _unquoteYaml(val);
      }
    }
    return map;
  }

  static List<String> _splitFlowItems(String input) {
    final items = <String>[];
    final buf = StringBuffer();
    var braceDepth = 0;
    var bracketDepth = 0;
    String? quote;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (quote != null) {
        buf.write(ch);
        if (ch == quote && (i == 0 || input[i - 1] != r'\')) {
          quote = null;
        }
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
        buf.write(ch);
      } else if (ch == '{') {
        braceDepth++;
        buf.write(ch);
      } else if (ch == '}') {
        braceDepth--;
        buf.write(ch);
      } else if (ch == '[') {
        bracketDepth++;
        buf.write(ch);
      } else if (ch == ']') {
        bracketDepth--;
        buf.write(ch);
      } else if (ch == ',' && braceDepth == 0 && bracketDepth == 0) {
        final token = buf.toString().trim();
        if (token.isNotEmpty) items.add(token);
        buf.clear();
      } else {
        buf.write(ch);
      }
    }
    final last = buf.toString().trim();
    if (last.isNotEmpty) items.add(last);
    return items;
  }

  static int _findYamlColon(String s) {
    String? quote;
    for (var i = 0; i < s.length; i++) {
      final ch = s[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
        continue;
      }
      if (ch == ':' && (i + 1 == s.length || s[i + 1] == ' ' || s[i + 1] == '\t')) {
        return i;
      }
    }
    return -1;
  }

  static String _stripInlineYamlComment(String val) {
    String? quote;
    for (var i = 0; i < val.length; i++) {
      final ch = val[i];
      if (quote != null) {
        if (ch == quote) quote = null;
        continue;
      }
      if (ch == '"' || ch == "'") {
        quote = ch;
        continue;
      }
      if (ch == '#' && (i == 0 || val[i - 1] == ' ' || val[i - 1] == '\t')) {
        return val.substring(0, i).trim();
      }
    }
    return val;
  }

  static String _unquoteYaml(String s) {
    final t = s.trim();
    if (t.length >= 2 &&
        ((t.startsWith('"') && t.endsWith('"')) ||
            (t.startsWith("'") && t.endsWith("'")))) {
      return t.substring(1, t.length - 1);
    }
    return t;
  }

  static ProxyProfile? _clashMapToProfile(Map<String, dynamic> m) {
    final type = (m['type'] ?? '').toString().toLowerCase().trim();
    final server = (m['server'] ?? '').toString().trim();
    final port = _asInt(m['port']) ?? -1;
    final name = (m['name'] ?? '${type.toUpperCase()} $server').toString().trim();
    if (server.isEmpty || port < 1 || port > 65535) return null;

    final sni = (m['servername'] ?? m['sni'] ?? '').toString().trim();
    final fp = (m['client-fingerprint'] ?? m['fingerprint'] ?? 'chrome').toString().trim();
    final insecure = _asBool(m['skip-cert-verify']);
    final alpn = m['alpn'] is List
        ? (m['alpn'] as List).map((e) => e.toString().trim()).where((s) => s.isNotEmpty).join(',')
        : (m['alpn'] ?? '').toString().trim();
    final network = (m['network'] ?? 'tcp').toString().toLowerCase().trim();

    final wsOpts = m['ws-opts'] is Map
        ? Map<String, dynamic>.from(m['ws-opts'] as Map)
        : const <String, dynamic>{};
    final wsPath = (wsOpts['path'] ?? m['ws-path'] ?? '/').toString();
    String wsHost = '';
    if (wsOpts['headers'] is Map) {
      final h = Map<String, dynamic>.from(wsOpts['headers'] as Map);
      wsHost = (h['Host'] ?? h['host'] ?? '').toString();
    } else if (m['ws-headers'] is Map) {
      final h = Map<String, dynamic>.from(m['ws-headers'] as Map);
      wsHost = (h['Host'] ?? h['host'] ?? '').toString();
    }

    final grpcOpts = m['grpc-opts'] is Map
        ? Map<String, dynamic>.from(m['grpc-opts'] as Map)
        : const <String, dynamic>{};
    final grpcService = (grpcOpts['grpc-service-name'] ?? '').toString();

    final realityOpts = m['reality-opts'] is Map
        ? Map<String, dynamic>.from(m['reality-opts'] as Map)
        : const <String, dynamic>{};
    final pbk = (realityOpts['public-key'] ?? '').toString().trim();
    final sid = (realityOpts['short-id'] ?? '').toString().trim();
    final isReality = pbk.isNotEmpty;

    switch (type) {
      case 'vless':
        final uuid = (m['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final tlsEnabled = _asBool(m['tls']) || isReality;
        final flow = (m['flow'] ?? '').toString().trim();
        final q = <String, String>{
          'type': network,
          'security': isReality ? 'reality' : (tlsEnabled ? 'tls' : 'none'),
          if (sni.isNotEmpty) 'sni': sni,
          if (fp.isNotEmpty) 'fp': fp,
          if (alpn.isNotEmpty) 'alpn': alpn,
          if (flow.isNotEmpty) 'flow': flow,
          if (insecure) 'allowInsecure': '1',
          if (isReality) 'pbk': pbk,
          if (isReality && sid.isNotEmpty) 'sid': sid,
          if (network == 'ws' || network == 'httpupgrade' || network == 'xhttp') ...{
            'path': wsPath,
            if (wsHost.isNotEmpty) 'host': wsHost,
          },
          if (network == 'grpc' && grpcService.isNotEmpty)
            'serviceName': grpcService,
        };
        return ProxyProfile(
          name: name,
          protocol: 'vless',
          server: server,
          port: port,
          uuid: uuid,
          flow: flow,
          tls: tlsEnabled,
          sni: sni,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpn,
          insecure: insecure,
          reality: isReality,
          realityPublicKey: pbk,
          realityShortId: sid,
          transport: network,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri:
              'vless://${Uri.encodeComponent(uuid)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      case 'trojan':
        final password = (m['password'] ?? '').toString();
        if (password.isEmpty) return null;
        final q = <String, String>{
          'type': network,
          if (sni.isNotEmpty) 'sni': sni,
          if (fp.isNotEmpty) 'fp': fp,
          if (alpn.isNotEmpty) 'alpn': alpn,
          if (insecure) 'allowInsecure': '1',
          if (isReality) ...{
            'security': 'reality',
            'pbk': pbk,
            if (sid.isNotEmpty) 'sid': sid,
          },
          if (network == 'ws') ...{
            'path': wsPath,
            if (wsHost.isNotEmpty) 'host': wsHost,
          },
          if (network == 'grpc' && grpcService.isNotEmpty)
            'serviceName': grpcService,
        };
        return ProxyProfile(
          name: name,
          protocol: 'trojan',
          server: server,
          port: port,
          password: password,
          tls: true,
          sni: sni.isNotEmpty ? sni : server,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpn.isNotEmpty ? alpn : 'h2,http/1.1',
          insecure: insecure,
          reality: isReality,
          realityPublicKey: pbk,
          realityShortId: sid,
          transport: network,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri:
              'trojan://${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      case 'ss':
      case 'shadowsocks':
        final cipher = (m['cipher'] ?? m['method'] ?? '').toString().trim();
        final password = (m['password'] ?? '').toString();
        if (cipher.isEmpty || password.isEmpty) return null;
        final userInfo = base64Url
            .encode(utf8.encode('$cipher:$password'))
            .replaceAll('=', '');
        return ProxyProfile(
          name: name,
          protocol: 'shadowsocks',
          server: server,
          port: port,
          method: cipher,
          password: password,
          tls: false,
          rawUri: 'ss://$userInfo@$server:$port#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      case 'vmess':
        final uuid = (m['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final tlsEnabled = _asBool(m['tls']);
        final alterId = _asInt(m['alterId']) ?? 0;
        final cipher = (m['cipher'] ?? 'auto').toString();
        final payload = jsonEncode({
          'v': '2',
          'ps': name,
          'add': server,
          'port': port,
          'id': uuid,
          'aid': alterId,
          'scy': cipher,
          'net': network,
          'host': wsHost,
          'path': network == 'grpc' ? grpcService : wsPath,
          'tls': tlsEnabled ? 'tls' : '',
          'sni': sni,
          'fp': fp,
          'alpn': alpn,
          if (insecure) 'allowInsecure': 1,
        });
        return ProxyProfile(
          name: name,
          protocol: 'vmess',
          server: server,
          port: port,
          uuid: uuid,
          alterId: alterId,
          security: cipher,
          tls: tlsEnabled,
          sni: sni,
          fingerprint: fp.isNotEmpty ? fp : 'chrome',
          alpn: alpn,
          insecure: insecure,
          transport: network,
          wsPath: wsPath,
          wsHost: wsHost,
          grpcServiceName: grpcService,
          rawUri: 'vmess://${base64Encode(utf8.encode(payload))}',
          isValid: true,
        );

      case 'hysteria2':
      case 'hy2':
        final password = (m['password'] ?? m['auth'] ?? '').toString();
        final obfsPass = (m['obfs-password'] ?? '').toString();
        final q = <String, String>{
          if (sni.isNotEmpty) 'sni': sni,
          if (alpn.isNotEmpty) 'alpn': alpn,
          if (insecure) 'insecure': '1',
          if (obfsPass.isNotEmpty) ...{
            'obfs': (m['obfs'] ?? 'salamander').toString(),
            'obfs-password': obfsPass,
          },
        };
        return ProxyProfile(
          name: name,
          protocol: 'hysteria2',
          server: server,
          port: port,
          password: password,
          tls: true,
          sni: sni.isNotEmpty ? sni : server,
          alpn: alpn,
          insecure: insecure,
          obfsPassword: obfsPass,
          rawUri:
              'hysteria2://${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      case 'tuic':
        final uuid = (m['uuid'] ?? '').toString().trim();
        if (uuid.isEmpty) return null;
        final password = (m['password'] ?? '').toString();
        final cc = (m['congestion-controller'] ?? 'bbr').toString();
        final udpMode = (m['udp-relay-mode'] ?? 'native').toString();
        final q = <String, String>{
          if (sni.isNotEmpty) 'sni': sni,
          if (alpn.isNotEmpty) 'alpn': alpn,
          'congestion_control': cc,
          'udp_relay_mode': udpMode,
          if (insecure) 'allow_insecure': '1',
        };
        return ProxyProfile(
          name: name,
          protocol: 'tuic',
          server: server,
          port: port,
          uuid: uuid,
          password: password,
          tls: true,
          sni: sni.isNotEmpty ? sni : server,
          alpn: alpn.isNotEmpty ? alpn : 'h3',
          insecure: insecure,
          congestionControl: cc,
          udpRelayMode: udpMode,
          rawUri:
              'tuic://${Uri.encodeComponent(uuid)}:${Uri.encodeComponent(password)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      case 'wireguard':
        final privateKey = (m['private-key'] ?? '').toString().trim();
        final publicKey = (m['public-key'] ?? '').toString().trim();
        if (privateKey.isEmpty || publicKey.isEmpty) return null;
        final psk = (m['pre-shared-key'] ?? '').toString().trim();
        final ip = (m['ip'] ?? '10.0.0.2/32').toString().trim();
        final ipv6 = (m['ipv6'] ?? '').toString().trim();
        final localAddr = ipv6.isNotEmpty ? '$ip,$ipv6' : ip;
        final mtu = _asInt(m['mtu']) ?? 1408;
        final reserved = _reservedToString(m['reserved']);
        final awg = m['amnezia-wg-option'] is Map
            ? Map<String, dynamic>.from(m['amnezia-wg-option'] as Map)
            : const <String, dynamic>{};
        final jc = _asInt(awg['jc']) ?? 0;
        final jmin = _asInt(awg['jmin']) ?? 0;
        final jmax = _asInt(awg['jmax']) ?? 0;
        final s1 = _asInt(awg['s1']) ?? 0;
        final s2 = _asInt(awg['s2']) ?? 0;
        final h1 = _asInt(awg['h1']) ?? 0;
        final h2 = _asInt(awg['h2']) ?? 0;
        final h3 = _asInt(awg['h3']) ?? 0;
        final h4 = _asInt(awg['h4']) ?? 0;
        final isAwg = jc > 0 || s1 > 0 || h1 > 0;
        final scheme = isAwg ? 'awg' : 'wireguard';
        final q = <String, String>{
          'publickey': publicKey,
          'address': localAddr,
          'mtu': '$mtu',
          if (psk.isNotEmpty) 'presharedkey': psk,
          if (reserved.isNotEmpty) 'reserved': reserved,
          if (jc > 0) 'jc': '$jc',
          if (jmin > 0) 'jmin': '$jmin',
          if (jmax > 0) 'jmax': '$jmax',
          if (s1 > 0) 's1': '$s1',
          if (s2 > 0) 's2': '$s2',
          if (h1 > 0) 'h1': '$h1',
          if (h2 > 0) 'h2': '$h2',
          if (h3 > 0) 'h3': '$h3',
          if (h4 > 0) 'h4': '$h4',
        };
        return ProxyProfile(
          name: name,
          protocol: isAwg ? 'awg' : 'wireguard',
          server: server,
          port: port,
          wgPrivateKey: privateKey,
          wgPeerPublicKey: publicKey,
          wgPreSharedKey: psk,
          wgLocalAddresses: localAddr,
          wgMtu: mtu,
          wgReserved: reserved,
          wgJunkPacketCount: jc,
          wgJunkPacketMinSize: jmin,
          wgJunkPacketMaxSize: jmax,
          wgInitPacketJunkSize: s1,
          wgResponsePacketJunkSize: s2,
          wgInitPacketMagicHeader: h1,
          wgResponsePacketMagicHeader: h2,
          wgUnderloadPacketMagicHeader: h3,
          wgTransportPacketMagicHeader: h4,
          tls: false,
          rawUri:
              '$scheme://${Uri.encodeComponent(privateKey)}@$server:$port?${Uri(queryParameters: q).query}#${Uri.encodeComponent(name)}',
          isValid: true,
        );

      default:
        return null;
    }
  }

  // ── Вспомогательные функции ──────────────────────────────────────────────

  static List<ProxyProfile> _dedupeProfiles(List<ProxyProfile> profiles) {
    final seen = <String>{};
    final out = <ProxyProfile>[];
    for (final p in profiles) {
      if (!p.isValid) continue;
      final key = p.rawUri.isNotEmpty
          ? p.rawUri
          : '${p.protocol}|${p.server}|${p.port}|${p.uuid}|${p.password}';
      if (seen.add(key)) {
        out.add(p);
      }
    }
    return out;
  }

  static String? _tryDecodeSubscriptionBase64(String input) {
    // Убираем строки комментариев (#profile-title: ...) перед декодированием
    final dataLines = const LineSplitter()
        .convert(input)
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .join();
    if (dataLines.isEmpty) return null;
    // Проверяем, что строка похожа на Base64 (только допустимые символы)
    if (!RegExp(r'^[A-Za-z0-9+/=_\-]+$').hasMatch(dataLines)) return null;
    return _tryDecodeBase64Utf8(dataLines);
  }

  static String? _tryDecodeBase64Utf8(String raw) {
    try {
      var normalized = raw
          .replaceAll(RegExp(r'\s+'), '')
          .replaceAll('-', '+')
          .replaceAll('_', '/');
      if (normalized.isEmpty) return null;
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      final bytes = base64.decode(normalized);
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
  }

  static String _safeDecodeComponent(String input) {
    try {
      return Uri.decodeComponent(input);
    } catch (_) {
      return input;
    }
  }

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v.trim());
    return null;
  }

  static bool _asBool(dynamic v) {
    if (v is bool) return v;
    if (v is num) return v != 0;
    if (v is String) {
      final lower = v.trim().toLowerCase();
      return lower == 'true' || lower == '1' || lower == 'yes';
    }
    return false;
  }

  static String _reservedToString(dynamic v) {
    if (v is List && v.length == 3) {
      return v.map((e) => e.toString().trim()).join(',');
    }
    if (v is String) return v.trim();
    return '';
  }
}

class _SafeHttpResponse {
  final int statusCode;
  final Map<String, String> headers;
  final String contentType;
  final String body;

  const _SafeHttpResponse({
    required this.statusCode,
    required this.headers,
    required this.contentType,
    required this.body,
  });
}
