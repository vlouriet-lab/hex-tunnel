import 'package:hex_decensor/models/routing_mode.dart';

/// Тип пользовательского источника ключей
enum CustomSourceType {
  /// Загрузка из URL (GitHub, другие источники в сети)
  /// Ответ — обычный текст с URI на каждой строке.
  url('URL'),

  /// Динамическая подписка (Happ / Marzban / Remnawave / 3X-UI / Hiddify / Sing-box).
  /// Поддерживает заголовки Subscription-Userinfo, Profile-Title, Profile-Update-Interval,
  /// а также Base64, Sing-box JSON, Xray JSON, SIP008 и Clash YAML.
  subscription('Подписка'),

  /// Локальный файл на устройстве
  localFile('Локальный файл');

  final String displayName;
  const CustomSourceType(this.displayName);
}

/// Модель пользовательского источника ключей / подписки (совместима с Happ).
class CustomKeySource {
  static const Object _noChange = Object();

  /// Уникальный идентификатор
  final String id;

  /// Название источника (заданное пользователем или автозаполненное из Profile-Title)
  final String name;

  /// Тип источника (URL, подписка или локальный файл)
  final CustomSourceType type;

  /// URL источника или подписки (хранится в зашифрованном хранилище)
  final String? url;

  /// Путь к локальному файлу (для type == localFile)
  final String? filePath;

  /// Тип списка (blackList или whiteList)
  final KeyListType listType;

  /// Активен ли этот источник
  final bool enabled;

  /// Когда последний раз был успешно загружен (timestamp ms)
  final int? lastFetchTimestampMs;

  /// Количество загруженных ключей при последней загрузке
  final int? lastKeyCount;

  /// Сообщение об ошибке при последней попытке загрузки
  final String? lastErrorMessage;

  // ── Метаданные Happ / Subscription-Userinfo ──────────────────────────────

  /// Заголовок подписки из HTTP-заголовка `Profile-Title`
  final String? profileTitle;

  /// Исходящий трафик в байтах (`upload=...`)
  final int? uploadBytes;

  /// Входящий трафик в байтах (`download=...`)
  final int? downloadBytes;

  /// Лимит трафика в байтах (`total=...`, 0 или null — безлимит)
  final int? totalBytes;

  /// UNIX timestamp (в секундах) окончания подписки (`expire=...`, 0 или null — бессрочно)
  final int? expireTimestampSec;

  /// Рекомендованный интервал автообновления в часах (`Profile-Update-Interval`)
  final int? updateIntervalHours;

  /// Ссылка на личный кабинет провайдера (`Profile-Web-Page-Url`)
  final String? webPageUrl;

  /// Ссылка на поддержку провайдера (`Support-Url`)
  final String? supportUrl;

  /// Объявление провайдера (`Announce`)
  final String? announce;

  /// Разрешить ли небезопасный HTTP (по умолчанию запрещён для защиты токенов)
  final bool allowInsecureHttp;

  CustomKeySource({
    required this.id,
    required this.name,
    required this.type,
    this.url,
    this.filePath,
    required this.listType,
    this.enabled = true,
    this.lastFetchTimestampMs,
    this.lastKeyCount,
    this.lastErrorMessage,
    this.profileTitle,
    this.uploadBytes,
    this.downloadBytes,
    this.totalBytes,
    this.expireTimestampSec,
    this.updateIntervalHours,
    this.webPageUrl,
    this.supportUrl,
    this.announce,
    this.allowInsecureHttp = false,
  });

  /// Читаемое название для UI.
  String get displayTitle {
    final n = name.trim();
    if (n.isNotEmpty) return n;
    final pt = profileTitle?.trim() ?? '';
    if (pt.isNotEmpty) return pt;
    final uri = url != null ? Uri.tryParse(url!) : null;
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return type.displayName;
  }

  /// Маскированный URL без раскрытия секретного токена в пути/query.
  String get maskedUrl {
    final raw = url?.trim() ?? '';
    if (raw.isEmpty) return '';
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) {
      return raw.length <= 16 ? raw : '${raw.substring(0, 8)}••••';
    }
    final portSuffix = uri.hasPort ? ':${uri.port}' : '';
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty && !uri.hasQuery) {
      return '${uri.scheme}://${uri.host}$portSuffix';
    }
    String tailHint = '';
    if (segments.isNotEmpty) {
      final last = segments.last;
      tailHint = last.length > 4
          ? '/••••${last.substring(last.length - 4)}'
          : '/••••';
    } else if (uri.hasQuery) {
      tailHint = '?••••';
    }
    return '${uri.scheme}://${uri.host}$portSuffix$tailHint';
  }

  int get usedBytes => (uploadBytes ?? 0) + (downloadBytes ?? 0);

  bool get hasTrafficLimit => totalBytes != null && totalBytes! > 0;

  bool get hasUsageStats =>
      uploadBytes != null || downloadBytes != null || hasTrafficLimit;

  double? get trafficUsageFraction {
    if (!hasTrafficLimit) return null;
    final ratio = usedBytes / totalBytes!;
    return ratio.clamp(0.0, 1.0);
  }

  DateTime? get expireDateUtc {
    final sec = expireTimestampSec;
    if (sec == null || sec <= 0) return null;
    return DateTime.fromMillisecondsSinceEpoch(sec * 1000, isUtc: true);
  }

  bool get isExpired {
    final exp = expireDateUtc;
    if (exp == null) return false;
    return DateTime.now().toUtc().isAfter(exp);
  }

  /// Пора ли автоматически обновить подписку согласно `Profile-Update-Interval`.
  bool isDueForAutoRefresh({int? nowMs}) {
    if (!enabled || type == CustomSourceType.localFile) return false;
    final hours = updateIntervalHours;
    if (hours == null || hours <= 0) return false;
    final lastMs = lastFetchTimestampMs;
    if (lastMs == null || lastMs <= 0) return true;
    final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final intervalMs = hours.clamp(1, 720) * 3600 * 1000;
    return now - lastMs >= intervalMs;
  }

  /// Копирование с изменением некоторых полей
  CustomKeySource copyWith({
    String? id,
    String? name,
    CustomSourceType? type,
    Object? url = _noChange,
    Object? filePath = _noChange,
    KeyListType? listType,
    bool? enabled,
    Object? lastFetchTimestampMs = _noChange,
    Object? lastKeyCount = _noChange,
    Object? lastErrorMessage = _noChange,
    Object? profileTitle = _noChange,
    Object? uploadBytes = _noChange,
    Object? downloadBytes = _noChange,
    Object? totalBytes = _noChange,
    Object? expireTimestampSec = _noChange,
    Object? updateIntervalHours = _noChange,
    Object? webPageUrl = _noChange,
    Object? supportUrl = _noChange,
    Object? announce = _noChange,
    bool? allowInsecureHttp,
  }) {
    return CustomKeySource(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      url: identical(url, _noChange) ? this.url : url as String?,
      filePath:
          identical(filePath, _noChange) ? this.filePath : filePath as String?,
      listType: listType ?? this.listType,
      enabled: enabled ?? this.enabled,
      lastFetchTimestampMs: identical(lastFetchTimestampMs, _noChange)
          ? this.lastFetchTimestampMs
          : lastFetchTimestampMs as int?,
      lastKeyCount: identical(lastKeyCount, _noChange)
          ? this.lastKeyCount
          : lastKeyCount as int?,
      lastErrorMessage: identical(lastErrorMessage, _noChange)
          ? this.lastErrorMessage
          : lastErrorMessage as String?,
      profileTitle: identical(profileTitle, _noChange)
          ? this.profileTitle
          : profileTitle as String?,
      uploadBytes: identical(uploadBytes, _noChange)
          ? this.uploadBytes
          : uploadBytes as int?,
      downloadBytes: identical(downloadBytes, _noChange)
          ? this.downloadBytes
          : downloadBytes as int?,
      totalBytes: identical(totalBytes, _noChange)
          ? this.totalBytes
          : totalBytes as int?,
      expireTimestampSec: identical(expireTimestampSec, _noChange)
          ? this.expireTimestampSec
          : expireTimestampSec as int?,
      updateIntervalHours: identical(updateIntervalHours, _noChange)
          ? this.updateIntervalHours
          : updateIntervalHours as int?,
      webPageUrl: identical(webPageUrl, _noChange)
          ? this.webPageUrl
          : webPageUrl as String?,
      supportUrl: identical(supportUrl, _noChange)
          ? this.supportUrl
          : supportUrl as String?,
      announce:
          identical(announce, _noChange) ? this.announce : announce as String?,
      allowInsecureHttp: allowInsecureHttp ?? this.allowInsecureHttp,
    );
  }

  /// Преобразование в JSON для сохранения
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'type': type.name,
      'url': url,
      'filePath': filePath,
      'listType': listType.name,
      'enabled': enabled,
      'lastFetchTimestampMs': lastFetchTimestampMs,
      'lastKeyCount': lastKeyCount,
      'lastErrorMessage': lastErrorMessage,
      if (profileTitle != null) 'profileTitle': profileTitle,
      if (uploadBytes != null) 'uploadBytes': uploadBytes,
      if (downloadBytes != null) 'downloadBytes': downloadBytes,
      if (totalBytes != null) 'totalBytes': totalBytes,
      if (expireTimestampSec != null) 'expireTimestampSec': expireTimestampSec,
      if (updateIntervalHours != null)
        'updateIntervalHours': updateIntervalHours,
      if (webPageUrl != null) 'webPageUrl': webPageUrl,
      if (supportUrl != null) 'supportUrl': supportUrl,
      if (announce != null) 'announce': announce,
      if (allowInsecureHttp) 'allowInsecureHttp': allowInsecureHttp,
    };
  }

  /// Создание из JSON
  factory CustomKeySource.fromJson(Map<String, dynamic> json) {
    return CustomKeySource(
      id: json['id'] as String,
      name: json['name'] as String? ?? '',
      type: CustomSourceType.values.firstWhere(
        (e) => e.name == json['type'],
        orElse: () => CustomSourceType.url,
      ),
      url: json['url'] as String?,
      filePath: json['filePath'] as String?,
      listType: KeyListType.values.firstWhere(
        (e) => e.name == json['listType'],
        orElse: () => KeyListType.blackList,
      ),
      enabled: json['enabled'] as bool? ?? true,
      lastFetchTimestampMs: (json['lastFetchTimestampMs'] as num?)?.toInt(),
      lastKeyCount: (json['lastKeyCount'] as num?)?.toInt(),
      lastErrorMessage: json['lastErrorMessage'] as String?,
      profileTitle: json['profileTitle'] as String?,
      uploadBytes: (json['uploadBytes'] as num?)?.toInt(),
      downloadBytes: (json['downloadBytes'] as num?)?.toInt(),
      totalBytes: (json['totalBytes'] as num?)?.toInt(),
      expireTimestampSec: (json['expireTimestampSec'] as num?)?.toInt(),
      updateIntervalHours: (json['updateIntervalHours'] as num?)?.toInt(),
      webPageUrl: json['webPageUrl'] as String?,
      supportUrl: json['supportUrl'] as String?,
      announce: json['announce'] as String?,
      allowInsecureHttp: json['allowInsecureHttp'] as bool? ?? false,
    );
  }
}
