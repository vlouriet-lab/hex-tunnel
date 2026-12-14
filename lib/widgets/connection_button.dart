import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/tunnel_status.dart';
import '../theme/app_theme.dart';

/// Большая круглая кнопка подключения с тактильным откликом и живым свечением.
class ConnectionButton extends StatefulWidget {
  final TunnelState state;
  final VoidCallback onTap;

  const ConnectionButton({
    super.key,
    required this.state,
    required this.onTap,
  });

  @override
  State<ConnectionButton> createState() => _ConnectionButtonState();
}

class _ConnectionButtonState extends State<ConnectionButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnim;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: AppTheme.motionPulse,
    );
    _pulseAnim = Tween<double>(begin: 0.92, end: 1.12).animate(
      CurvedAnimation(
        parent: _pulseController,
        curve: Curves.easeInOutSine,
      ),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateAnimation();
  }

  @override
  void didUpdateWidget(ConnectionButton old) {
    super.didUpdateWidget(old);
    if (old.state != widget.state) _updateAnimation();
  }

  void _updateAnimation() {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (!disableAnimations && widget.state == TunnelState.connecting) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      _pulseController.stop();
      _pulseController.value = 0.45;
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  Color get _ringColor {
    switch (widget.state) {
      case TunnelState.connected:
        return AppTheme.connected;
      case TunnelState.connecting:
        return AppTheme.connecting;
      case TunnelState.error:
        return AppTheme.error;
      case TunnelState.stopped:
        return AppTheme.primary.withValues(alpha: 0.65);
    }
  }

  Color get _glowColor {
    switch (widget.state) {
      case TunnelState.connected:
        return AppTheme.connected.withValues(alpha: 0.24);
      case TunnelState.connecting:
        return AppTheme.connecting.withValues(alpha: 0.22);
      case TunnelState.error:
        return AppTheme.error.withValues(alpha: 0.20);
      case TunnelState.stopped:
        return AppTheme.primary.withValues(alpha: 0.14);
    }
  }

  List<Color> get _innerGradientColors {
    switch (widget.state) {
      case TunnelState.connected:
        return const [Color(0xFF153B2F), Color(0xFF0B211A)];
      case TunnelState.connecting:
        return const [Color(0xFF332612), Color(0xFF1B150C)];
      case TunnelState.error:
        return const [Color(0xFF38161C), Color(0xFF1D0D12)];
      case TunnelState.stopped:
        return const [Color(0xFF231B4A), Color(0xFF13112B)];
    }
  }

  Color get _shadowColor {
    switch (widget.state) {
      case TunnelState.connected:
        return AppTheme.connected.withValues(alpha: 0.28);
      case TunnelState.connecting:
        return AppTheme.connecting.withValues(alpha: 0.22);
      case TunnelState.error:
        return AppTheme.error.withValues(alpha: 0.22);
      case TunnelState.stopped:
        return AppTheme.primary.withValues(alpha: 0.24);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final baseSize = (screenWidth * 0.46).clamp(144.0, 178.0);
    final outerPulseSize = baseSize - 4;
    final ringSize = baseSize - 22;
    final innerSize = baseSize - 38;
    final iconSize = (innerSize * 0.36).clamp(40.0, 50.0);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: (_) => setState(() => _pressed = true),
      onTapUp: (_) => setState(() => _pressed = false),
      onTapCancel: () => setState(() => _pressed = false),
      onTap: () {
        HapticFeedback.mediumImpact();
        widget.onTap();
      },
      child: AnimatedScale(
        scale: _pressed ? 0.94 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOutCubic,
        child: AnimatedBuilder(
          animation: _pulseAnim,
          builder: (context, child) {
            return SizedBox(
              width: baseSize,
              height: baseSize,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  // Внешний ореол (мягкий фиолетовый в idle, пульсирующий при подключении)
                  Transform.scale(
                    scale: widget.state == TunnelState.connecting
                        ? _pulseAnim.value
                        : 1.0,
                    child: AnimatedContainer(
                      duration: AppTheme.motionMedium,
                      curve: AppTheme.emphasizedCurve,
                      width: outerPulseSize,
                      height: outerPulseSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            _glowColor,
                            _glowColor.withValues(alpha: 0.0),
                          ],
                          stops: const [0.45, 1.0],
                        ),
                      ),
                    ),
                  ),

                  // Среднее кольцо-ободок
                  AnimatedContainer(
                    duration: AppTheme.motionMedium,
                    curve: AppTheme.emphasizedCurve,
                    width: ringSize,
                    height: ringSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _ringColor,
                        width: widget.state == TunnelState.stopped ? 1.8 : 2.2,
                      ),
                      color: Colors.transparent,
                    ),
                  ),

                  // Основной круг кнопки
                  AnimatedContainer(
                    duration: AppTheme.motionMedium,
                    curve: AppTheme.emphasizedCurve,
                    width: innerSize,
                    height: innerSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: _innerGradientColors,
                      ),
                      border: Border.all(
                        color: _ringColor.withValues(alpha: 0.35),
                        width: 1,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: _shadowColor,
                          blurRadius: widget.state == TunnelState.connected
                              ? 28
                              : 20,
                          spreadRadius: widget.state == TunnelState.connected
                              ? 3
                              : 1,
                        ),
                      ],
                    ),
                    child: Center(child: _buildIcon(iconSize)),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildIcon(double iconSize) {
    if (widget.state == TunnelState.connecting) {
      final loaderSize = (iconSize * 0.92).clamp(36.0, 46.0);
      return Stack(
        alignment: Alignment.center,
        children: [
          SizedBox(
            width: loaderSize,
            height: loaderSize,
            child: const CircularProgressIndicator(
              color: AppTheme.connecting,
              strokeWidth: 2.6,
            ),
          ),
          Icon(
            Icons.power_settings_new_rounded,
            size: iconSize * 0.55,
            color: AppTheme.connecting.withValues(alpha: 0.85),
          ),
        ],
      );
    }

    final (IconData icon, Color color) = switch (widget.state) {
      TunnelState.connected => (
          Icons.power_settings_new_rounded,
          AppTheme.connected,
        ),
      TunnelState.error => (
          Icons.warning_amber_rounded,
          AppTheme.error,
        ),
      _ => (
          Icons.power_settings_new_rounded,
          AppTheme.primaryLight,
        ),
    };

    return Icon(icon, size: iconSize, color: color);
  }
}
