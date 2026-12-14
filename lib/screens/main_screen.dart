import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../l10n/app_strings.dart';
import '../models/app_connection_mode.dart';
import '../models/custom_key_source.dart';
import '../models/offline_deblock_profile.dart';
import '../models/routing_mode.dart';
import '../models/tunnel_status.dart';
import '../providers/tunnel_provider.dart';
import '../services/key_loader_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_logo_mark.dart';
import '../widgets/connection_button.dart';
import '../widgets/quick_import_sheet.dart';
import '../widgets/status_card.dart';

String _t(BuildContext context, String ru, String en) {
  return context.l10n.isRussian ? ru : en;
}

String _connectionModeDisplay(BuildContext context, AppConnectionMode mode) {
  switch (mode) {
    case AppConnectionMode.tunnel:
      return _t(context, 'Туннель', 'Tunnel');
    case AppConnectionMode.offlineDeblock:
      return _t(context, 'Деблокер', 'Deblocker');
  }
}

String _connectionModeIdleText(BuildContext context, AppConnectionMode mode) {
  switch (mode) {
    case AppConnectionMode.tunnel:
      return _t(context, 'Нажмите для подключения', 'Tap to connect');
    case AppConnectionMode.offlineDeblock:
      return _t(
        context,
        'Нажмите для запуска деблокера',
        'Tap to start Deblocker',
      );
  }
}

String _routingModeDisplay(BuildContext context, RoutingMode mode) {
  switch (mode) {
    case RoutingMode.global:
      return _t(context, 'Глобальный', 'Global');
    case RoutingMode.ruleBased:
      return _t(context, 'Обход блокировок', 'Bypass blocks');
    case RoutingMode.smart:
      return _t(context, 'Умный режим', 'Smart Routing');
    case RoutingMode.bypassLan:
      return _t(context, 'Все + LAN', 'All + LAN');
    case RoutingMode.ruleBasedRu:
      return _t(context, 'Только RU', 'RU only');
  }
}

String _routingModeDescription(BuildContext context, RoutingMode mode) {
  switch (mode) {
    case RoutingMode.global:
      return _t(context, 'Весь трафик через VPN', 'All traffic via VPN');
    case RoutingMode.ruleBased:
      return _t(
        context,
        'Зарубежные сайты — через VPN, российские — напрямую',
        'Foreign sites via VPN, RU direct',
      );
    case RoutingMode.smart:
      return _t(
        context,
        'Только заблокированные сайты через VPN. Экономит трафик.',
        'Only blocked sites via VPN. Saves bandwidth.',
      );
    case RoutingMode.bypassLan:
      return _t(
        context,
        'Весь трафик через VPN, домашняя сеть напрямую',
        'All traffic via VPN, local network direct',
      );
    case RoutingMode.ruleBasedRu:
      return _t(
        context,
        'Российские сайты через VPN, остальное — напрямую',
        'RU sites via VPN, the rest direct',
      );
  }
}

String _offlineProfileDisplay(BuildContext context, OfflineDeblockProfile p) {
  switch (p) {
    case OfflineDeblockProfile.soft:
      return _t(context, 'Мягкий', 'Soft');
    case OfflineDeblockProfile.balanced:
      return _t(context, 'Стандартный', 'Balanced');
    case OfflineDeblockProfile.hybrid:
      return _t(context, 'Гибридный Legacy', 'Hybrid Legacy');
    case OfflineDeblockProfile.aggressive:
      return _t(context, 'Агрессивный', 'Aggressive');
    case OfflineDeblockProfile.ultra:
      return _t(context, 'Ультра', 'Ultra');
    case OfflineDeblockProfile.custom:
      return _t(context, 'Кастом', 'Custom');
  }
}

String _countryName(BuildContext context, String code, String name) {
  return KeyLoaderService.toLocalizedCountryName(
    code,
    name,
    useRussian: context.l10n.isRussian,
  );
}

String _formatBytesCompact(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  double val = bytes / 1024.0;
  var idx = 0;
  while (val >= 1024 && idx < units.length - 1) {
    val /= 1024;
    idx++;
  }
  return '${val.toStringAsFixed(val >= 100 ? 0 : 1)} ${units[idx]}';
}

/// Главный экран — подключение, живой статус, быстрый импорт подписки и карточка сервера.
class MainScreen extends StatelessWidget {
  final VoidCallback? onOpenServers;

  const MainScreen({super.key, this.onOpenServers});

  @override
  Widget build(BuildContext context) {
    final tunnel = context.watch<TunnelProvider>();
    final status = tunnel.effectiveStatus;
    final activeAutoProfile = tunnel.activeAutoProfile;
    final isStoppedPlain =
        status.state == TunnelState.stopped && !tunnel.isTemporarilyPaused;

    return SafeArea(
      child: Column(
        children: [
          _buildAppBar(context, tunnel),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Column(
                children: [
                  const SizedBox(height: 12),

                  _ModeSwitcher(provider: tunnel),

                  const SizedBox(height: 28),

                  // ── Главная кнопка подключения ────────────────────────────
                  ConnectionButton(
                    state: status.state,
                    onTap: () => tunnel.toggleConnection(context),
                  ),

                  if (isStoppedPlain) ...[
                    const SizedBox(height: 12),
                    Text(
                      _connectionModeIdleText(context, tunnel.connectionMode),
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: AppTheme.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                    ),
                  ],

                  const SizedBox(height: 20),

                  // ── Карточка статуса (скрыта в обычном простое) ──────────
                  StatusCard(
                    status: status,
                    connectedSince: tunnel.connectedSince,
                    activeProfile:
                        tunnel.isTunnelMode ? tunnel.activeProfile : null,
                    offlineDeblockProfile: tunnel.isOfflineDeblockMode
                        ? tunnel.offlineDeblockProfile
                        : null,
                    deblockerRuntimeBundle: tunnel.isOfflineDeblockMode
                        ? (tunnel.deblockerRuntimeBundle ??
                            (tunnel.strictAllowlistModeEnabled
                                ? tunnel.cachedIngressRuntimeBundle
                                : null))
                        : null,
                    strictAllowlistModeEnabled:
                        tunnel.strictAllowlistModeEnabled,
                    activeCountryName:
                        !tunnel.isTunnelMode || activeAutoProfile == null
                            ? null
                            : _countryName(
                                context,
                                activeAutoProfile.countryCode,
                                activeAutoProfile.countryName,
                              ),
                    activeFlagEmoji: activeAutoProfile?.flagEmoji,
                  ),

                  const SizedBox(height: 20),

                  if (tunnel.selectionNotice.isNotEmpty) ...[
                    _SelectionNoticeCard(
                      message: tunnel.selectionNotice,
                      onClose: tunnel.clearSelectionNotice,
                    ),
                    const SizedBox(height: 12),
                  ],

                  if (tunnel.isTunnelMode) ...[
                    _ActiveServerCard(
                      provider: tunnel,
                      onTapChange: onOpenServers,
                      onRefresh: () => tunnel.refreshKeys(context),
                    ),
                    const SizedBox(height: 12),
                    _QuickScopeRow(
                      provider: tunnel,
                      onOpenServers: onOpenServers,
                    ),
                    if (tunnel.activeCustomSource != null) ...[
                      const SizedBox(height: 12),
                      _ActiveSubscriptionBanner(
                        source: tunnel.activeCustomSource!,
                        refreshing: tunnel.isRefreshingCustomSource(
                          tunnel.activeCustomSource!.id,
                        ),
                        onRefresh: () async {
                          final res = await tunnel.refreshCustomKeySource(
                            tunnel.activeCustomSource!.id,
                          );
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(res.message),
                              backgroundColor: res.ok
                                  ? AppTheme.connected
                                  : AppTheme.error,
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        },
                      ),
                    ],
                  ] else
                    _OfflineDeblockCard(
                      profile: tunnel.offlineDeblockProfile,
                      onTapProfile: () =>
                          _showDeblockProfileMenu(context, tunnel),
                    ),

                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppBar(BuildContext context, TunnelProvider tunnel) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final chipMaxWidth = math.max(110.0, screenWidth * 0.36);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          // Логотип и название
          Expanded(
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.16),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: AppTheme.primary.withValues(alpha: 0.45),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.primary.withValues(alpha: 0.18),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  child: const Center(
                    child: AppLogoMark(
                      size: 16,
                      color: AppTheme.primaryLight,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Hex Tunnel',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),

          // Быстрый импорт подписки / ключа (+) как в Happ
          Tooltip(
            message: _t(
              context,
              'Добавить подписку или ключ',
              'Add subscription or key',
            ),
            child: Material(
              color: AppTheme.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              child: InkWell(
                onTap: () async {
                  HapticFeedback.lightImpact();
                  final imported = await showQuickImportSheet(context, tunnel);
                  if (imported && onOpenServers != null) {
                    onOpenServers!();
                  }
                },
                borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                    border: Border.all(
                      color: AppTheme.primary.withValues(alpha: 0.4),
                    ),
                  ),
                  child: const Icon(
                    Icons.add_rounded,
                    size: 19,
                    color: AppTheme.primaryLight,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Чип режима маршрутизации / профиля деблокера
          Material(
            color: AppTheme.surfaceVariant,
            borderRadius: BorderRadius.circular(AppTheme.radiusPill),
            child: InkWell(
              onTap: () {
                HapticFeedback.selectionClick();
                if (tunnel.isTunnelMode) {
                  _showRoutingMenu(context, tunnel);
                } else {
                  _showDeblockProfileMenu(context, tunnel);
                }
              },
              borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              child: Container(
                constraints: BoxConstraints(maxWidth: chipMaxWidth),
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                  border: Border.all(color: AppTheme.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      tunnel.isTunnelMode
                          ? Icons.route_rounded
                          : Icons.offline_bolt_rounded,
                      size: 14,
                      color: AppTheme.primaryLight,
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        tunnel.isTunnelMode
                            ? _routingModeDisplay(context, tunnel.routingMode)
                            : _offlineProfileDisplay(
                                context,
                                tunnel.offlineDeblockProfile,
                              ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppTheme.textPrimary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showRoutingMenu(BuildContext context, TunnelProvider tunnel) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLg),
        ),
      ),
      builder: (_) =>
          SingleChildScrollView(child: _RoutingSheet(tunnel: tunnel)),
    );
  }

  void _showDeblockProfileMenu(BuildContext context, TunnelProvider tunnel) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppTheme.radiusLg),
        ),
      ),
      builder: (_) => _DeblockProfileSheet(tunnel: tunnel),
    );
  }
}

// ── Переключатель Туннель / Деблокер ─────────────────────────────────────────

class _ModeSwitcher extends StatelessWidget {
  final TunnelProvider provider;

  const _ModeSwitcher({required this.provider});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd + 2),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: AppConnectionMode.values.map((mode) {
          final selected = provider.connectionMode == mode;
          return Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () async {
                  HapticFeedback.selectionClick();
                  await provider.setConnectionMode(mode);
                },
                borderRadius: BorderRadius.circular(AppTheme.radiusMd - 2),
                child: AnimatedContainer(
                  duration: AppTheme.motionFast,
                  curve: AppTheme.emphasizedCurve,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                  decoration: BoxDecoration(
                    color: selected
                        ? AppTheme.primary.withValues(alpha: 0.18)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd - 2),
                    border: Border.all(
                      color: selected
                          ? AppTheme.primary.withValues(alpha: 0.7)
                          : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        mode == AppConnectionMode.tunnel
                            ? Icons.shield_rounded
                            : Icons.offline_bolt_rounded,
                        size: 15,
                        color: selected
                            ? AppTheme.primaryLight
                            : AppTheme.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _connectionModeDisplay(context, mode),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: selected
                                ? AppTheme.textPrimary
                                : AppTheme.textSecondary,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
      ),
    );
  }
}

// ── Компактная карточка активного сервера ────────────────────────────────────

class _ActiveServerCard extends StatelessWidget {
  final TunnelProvider provider;
  final VoidCallback? onTapChange;
  final VoidCallback onRefresh;

  const _ActiveServerCard({
    required this.provider,
    required this.onTapChange,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final activeProfile = provider.activeProfile;
    final activeAuto = provider.activeAutoProfile;
    final activeSource = provider.activeCustomSource;
    final isLoading = provider.isLoadingKeys;

    if (activeProfile == null && !isLoading) {
      return _EmptyServersHint(onRefresh: onRefresh);
    }

    final String title;
    final String subtitle;
    final Widget leading;
    int latencyMs = activeAuto?.latencyMs ?? -1;

    if (isLoading && activeProfile == null) {
      title = _t(context, 'Загрузка серверов…', 'Loading servers...');
      subtitle = provider.loadingMessage.isNotEmpty
          ? provider.loadingMessage
          : _t(context, 'Подбираем лучшие узлы', 'Selecting best nodes');
      leading = const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(
          strokeWidth: 2.2,
          color: AppTheme.primaryLight,
        ),
      );
    } else if (!provider.useManualProfile && activeAuto != null) {
      final country = _countryName(
        context,
        activeAuto.countryCode,
        activeAuto.countryName,
      );
      title = country;
      subtitle = '${activeAuto.profile.protocolLabel} • ${activeAuto.profile.server}';
      leading = Text(
        activeAuto.flagEmoji,
        style: const TextStyle(fontSize: 22),
      );
    } else if (activeProfile != null) {
      title = activeProfile.displayNameClean;
      subtitle = activeSource != null
          ? '${activeSource.displayTitle} • ${activeProfile.protocolLabel}'
          : '${activeProfile.protocolLabel} • ${activeProfile.server}:${activeProfile.port}';
      final protoColor = AppTheme.protocolColor(activeProfile.protocol);
      final label = activeProfile.protocol.length > 4
          ? activeProfile.protocol.substring(0, 4).toUpperCase()
          : activeProfile.protocol.toUpperCase();
      leading = Text(
        label,
        style: TextStyle(
          color: protoColor,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      );
    } else {
      title = _t(context, 'Сервер не выбран', 'No server selected');
      subtitle = _t(context, 'Нажмите, чтобы выбрать', 'Tap to choose');
      leading = const Icon(
        Icons.public_rounded,
        size: 20,
        color: AppTheme.primaryLight,
      );
    }

    return Material(
      color: AppTheme.surface.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTapChange?.call();
        },
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppTheme.border),
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: AppTheme.surfaceVariant,
                  borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                  border: Border.all(color: AppTheme.borderHighlight),
                ),
                child: Center(child: leading),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          _t(context, 'АКТИВНЫЙ СЕРВЕР', 'ACTIVE SERVER'),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.primaryLight,
                            letterSpacing: 0.7,
                          ),
                        ),
                        if (latencyMs > 0) ...[
                          const SizedBox(width: 8),
                          Text(
                            '$latencyMs ${_t(context, 'мс', 'ms')}',
                            style: AppTheme.tabularStyle.copyWith(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: latencyMs < 150
                                  ? AppTheme.connected
                                  : latencyMs < 350
                                      ? AppTheme.connecting
                                      : AppTheme.error,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.monoStyle.copyWith(
                        fontSize: 11.5,
                        color: AppTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              if (isLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primaryLight,
                  ),
                )
              else
                IconButton(
                  onPressed: () {
                    HapticFeedback.lightImpact();
                    onRefresh();
                  },
                  icon: const Icon(
                    Icons.refresh_rounded,
                    size: 19,
                    color: AppTheme.textSecondary,
                  ),
                  visualDensity: VisualDensity.compact,
                  tooltip: _t(context, 'Обновить список', 'Refresh list'),
                ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: AppTheme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Быстрый выбор режима пула (1 тап прямо на главном экране) ────────────────

class _QuickScopeRow extends StatelessWidget {
  final TunnelProvider provider;
  final VoidCallback? onOpenServers;

  const _QuickScopeRow({
    required this.provider,
    required this.onOpenServers,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scope = provider.homeSelectionScope;
    final isManual = provider.useManualProfile;
    final totalMy = provider.manualProfiles.length +
        provider.customSourceProfileGroups
            .fold<int>(0, (acc, g) => acc + g.profiles.length);

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _ScopePill(
            icon: Icons.public_rounded,
            label: l10n.allLabel,
            selected: !isManual && scope == AutoSelectionScope.allCountries,
            onTap: () {
              HapticFeedback.selectionClick();
              provider.selectScopeForHome(AutoSelectionScope.allCountries);
            },
          ),
          const SizedBox(width: 8),
          _ScopePill(
            icon: Icons.verified_user_outlined,
            label: l10n.whiteListLabel,
            selected: !isManual && scope == AutoSelectionScope.whiteList,
            onTap: () {
              HapticFeedback.selectionClick();
              provider.selectScopeForHome(AutoSelectionScope.whiteList);
            },
          ),
          const SizedBox(width: 8),
          _ScopePill(
            icon: Icons.flag_outlined,
            label: l10n.russiaLabel,
            selected: !isManual && scope == AutoSelectionScope.russia,
            onTap: () {
              HapticFeedback.selectionClick();
              provider.selectRussiaForHome();
            },
          ),
          const SizedBox(width: 8),
          _ScopePill(
            icon: Icons.rss_feed_rounded,
            label: totalMy > 0
                ? '${_t(context, 'Мои', 'My')} ($totalMy)'
                : _t(context, 'Подписки', 'Subs'),
            selected: isManual,
            onTap: () {
              HapticFeedback.selectionClick();
              onOpenServers?.call();
            },
          ),
        ],
      ),
    );
  }
}

class _ScopePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ScopePill({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? AppTheme.primary.withValues(alpha: 0.2)
          : AppTheme.surface.withValues(alpha: 0.85),
      borderRadius: BorderRadius.circular(AppTheme.radiusPill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppTheme.radiusPill),
        child: AnimatedContainer(
          duration: AppTheme.motionFast,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusPill),
            border: Border.all(
              color: selected ? AppTheme.primary : AppTheme.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? AppTheme.primaryLight : AppTheme.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color:
                      selected ? AppTheme.textPrimary : AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Баннер активной Happ-подписки на главном экране ──────────────────────────

class _ActiveSubscriptionBanner extends StatelessWidget {
  final CustomKeySource source;
  final bool refreshing;
  final VoidCallback onRefresh;

  const _ActiveSubscriptionBanner({
    required this.source,
    required this.refreshing,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final exp = source.expireDateUtc?.toLocal();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(
          color: source.isExpired
              ? AppTheme.error.withValues(alpha: 0.45)
              : AppTheme.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.rss_feed_rounded,
                size: 16,
                color:
                    source.isExpired ? AppTheme.error : AppTheme.primaryLight,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  source.displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
              if (exp != null)
                Text(
                  source.isExpired
                      ? _t(context, 'Истекла', 'Expired')
                      : '${_t(context, 'до', 'until')} ${exp.day.toString().padLeft(2, '0')}.${exp.month.toString().padLeft(2, '0')}.${exp.year}',
                  style: AppTheme.tabularStyle.copyWith(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color:
                        source.isExpired ? AppTheme.error : AppTheme.connected,
                  ),
                ),
              const SizedBox(width: 6),
              if (refreshing)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppTheme.primaryLight,
                  ),
                )
              else
                InkWell(
                  onTap: onRefresh,
                  borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(
                      Icons.sync_rounded,
                      size: 16,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
          if (source.hasTrafficLimit) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Text(
                  _t(context, 'Трафик', 'Traffic'),
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const Spacer(),
                Text(
                  '${_formatBytesCompact(source.usedBytes)} / ${_formatBytesCompact(source.totalBytes!)}',
                  style: AppTheme.tabularStyle.copyWith(
                    fontSize: 11,
                    color: AppTheme.textPrimary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 5),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              child: LinearProgressIndicator(
                value: source.trafficUsageFraction,
                minHeight: 4,
                backgroundColor: AppTheme.surfaceVariant,
                valueColor: AlwaysStoppedAnimation<Color>(
                  (source.trafficUsageFraction ?? 0) > 0.9
                      ? AppTheme.error
                      : AppTheme.primaryLight,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ── Карточка режима Деблокера ────────────────────────────────────────────────

class _OfflineDeblockCard extends StatelessWidget {
  final OfflineDeblockProfile profile;
  final VoidCallback onTapProfile;

  const _OfflineDeblockCard({
    required this.profile,
    required this.onTapProfile,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppTheme.surface.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(AppTheme.radiusLg),
      child: InkWell(
        onTap: onTapProfile,
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppTheme.radiusLg),
            border: Border.all(color: AppTheme.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.offline_bolt_rounded,
                    color: AppTheme.primaryLight,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _offlineProfileDisplay(context, profile),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                            color: AppTheme.primaryLight,
                          ),
                    ),
                  ),
                  const Icon(
                    Icons.tune_rounded,
                    size: 17,
                    color: AppTheme.textSecondary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                profile.description,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 10),
              ...profile.highlights.map(
                (item) => Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(top: 3),
                        child: Icon(
                          Icons.check_circle_outline_rounded,
                          size: 14,
                          color: AppTheme.connected,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          item,
                          style: const TextStyle(
                            color: AppTheme.textSecondary,
                            fontSize: 12,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SelectionNoticeCard extends StatelessWidget {
  final String message;
  final VoidCallback onClose;

  const _SelectionNoticeCard({
    required this.message,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: AppTheme.connecting.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(AppTheme.radiusMd),
        border: Border.all(
          color: AppTheme.connecting.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.info_outline_rounded,
              size: 17,
              color: AppTheme.connecting,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: AppTheme.textPrimary,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: onClose,
            borderRadius: BorderRadius.circular(AppTheme.radiusPill),
            child: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppTheme.textSecondary,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyServersHint extends StatelessWidget {
  final VoidCallback onRefresh;
  const _EmptyServersHint({required this.onRefresh});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.cloud_download_outlined,
            size: 36,
            color: AppTheme.textDisabled,
          ),
          const SizedBox(height: 10),
          Text(
            l10n.serversNotLoaded,
            style: const TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l10n.tapToRefreshServers,
            style: const TextStyle(
              fontSize: 12,
              color: AppTheme.textSecondary,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.download_rounded, size: 17),
              label: Text(l10n.downloadServers),
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Шторки выбора маршрутизации и профиля деблокера ──────────────────────────

class _RoutingSheet extends StatelessWidget {
  final TunnelProvider tunnel;
  const _RoutingSheet({required this.tunnel});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: AppTheme.borderHighlight,
                borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              l10n.routingModeTitle,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.routingModeSubtitle,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            ...RoutingMode.values.map((mode) {
              final selected = tunnel.routingMode == mode;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    tunnel.setRoutingMode(mode);
                    Navigator.pop(context);
                  },
                  tileColor: selected
                      ? AppTheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    side: BorderSide(
                      color: selected ? AppTheme.primary : AppTheme.border,
                    ),
                  ),
                  leading: Icon(
                    _routingIcon(mode),
                    color: selected
                        ? AppTheme.primaryLight
                        : AppTheme.textSecondary,
                  ),
                  title: Text(
                    _routingModeDisplay(context, mode),
                    style: TextStyle(
                      color: selected
                          ? AppTheme.primaryLight
                          : AppTheme.textPrimary,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  subtitle: Text(
                    _routingModeDescription(context, mode),
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  trailing: selected
                      ? const Icon(
                          Icons.check_rounded,
                          color: AppTheme.primaryLight,
                        )
                      : null,
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  IconData _routingIcon(RoutingMode mode) {
    switch (mode) {
      case RoutingMode.global:
        return Icons.public_rounded;
      case RoutingMode.ruleBased:
        return Icons.filter_alt_rounded;
      case RoutingMode.smart:
        return Icons.auto_awesome_rounded;
      case RoutingMode.bypassLan:
        return Icons.wifi_rounded;
      case RoutingMode.ruleBasedRu:
        return Icons.flag_rounded;
    }
  }
}

class _DeblockProfileSheet extends StatelessWidget {
  final TunnelProvider tunnel;

  const _DeblockProfileSheet({required this.tunnel});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: AppTheme.borderHighlight,
                borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              _t(context, 'Профиль деблокера', 'Deblocker profile'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 4),
            Text(
              _t(
                context,
                'Выберите режим работы деблокера',
                'Select deblocker mode',
              ),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 14),
            ...OfflineDeblockProfile.values.map((profile) {
              final selected = tunnel.offlineDeblockProfile == profile;
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  onTap: () {
                    HapticFeedback.selectionClick();
                    tunnel.setOfflineDeblockProfile(profile);
                    Navigator.pop(context);
                  },
                  tileColor: selected
                      ? AppTheme.primary.withValues(alpha: 0.14)
                      : Colors.transparent,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppTheme.radiusMd),
                    side: BorderSide(
                      color: selected ? AppTheme.primary : AppTheme.border,
                    ),
                  ),
                  leading: Icon(
                    Icons.offline_bolt_rounded,
                    color: selected
                        ? AppTheme.primaryLight
                        : AppTheme.textSecondary,
                  ),
                  title: Text(
                    _offlineProfileDisplay(context, profile),
                    style: TextStyle(
                      color: selected
                          ? AppTheme.primaryLight
                          : AppTheme.textPrimary,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  trailing: selected
                      ? const Icon(
                          Icons.check_rounded,
                          color: AppTheme.primaryLight,
                        )
                      : null,
                ),
              );
            }),
          ],
        ),
      ),
    );
  }
}
