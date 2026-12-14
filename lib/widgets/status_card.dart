import 'dart:async';
import 'package:flutter/material.dart';
import '../l10n/app_strings.dart';
import '../models/deblocker_runtime_bundle.dart';
import '../models/offline_deblock_profile.dart';
import '../models/proxy_profile.dart';
import '../models/routing_mode.dart';
import '../models/tunnel_status.dart';
import '../theme/app_theme.dart';

String _t(BuildContext context, String ru, String en) {
  return context.l10n.isRussian ? ru : en;
}

/// Карточка статуса соединения: компактная капсула в простое и информативная
/// панель с живым таймером сессии, пингом и протоколом при подключении.
class StatusCard extends StatelessWidget {
  final TunnelStatus status;
  final DateTime? connectedSince;
  final ProxyProfile? activeProfile;
  final String? activeCountryName;
  final String? activeFlagEmoji;
  final OfflineDeblockProfile? offlineDeblockProfile;
  final DeblockerRuntimeBundle? deblockerRuntimeBundle;
  final bool strictAllowlistModeEnabled;

  const StatusCard({
    super.key,
    required this.status,
    this.connectedSince,
    this.activeProfile,
    this.activeCountryName,
    this.activeFlagEmoji,
    this.offlineDeblockProfile,
    this.deblockerRuntimeBundle,
    this.strictAllowlistModeEnabled = false,
  });

  @override
  Widget build(BuildContext context) {
    final isConnected = status.state == TunnelState.connected;
    final isError = status.state == TunnelState.error;
    final isStopped = status.state == TunnelState.stopped;

    // В состоянии простоя не рисуем громоздкую пустую коробку —
    // показываем аккуратную ошибку или компактную капсулу статуса (например, паузу).
    if (isStopped && status.statusText.trim().isEmpty) {
      return const SizedBox.shrink();
    }

    if (isStopped) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.surface.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(AppTheme.radiusPill),
          border: Border.all(color: AppTheme.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.pause_circle_outline_rounded,
              size: 15,
              color: AppTheme.connecting,
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                status.statusText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppTheme.textPrimary,
                      fontWeight: FontWeight.w500,
                    ),
              ),
            ),
          ],
        ),
      );
    }

    if (status.state == TunnelState.connecting) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: AppTheme.connecting.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(AppTheme.radiusPill),
          border: Border.all(
            color: AppTheme.connecting.withValues(alpha: 0.35),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: AppTheme.connecting,
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                status.statusText.isNotEmpty
                    ? status.statusText
                    : _t(context, 'Подключение…', 'Connecting...'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: AppTheme.connecting,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ),
          ],
        ),
      );
    }

    if (isError) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: AppTheme.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppTheme.radiusLg),
          border: Border.all(color: AppTheme.error.withValues(alpha: 0.4)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 1),
              child: Icon(
                Icons.error_outline_rounded,
                size: 18,
                color: AppTheme.error,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    status.statusText.isNotEmpty
                        ? status.statusText
                        : _t(context, 'Ошибка подключения', 'Connection error'),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: AppTheme.error,
                          fontSize: 14,
                        ),
                  ),
                  if (status.errorMessage.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      status.errorMessage,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: AppTheme.textPrimary.withValues(alpha: 0.85),
                            fontSize: 12,
                          ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    // ── Подключённое состояние ──────────────────────────────────────────────
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(AppTheme.radiusLg),
        border: Border.all(
          color: AppTheme.connected.withValues(alpha: 0.32),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Заголовок: индикатор статуса + живой таймер сессии
          Row(
            children: [
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppTheme.connected,
                  boxShadow: [
                    BoxShadow(
                      color: AppTheme.connected.withValues(alpha: 0.55),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  status.statusText.isNotEmpty
                      ? status.statusText
                      : _t(context, 'Защищено', 'Protected'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: AppTheme.connected,
                      ),
                ),
              ),
              if (isConnected && connectedSince != null)
                _SessionTimerPill(startedAt: connectedSince!),
            ],
          ),

          if (activeProfile != null) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),

            // Быстрые чипы: протокол + задержка + страна
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _MetricChip(
                  icon: Icons.security_rounded,
                  label: activeProfile!.protocolLabel,
                  accent: AppTheme.protocolColor(activeProfile!.protocol),
                ),
                if (status.latencyMs >= 0)
                  _MetricChip(
                    icon: Icons.speed_rounded,
                    label: '${status.latencyMs} ${_t(context, 'мс', 'ms')}',
                    accent: _latencyColor(status.latencyMs),
                    tabular: true,
                  ),
                if (activeCountryName != null &&
                    activeCountryName!.trim().isNotEmpty)
                  _MetricChip(
                    icon: Icons.public_rounded,
                    label:
                        '${activeFlagEmoji != null && activeFlagEmoji!.isNotEmpty ? '${activeFlagEmoji!} ' : ''}${activeCountryName!}',
                    accent: AppTheme.textPrimary,
                  ),
              ],
            ),
            const SizedBox(height: 12),

            _InfoRow(
              icon: Icons.dns_rounded,
              label: _t(context, 'Сервер', 'Server'),
              value: '${activeProfile!.server}:${activeProfile!.port}',
              mono: true,
            ),
            const SizedBox(height: 8),
            _InfoRow(
              icon: Icons.route_rounded,
              label: _t(context, 'Маршрут', 'Route'),
              value: _routingName(context, status.routingMode),
            ),
          ],

          if (offlineDeblockProfile != null) ...[
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 12),
            _InfoRow(
              icon: Icons.tune_rounded,
              label: _t(context, 'Профиль', 'Profile'),
              value: _profileName(context, offlineDeblockProfile!),
            ),
            const SizedBox(height: 8),
            _InfoRow(
              icon: Icons.shield_rounded,
              label: _t(context, 'Режим', 'Mode'),
              value: _runtimeStatus(context, offlineDeblockProfile!),
            ),
            if (deblockerRuntimeBundle != null) ...[
              const SizedBox(height: 8),
              _InfoRow(
                icon: Icons.alt_route_rounded,
                label: _t(context, 'Канал', 'Channel'),
                value:
                    '${_deliveryModeLabel(context, deblockerRuntimeBundle!.deliveryMode)}${strictAllowlistModeEnabled ? ' • ${_t(context, 'надёжный', 'strict')}' : ''}',
              ),
            ],
          ],
        ],
      ),
    );
  }

  Color _latencyColor(int ms) {
    if (ms < 150) return AppTheme.connected;
    if (ms < 400) return AppTheme.connecting;
    return AppTheme.error;
  }

  String _routingName(BuildContext context, RoutingMode mode) {
    switch (mode) {
      case RoutingMode.global:
        return _t(context, 'Глобальный', 'Global');
      case RoutingMode.ruleBased:
        return _t(context, 'Обход блокировок', 'Bypass blocks');
      case RoutingMode.smart:
        return _t(context, 'Умная маршрутизация', 'Smart Routing');
      case RoutingMode.bypassLan:
        return _t(context, 'Весь трафик + LAN', 'All traffic + LAN');
      case RoutingMode.ruleBasedRu:
        return _t(context, 'Только RU через VPN', 'Only RU via VPN');
    }
  }

  String _profileName(BuildContext context, OfflineDeblockProfile profile) {
    switch (profile) {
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

  String _runtimeStatus(BuildContext context, OfflineDeblockProfile profile) {
    switch (profile) {
      case OfflineDeblockProfile.soft:
        return _t(context, 'DNS усилен', 'DNS hardened');
      case OfflineDeblockProfile.balanced:
        return _t(context, 'DNS усилен, QUIC ограничен',
            'DNS hardened, QUIC limited');
      case OfflineDeblockProfile.hybrid:
        return _t(context, 'WARP fallback для фильтрации',
            'WARP fallback for filtering');
      case OfflineDeblockProfile.aggressive:
        return _t(context, 'DNS усилен, UDP и IPv6 ограничены',
            'DNS hardened, UDP and IPv6 limited');
      case OfflineDeblockProfile.ultra:
        return _t(context, 'DNS усилен, транспорт жёстко ограничен',
            'DNS hardened, transport strictly limited');
      case OfflineDeblockProfile.custom:
        return _t(context, 'Настроено вручную', 'Configured manually');
    }
  }

  String _deliveryModeLabel(BuildContext context, DeblockerDeliveryMode mode) {
    switch (mode) {
      case DeblockerDeliveryMode.allowlistedIngress:
        return _t(context, 'Выделенный канал', 'Dedicated channel');
      case DeblockerDeliveryMode.warpHybridLegacy:
        return _t(context, 'Cloudflare (резерв)', 'Cloudflare (fallback)');
      case DeblockerDeliveryMode.directOnly:
        return _t(context, 'Без проксирования', 'No proxying');
    }
  }
}

class _SessionTimerPill extends StatefulWidget {
  final DateTime startedAt;

  const _SessionTimerPill({required this.startedAt});

  @override
  State<_SessionTimerPill> createState() => _SessionTimerPillState();
}

class _SessionTimerPillState extends State<_SessionTimerPill> {
  Timer? _timer;
  Duration _elapsed = Duration.zero;

  @override
  void initState() {
    super.initState();
    _syncElapsed();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(_syncElapsed);
      }
    });
  }

  @override
  void didUpdateWidget(_SessionTimerPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.startedAt != widget.startedAt) {
      _syncElapsed();
    }
  }

  void _syncElapsed() {
    final diff = DateTime.now().difference(widget.startedAt);
    _elapsed = diff.isNegative ? Duration.zero : diff;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hours = _elapsed.inHours.toString().padLeft(2, '0');
    final minutes = (_elapsed.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (_elapsed.inSeconds % 60).toString().padLeft(2, '0');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.connected.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppTheme.radiusPill),
        border: Border.all(
          color: AppTheme.connected.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.timer_outlined,
            size: 13,
            color: AppTheme.connected,
          ),
          const SizedBox(width: 5),
          Text(
            '$hours:$minutes:$seconds',
            style: AppTheme.monoStyle.copyWith(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppTheme.connected,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color accent;
  final bool tabular;

  const _MetricChip({
    required this.icon,
    required this.label,
    required this.accent,
    this.tabular = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.11),
        borderRadius: BorderRadius.circular(AppTheme.radiusSm),
        border: Border.all(color: accent.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: accent),
          const SizedBox(width: 5),
          Text(
            label,
            style: (tabular ? AppTheme.tabularStyle : const TextStyle())
                .copyWith(
              color: accent,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool mono;

  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.mono = false,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(icon, size: 15, color: AppTheme.textSecondary),
        const SizedBox(width: 8),
        Text(
          label,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 12),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.end,
            style: (mono ? AppTheme.monoStyle : const TextStyle()).copyWith(
              color: AppTheme.textPrimary,
              fontSize: mono ? 12 : 13,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
