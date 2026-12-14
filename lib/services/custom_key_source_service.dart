import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hex_decensor/models/custom_key_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Сервис для управления пользовательскими источниками ключей и подписками.
///
/// Хранит URL-ы и токены подписок в зашифрованном хранилище (`FlutterSecureStorage`),
/// держит синхронный in-memory кэш для быстрого доступа из UI без декодирования JSON
/// в `build()`, и автоматически мигрирует legacy-записи из открытых `SharedPreferences`.
class CustomKeySourceService {
  static const String _legacyPrefsKey = 'custom_key_sources';
  static const String _secureStorageKey = 'secure_custom_key_sources_v1';

  final SharedPreferences _prefs;
  final FlutterSecureStorage? _secureStorage;
  List<CustomKeySource> _cache = <CustomKeySource>[];
  bool _initialized = false;

  CustomKeySourceService(
    this._prefs, {
    FlutterSecureStorage? secureStorage,
  }) : _secureStorage = secureStorage;

  /// Инициализация и миграция из незашифрованных SharedPreferences в SecureStorage.
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;

    List<CustomKeySource> loaded = <CustomKeySource>[];
    bool loadedFromSecure = false;

    if (_secureStorage != null) {
      try {
        final secureJson = await _secureStorage.read(key: _secureStorageKey);
        if (secureJson != null && secureJson.isNotEmpty) {
          loaded = _decodeList(secureJson);
          loadedFromSecure = true;
        }
      } catch (e) {
        debugPrint('CustomKeySourceService secure read failed: $e');
      }
    }

    // Миграция из legacy plaintext SharedPreferences
    final legacyList = _prefs.getStringList(_legacyPrefsKey);
    if (legacyList != null && legacyList.isNotEmpty) {
      final legacySources = _decodeStringList(legacyList);
      if (!loadedFromSecure) {
        loaded = legacySources;
      } else if (legacySources.isNotEmpty) {
        final existingIds = loaded.map((s) => s.id).toSet();
        for (final src in legacySources) {
          if (existingIds.add(src.id)) {
            loaded.add(src);
          }
        }
      }
      _cache = List<CustomKeySource>.from(loaded);
      final savedSecurely = await _persistSecure(_cache);
      if (savedSecurely) {
        await _prefs.remove(_legacyPrefsKey);
      }
      return;
    }

    _cache = List<CustomKeySource>.from(loaded);
  }

  /// Получить все пользовательские источники (из in-memory кэша).
  List<CustomKeySource> getAllSources() {
    if (!_initialized) {
      final legacy = _prefs.getStringList(_legacyPrefsKey) ?? const <String>[];
      return _decodeStringList(legacy);
    }
    return List<CustomKeySource>.unmodifiable(_cache);
  }

  /// Получить активные пользовательские источники.
  List<CustomKeySource> getEnabledSources() {
    return getAllSources().where((s) => s.enabled).toList(growable: false);
  }

  /// Найти источник по нормализованному URL (для предотвращения дублей при импорте).
  CustomKeySource? findByUrl(String normalizedUrl) {
    final target = normalizedUrl.trim();
    if (target.isEmpty) return null;
    for (final src in getAllSources()) {
      if ((src.url?.trim() ?? '') == target) {
        return src;
      }
    }
    return null;
  }

  /// Добавить новый источник.
  Future<void> addSource(CustomKeySource source) async {
    await init();
    _cache = [..._cache, source];
    await _saveSources(_cache);
  }

  /// Обновить существующий источник.
  Future<void> updateSource(CustomKeySource source) async {
    await init();
    final updated = List<CustomKeySource>.from(_cache);
    final index = updated.indexWhere((s) => s.id == source.id);
    if (index >= 0) {
      updated[index] = source;
      _cache = updated;
      await _saveSources(_cache);
    }
  }

  /// Удалить источник.
  Future<void> deleteSource(String sourceId) async {
    await init();
    _cache = _cache.where((s) => s.id != sourceId).toList(growable: true);
    await _saveSources(_cache);
  }

  /// Переключить статус активности источника.
  Future<void> toggleSourceEnabled(String sourceId, bool enabled) async {
    await init();
    final updated = List<CustomKeySource>.from(_cache);
    final index = updated.indexWhere((s) => s.id == sourceId);
    if (index >= 0) {
      updated[index] = updated[index].copyWith(enabled: enabled);
      _cache = updated;
      await _saveSources(_cache);
    }
  }

  /// Очистить все пользовательские источники.
  Future<void> clearAll() async {
    _cache = <CustomKeySource>[];
    _initialized = true;
    await _prefs.remove(_legacyPrefsKey);
    if (_secureStorage != null) {
      try {
        await _secureStorage.delete(key: _secureStorageKey);
      } catch (e) {
        debugPrint('CustomKeySourceService secure delete failed: $e');
      }
    }
  }

  /// Обновить информацию о последней загрузке источника и Happ-метаданные.
  Future<void> updateSourceFetchInfo(
    String sourceId, {
    required int keyCount,
    required int timestampMs,
    String? errorMessage,
    String? profileTitle,
    int? uploadBytes,
    int? downloadBytes,
    int? totalBytes,
    int? expireTimestampSec,
    int? updateIntervalHours,
    String? webPageUrl,
    String? supportUrl,
    String? announce,
    bool updateSubscriptionMetadata = false,
  }) async {
    await init();
    final updated = List<CustomKeySource>.from(_cache);
    final index = updated.indexWhere((s) => s.id == sourceId);
    if (index >= 0) {
      final current = updated[index];
      var nextName = current.name;
      if (updateSubscriptionMetadata &&
          profileTitle != null &&
          profileTitle.trim().isNotEmpty &&
          (nextName.trim().isEmpty || _looksLikeAutoGeneratedName(nextName, current.url))) {
        nextName = profileTitle.trim();
      }
      updated[index] = current.copyWith(
        name: nextName,
        lastFetchTimestampMs: timestampMs,
        lastKeyCount: keyCount,
        lastErrorMessage: errorMessage,
        profileTitle: updateSubscriptionMetadata
            ? (profileTitle ?? current.profileTitle)
            : current.profileTitle,
        uploadBytes: updateSubscriptionMetadata ? uploadBytes : current.uploadBytes,
        downloadBytes:
            updateSubscriptionMetadata ? downloadBytes : current.downloadBytes,
        totalBytes: updateSubscriptionMetadata ? totalBytes : current.totalBytes,
        expireTimestampSec: updateSubscriptionMetadata
            ? expireTimestampSec
            : current.expireTimestampSec,
        updateIntervalHours: updateSubscriptionMetadata
            ? (updateIntervalHours ?? current.updateIntervalHours)
            : current.updateIntervalHours,
        webPageUrl: updateSubscriptionMetadata
            ? (webPageUrl ?? current.webPageUrl)
            : current.webPageUrl,
        supportUrl: updateSubscriptionMetadata
            ? (supportUrl ?? current.supportUrl)
            : current.supportUrl,
        announce: updateSubscriptionMetadata
            ? (announce ?? current.announce)
            : current.announce,
      );
      _cache = updated;
      await _saveSources(_cache);
    }
  }

  bool _looksLikeAutoGeneratedName(String name, String? url) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return true;
    final uri = url != null ? Uri.tryParse(url) : null;
    if (uri != null && uri.host.isNotEmpty && trimmed == uri.host) {
      return true;
    }
    return trimmed == 'Подписка' || trimmed == 'Subscription';
  }

  Future<bool> _persistSecure(List<CustomKeySource> sources) async {
    if (_secureStorage == null) return false;
    try {
      final encoded = jsonEncode([for (final s in sources) s.toJson()]);
      await _secureStorage.write(key: _secureStorageKey, value: encoded);
      return true;
    } catch (e) {
      debugPrint('CustomKeySourceService secure write failed: $e');
      return false;
    }
  }

  Future<void> _saveSources(List<CustomKeySource> sources) async {
    final persistedSecurely = await _persistSecure(sources);
    if (persistedSecurely) {
      // Гарантируем, что токены подписок больше не лежат в открытых SharedPreferences.
      if (_prefs.containsKey(_legacyPrefsKey)) {
        await _prefs.remove(_legacyPrefsKey);
      }
      return;
    }
    // Fallback только если FlutterSecureStorage не передан (например, в unit-тестах)
    final json = [for (final source in sources) jsonEncode(source.toJson())];
    await _prefs.setStringList(_legacyPrefsKey, json);
  }

  List<CustomKeySource> _decodeList(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is List) {
        final sources = <CustomKeySource>[];
        for (final item in decoded) {
          if (item is Map) {
            try {
              sources.add(
                CustomKeySource.fromJson(Map<String, dynamic>.from(item)),
              );
            } catch (_) {}
          }
        }
        return sources;
      }
    } catch (_) {}
    return <CustomKeySource>[];
  }

  List<CustomKeySource> _decodeStringList(List<String> items) {
    final sources = <CustomKeySource>[];
    for (final jsonStr in items) {
      try {
        sources.add(
          CustomKeySource.fromJson(jsonDecode(jsonStr) as Map<String, dynamic>),
        );
      } catch (_) {}
    }
    return sources;
  }
}
