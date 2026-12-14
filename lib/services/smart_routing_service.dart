import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class SmartRoutingService {
  static const String datasetUrl =
      'https://antizapret.prostovpn.org/domains-export.txt';
  static const String ruleSetFileName = 'smart_routing_rules.json';
  static const Duration _requestTimeout = Duration(seconds: 25);
  static const Duration _chunkTimeout = Duration(seconds: 20);
  static const int _maxDownloadBytes = 25 * 1024 * 1024; // 25 MB

  static final RegExp _domainPattern = RegExp(
    r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9][a-z0-9-]{0,61}[a-z0-9]$',
  );

  static final SmartRoutingService _instance = SmartRoutingService._internal();
  factory SmartRoutingService() => _instance;
  SmartRoutingService._internal();

  /// Скачивает TXT файл со списком доменов и преобразует его
  /// в формат "headless JSON rule_set" для sing-box.
  /// Сохраняет результат в [cacheDirPath]/[ruleSetFileName].
  Future<int> updateRuleSet(
    String cacheDirPath, {
    http.Client? client,
    String? overrideUrl,
  }) async {
    final uri = Uri.parse(overrideUrl ?? datasetUrl);
    if (uri.scheme != 'https') {
      throw const FormatException('Smart routing dataset URL must use HTTPS');
    }

    final ownsClient = client == null;
    final effectiveClient = client ?? http.Client();
    final outFile = File('$cacheDirPath/$ruleSetFileName.tmp');
    IOSink? sink;

    try {
      final request = http.Request('GET', uri);
      request.headers[HttpHeaders.userAgentHeader] = 'HexTunnel/2.1.0';
      final response =
          await effectiveClient.send(request).timeout(_requestTimeout);

      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw HttpException(
          'Failed to download smart routing dataset: HTTP ${response.statusCode}',
          uri: uri,
        );
      }

      if (!outFile.parent.existsSync()) {
        outFile.parent.createSync(recursive: true);
      }

      sink = outFile.openWrite(encoding: utf8);
      sink.write('{"version":1,"rules":[{"domain_suffix":[');

      var totalBytes = 0;
      var domainCount = 0;
      var isFirst = true;

      final guardedStream = response.stream
          .timeout(_chunkTimeout)
          .transform(StreamTransformer<List<int>, List<int>>.fromHandlers(
        handleData: (chunk, eventSink) {
          totalBytes += chunk.length;
          if (totalBytes > _maxDownloadBytes) {
            eventSink.addError(
              const FormatException('Smart routing dataset exceeds 25 MB limit'),
            );
            return;
          }
          eventSink.add(chunk);
        },
      ));

      await for (final line in guardedStream
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())) {
        final normalized = _normalizeDomainLine(line);
        if (normalized == null) continue;

        if (!isFirst) {
          sink.write(',');
        } else {
          isFirst = false;
        }
        sink.write(jsonEncode(normalized));
        domainCount += 1;
      }

      if (domainCount == 0) {
        throw const FormatException(
          'Smart routing dataset contained no valid domains',
        );
      }

      sink.write(']}]}');
      await sink.flush();
      await sink.close();
      sink = null;

      final finalFile = File(getRuleSetPath(cacheDirPath));
      outFile.renameSync(finalFile.path);
      return domainCount;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (outFile.existsSync()) {
          outFile.deleteSync();
        }
      } catch (_) {}
      rethrow;
    } finally {
      if (ownsClient) {
        effectiveClient.close();
      }
    }
  }

  static String? _normalizeDomainLine(String rawLine) {
    var s = rawLine.trim().toLowerCase();
    if (s.isEmpty || s.startsWith('#') || s.startsWith(';') || s.startsWith('//')) {
      return null;
    }
    // Отбрасываем HTML-страницы / captive portal ответы
    if (s.contains('<') || s.contains('>') || s.contains(' ') || s.contains('\t')) {
      return null;
    }
    if (s.startsWith('*.')) {
      s = s.substring(2);
    } else if (s.startsWith('.')) {
      s = s.substring(1);
    }
    if (s.endsWith('.')) {
      s = s.substring(0, s.length - 1);
    }
    if (s.length < 4 || s.length > 253) return null;
    if (!_domainPattern.hasMatch(s)) return null;
    return s;
  }

  /// Возвращает путь к сгенерированному rule_set.
  String getRuleSetPath(String cacheDirPath) {
    return '$cacheDirPath/$ruleSetFileName';
  }

  bool hasRuleSet(String cacheDirPath) {
    final file = File(getRuleSetPath(cacheDirPath));
    if (!file.existsSync()) return false;
    final length = file.lengthSync();
    if (length < 48) return false;
    try {
      final raf = file.openSync();
      try {
        final headerBytes = raf.readSync(32);
        final header = utf8.decode(headerBytes, allowMalformed: true);
        return header.startsWith('{"version":1,"rules":[');
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return false;
    }
  }
}
