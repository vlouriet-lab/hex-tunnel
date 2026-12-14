import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

import '../models/deblocker_runtime_bundle.dart';

enum DeblockerBundleIntegrityStatus {
  valid,
  missingChecksum,
  checksumMismatch,
  missingSignature,
  invalidSignature,
  unknownKeyId,
  unsupportedSignature,
}

extension DeblockerBundleIntegrityStatusExt on DeblockerBundleIntegrityStatus {
  String get key {
    switch (this) {
      case DeblockerBundleIntegrityStatus.valid:
        return 'valid';
      case DeblockerBundleIntegrityStatus.missingChecksum:
        return 'missing_checksum';
      case DeblockerBundleIntegrityStatus.checksumMismatch:
        return 'checksum_mismatch';
      case DeblockerBundleIntegrityStatus.missingSignature:
        return 'missing_signature';
      case DeblockerBundleIntegrityStatus.invalidSignature:
        return 'invalid_signature';
      case DeblockerBundleIntegrityStatus.unknownKeyId:
        return 'unknown_key_id';
      case DeblockerBundleIntegrityStatus.unsupportedSignature:
        return 'unsupported_signature';
    }
  }
}

class DeblockerBundleIntegrityResult {
  final DeblockerBundleIntegrityStatus status;
  final String? declaredChecksum;
  final String? actualChecksum;
  final bool ed25519Verified;
  final String? verifiedKeyId;

  const DeblockerBundleIntegrityResult({
    required this.status,
    this.declaredChecksum,
    this.actualChecksum,
    this.ed25519Verified = false,
    this.verifiedKeyId,
  });

  bool get isValid => status == DeblockerBundleIntegrityStatus.valid;
}

/// Сервис проверки целостности и криптографической подписи (Ed25519) бандлов Control Plane.
///
/// Поддерживаемые форматы подписи в поле `signature`:
/// - `ed25519:<keyId>:<base64(64-byte-sig)>` — предпочтительный формат с поддержкой ротации ключей
/// - `ed25519:<base64(64-byte-sig)>` — проверка по всем запиненным публичным ключам
/// - `sha256:<hex>` — только локальная проверка целостности (отклоняется, если заданы `HEX_DEBLOCKER_PUBKEYS`)
class DeblockerBundleIntegrityService {
  static const String _compiledPubKeys = String.fromEnvironment(
    'HEX_DEBLOCKER_PUBKEYS',
  );
  static const String _compiledSinglePubKey = String.fromEnvironment(
    'HEX_DEBLOCKER_PUBKEY',
  );

  const DeblockerBundleIntegrityService();

  /// Возвращает карту запиненных публичных ключей Ed25519 из `--dart-define`.
  ///
  /// Формат `HEX_DEBLOCKER_PUBKEYS`: `k1:<base64>,k2:<base64>` (допускаются `;`, `\n`, `,`).
  static Map<String, SimplePublicKey> parsePinnedPublicKeys([
    String? rawOverride,
  ]) {
    final combined = <String>[
      if (rawOverride != null) rawOverride,
      if (rawOverride == null && _compiledPubKeys.isNotEmpty) _compiledPubKeys,
      if (rawOverride == null && _compiledSinglePubKey.isNotEmpty)
        _compiledSinglePubKey,
    ].join(',');

    final keys = <String, SimplePublicKey>{};
    var unnamedIndex = 0;

    for (final rawEntry in combined.split(RegExp(r'[\r\n,;]+'))) {
      final entry = rawEntry.trim();
      if (entry.isEmpty) continue;

      String keyId;
      String b64Key;
      final colonIdx = entry.indexOf(':');
      if (colonIdx > 0) {
        keyId = entry.substring(0, colonIdx).trim();
        b64Key = entry.substring(colonIdx + 1).trim();
      } else {
        unnamedIndex += 1;
        keyId = 'default_$unnamedIndex';
        b64Key = entry;
      }

      final bytes = _decodeBase64Safe(b64Key);
      if (bytes == null || bytes.length != 32 || keyId.isEmpty) {
        continue;
      }
      keys[keyId] = SimplePublicKey(bytes, type: KeyPairType.ed25519);
    }
    return keys;
  }

  bool get hasPinnedPublicKeys => parsePinnedPublicKeys().isNotEmpty;

  /// Канонические UTF-8 байты бандла, по которым вычисляются SHA-256 и подпись Ed25519.
  Uint8List canonicalPayloadBytes(DeblockerRuntimeBundle bundle) {
    final canonicalJson = jsonEncode(_canonicalize(bundle.toIntegrityJson()));
    return Uint8List.fromList(utf8.encode(canonicalJson));
  }

  DeblockerRuntimeBundle attachIntegrityMetadata(
    DeblockerRuntimeBundle bundle, {
    bool includeDetachedSignature = true,
  }) {
    final checksum = computeChecksum(bundle);
    return bundle.copyWith(
      checksum: checksum,
      signature:
          includeDetachedSignature ? 'sha256:$checksum' : bundle.signature,
    );
  }

  /// Подписывает бандл приватным ключом Ed25519 (используется в тестах и утилитах выпуска).
  Future<DeblockerRuntimeBundle> signBundleEd25519(
    DeblockerRuntimeBundle bundle, {
    required SimpleKeyPair keyPair,
    String? keyId,
  }) async {
    final payloadBytes = canonicalPayloadBytes(bundle);
    final checksum = sha256.convert(payloadBytes).toString();
    final signature = await Ed25519().sign(payloadBytes, keyPair: keyPair);
    final sigB64 = base64Encode(signature.bytes);
    final formattedSig = (keyId != null && keyId.trim().isNotEmpty)
        ? 'ed25519:${keyId.trim()}:$sigB64'
        : 'ed25519:$sigB64';
    return bundle.copyWith(
      checksum: checksum,
      signature: formattedSig,
    );
  }

  /// Синхронная структурная проверка целостности (SHA-256 checksum + формат подписи).
  ///
  /// Для криптографической проверки подписи Ed25519 используйте [verifyCryptographic].
  DeblockerBundleIntegrityResult validate(DeblockerRuntimeBundle bundle) {
    final declaredChecksum = bundle.checksum?.trim() ?? '';
    if (declaredChecksum.isEmpty) {
      return const DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.missingChecksum,
      );
    }

    final actualChecksum = computeChecksum(bundle);
    if (actualChecksum != declaredChecksum) {
      return DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.checksumMismatch,
        declaredChecksum: declaredChecksum,
        actualChecksum: actualChecksum,
      );
    }

    final signature = bundle.signature?.trim() ?? '';
    if (signature.isNotEmpty) {
      if (signature == 'sha256:$declaredChecksum') {
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.valid,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
          ed25519Verified: false,
        );
      }
      if (signature.startsWith('ed25519:')) {
        final parsed = _parseEd25519Signature(signature);
        if (parsed == null) {
          return DeblockerBundleIntegrityResult(
            status: DeblockerBundleIntegrityStatus.invalidSignature,
            declaredChecksum: declaredChecksum,
            actualChecksum: actualChecksum,
          );
        }
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.valid,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
          ed25519Verified: false,
          verifiedKeyId: parsed.keyId,
        );
      }
      return DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.unsupportedSignature,
        declaredChecksum: declaredChecksum,
        actualChecksum: actualChecksum,
      );
    }

    return DeblockerBundleIntegrityResult(
      status: DeblockerBundleIntegrityStatus.valid,
      declaredChecksum: declaredChecksum,
      actualChecksum: actualChecksum,
    );
  }

  /// Полная криптографическая проверка целостности и Ed25519-подписи бандла.
  ///
  /// Если [requireEd25519] == true (или если переданы [trustedPublicKeys] и
  /// бандл подписан `ed25519:`), выполняется настоящая проверка асимметричной подписи.
  Future<DeblockerBundleIntegrityResult> verifyCryptographic(
    DeblockerRuntimeBundle bundle, {
    Map<String, SimplePublicKey>? trustedPublicKeys,
    bool requireEd25519 = false,
  }) async {
    final declaredChecksum = bundle.checksum?.trim() ?? '';
    if (declaredChecksum.isEmpty) {
      return const DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.missingChecksum,
      );
    }

    final payloadBytes = canonicalPayloadBytes(bundle);
    final actualChecksum = sha256.convert(payloadBytes).toString();
    if (actualChecksum != declaredChecksum) {
      return DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.checksumMismatch,
        declaredChecksum: declaredChecksum,
        actualChecksum: actualChecksum,
      );
    }

    final pinnedKeys = trustedPublicKeys ?? parsePinnedPublicKeys();
    final mustVerifyEd25519 = requireEd25519 || pinnedKeys.isNotEmpty;
    final signature = bundle.signature?.trim() ?? '';

    if (mustVerifyEd25519) {
      if (signature.isEmpty) {
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.missingSignature,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
        );
      }
      if (!signature.startsWith('ed25519:')) {
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.unsupportedSignature,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
        );
      }
      if (pinnedKeys.isEmpty) {
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.unknownKeyId,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
        );
      }

      final parsed = _parseEd25519Signature(signature);
      if (parsed == null) {
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.invalidSignature,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
        );
      }

      final ed25519 = Ed25519();
      if (parsed.keyId != null) {
        final pubKey = pinnedKeys[parsed.keyId!];
        if (pubKey == null) {
          return DeblockerBundleIntegrityResult(
            status: DeblockerBundleIntegrityStatus.unknownKeyId,
            declaredChecksum: declaredChecksum,
            actualChecksum: actualChecksum,
          );
        }
        final ok = await ed25519.verify(
          payloadBytes,
          signature: Signature(parsed.signatureBytes, publicKey: pubKey),
        );
        if (!ok) {
          return DeblockerBundleIntegrityResult(
            status: DeblockerBundleIntegrityStatus.invalidSignature,
            declaredChecksum: declaredChecksum,
            actualChecksum: actualChecksum,
          );
        }
        return DeblockerBundleIntegrityResult(
          status: DeblockerBundleIntegrityStatus.valid,
          declaredChecksum: declaredChecksum,
          actualChecksum: actualChecksum,
          ed25519Verified: true,
          verifiedKeyId: parsed.keyId,
        );
      }

      // Подпись без явного keyId: пробуем все запиненные ключи (удобно при ротации)
      for (final entry in pinnedKeys.entries) {
        final ok = await ed25519.verify(
          payloadBytes,
          signature: Signature(parsed.signatureBytes, publicKey: entry.value),
        );
        if (ok) {
          return DeblockerBundleIntegrityResult(
            status: DeblockerBundleIntegrityStatus.valid,
            declaredChecksum: declaredChecksum,
            actualChecksum: actualChecksum,
            ed25519Verified: true,
            verifiedKeyId: entry.key,
          );
        }
      }

      return DeblockerBundleIntegrityResult(
        status: DeblockerBundleIntegrityStatus.invalidSignature,
        declaredChecksum: declaredChecksum,
        actualChecksum: actualChecksum,
      );
    }

    // Режим без запиненных публичных ключей (локальный dev/staging до запуска сервера)
    return validate(bundle);
  }

  String computeChecksum(DeblockerRuntimeBundle bundle) {
    return sha256.convert(canonicalPayloadBytes(bundle)).toString();
  }

  static ({String? keyId, Uint8List signatureBytes})? _parseEd25519Signature(
    String raw,
  ) {
    final rest = raw.substring('ed25519:'.length).trim();
    if (rest.isEmpty) return null;

    String? keyId;
    String sigB64;
    final colonIdx = rest.indexOf(':');
    if (colonIdx > 0) {
      keyId = rest.substring(0, colonIdx).trim();
      sigB64 = rest.substring(colonIdx + 1).trim();
    } else {
      sigB64 = rest;
    }

    final bytes = _decodeBase64Safe(sigB64);
    if (bytes == null || bytes.length != 64) {
      return null;
    }
    return (keyId: keyId, signatureBytes: bytes);
  }

  static Uint8List? _decodeBase64Safe(String raw) {
    try {
      var normalized = raw
          .replaceAll(RegExp(r'\s+'), '')
          .replaceAll('-', '+')
          .replaceAll('_', '/');
      if (normalized.isEmpty) return null;
      while (normalized.length % 4 != 0) {
        normalized += '=';
      }
      return base64.decode(normalized);
    } catch (_) {
      return null;
    }
  }

  dynamic _canonicalize(dynamic value) {
    if (value is Map<String, dynamic>) {
      final keys = value.keys.toList(growable: false)..sort();
      return <String, dynamic>{
        for (final key in keys) key: _canonicalize(value[key]),
      };
    }
    if (value is Map) {
      final normalizedMap = <String, dynamic>{
        for (final entry in value.entries)
          entry.key.toString(): _canonicalize(entry.value),
      };
      return _canonicalize(normalizedMap);
    }
    if (value is List) {
      return value.map(_canonicalize).toList(growable: false);
    }
    return value;
  }
}
