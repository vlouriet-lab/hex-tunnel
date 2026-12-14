import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'l10n/app_strings.dart';
import 'theme/app_theme.dart';
import 'providers/tunnel_provider.dart';
import 'screens/main_screen.dart';
import 'screens/servers_screen.dart';
import 'screens/settings_screen.dart';
import 'widgets/hex_background.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Принудительный портретный режим
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);
  // Прозрачный статус-бар
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: AppTheme.background,
    systemNavigationBarIconBrightness: Brightness.light,
  ));

  runApp(const HexTunnelApp());
}

class HexTunnelApp extends StatelessWidget {
  const HexTunnelApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => TunnelProvider()..init(),
      child: Selector<TunnelProvider, String>(
        selector: (_, tunnel) => tunnel.languageCode,
        builder: (context, languageCode, _) => MaterialApp(
          title: 'Hex Tunnel',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.dark,
          locale: Locale(languageCode),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: const [
            AppStrings.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: const _RootNavigator(),
        ),
      ),
    );
  }
}

class _RootNavigator extends StatefulWidget {
  const _RootNavigator();

  @override
  State<_RootNavigator> createState() => _RootNavigatorState();
}

class _RootNavigatorState extends State<_RootNavigator>
    with WidgetsBindingObserver {
  int _currentIndex = 0;
  bool _handlingDeepLink = false;
  TunnelProvider? _provider;

  void _openServersTab() {
    if (_currentIndex != 1) {
      setState(() => _currentIndex = 1);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<TunnelProvider>();
    if (!identical(_provider, provider)) {
      _provider?.removeListener(_checkPendingDeepLink);
      _provider = provider;
      _provider!.addListener(_checkPendingDeepLink);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _checkPendingDeepLink();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_provider?.refreshDueSubscriptions());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _provider?.removeListener(_checkPendingDeepLink);
    super.dispose();
  }

  void _checkPendingDeepLink() {
    if (!mounted || _handlingDeepLink) return;
    final provider = _provider;
    if (provider == null) return;
    final link = provider.consumePendingDeepLink();
    if (link == null || link.isEmpty) return;
    unawaited(_handleIncomingDeepLink(provider, link));
  }

  String _maskLinkForPreview(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.host.isEmpty) {
      return raw.length <= 36 ? raw : '${raw.substring(0, 24)}••••';
    }
    return '${uri.scheme}://${uri.host}/••••';
  }

  Future<void> _handleIncomingDeepLink(
    TunnelProvider provider,
    String link,
  ) async {
    _handlingDeepLink = true;
    try {
      final isRu = context.l10n.isRussian;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text(
            isRu ? 'Импорт подписки' : 'Import subscription',
            style: const TextStyle(color: Colors.white),
          ),
          content: Text(
            isRu
                ? 'Добавить ссылку подписки в Hex Tunnel?\n\n${_maskLinkForPreview(link)}'
                : 'Add this subscription link to Hex Tunnel?\n\n${_maskLinkForPreview(link)}',
            style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogCtx).pop(false),
              child: Text(isRu ? 'Отмена' : 'Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogCtx).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: Text(isRu ? 'Импортировать' : 'Import'),
            ),
          ],
        ),
      );

      if (confirmed != true || !mounted) return;

      final result = await provider.importFromLinkOrUri(link);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.message),
          backgroundColor: result.ok ? AppTheme.connected : Colors.redAccent,
          duration: const Duration(seconds: 3),
        ),
      );
      if (result.ok) {
        setState(() => _currentIndex = 1);
      }
    } finally {
      _handlingDeepLink = false;
      if (mounted && _provider?.pendingDeepLink != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _checkPendingDeepLink();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return HexBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: IndexedStack(
          index: _currentIndex,
          children: [
            MainScreen(onOpenServers: _openServersTab),
            const ServersScreen(),
            const SettingsScreen(),
          ],
        ),
        bottomNavigationBar: _HexBottomNav(
          currentIndex: _currentIndex,
          onTap: (i) {
            HapticFeedback.selectionClick();
            setState(() => _currentIndex = i);
          },
        ),
      ),
    );
  }
}

// ── Bottom navigation ──────────────────────────────────────────────────────

class _HexBottomNav extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;

  const _HexBottomNav({required this.currentIndex, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      decoration: BoxDecoration(
        color: AppTheme.surface.withValues(alpha: 0.96),
        border: const Border(
          top: BorderSide(
            color: AppTheme.border,
            width: 1,
          ),
        ),
      ),
      child: SafeArea(
        child: SizedBox(
          height: 64,
          child: Row(
            children: [
              _NavItem(
                icon: Icons.shield_outlined,
                activeIcon: Icons.shield_rounded,
                label: l10n.navProtection,
                selected: currentIndex == 0,
                onTap: () => onTap(0),
              ),
              _NavItem(
                icon: Icons.dns_outlined,
                activeIcon: Icons.dns_rounded,
                label: l10n.navServers,
                selected: currentIndex == 1,
                onTap: () => onTap(1),
              ),
              _NavItem(
                icon: Icons.settings_outlined,
                activeIcon: Icons.settings_rounded,
                label: l10n.navSettings,
                selected: currentIndex == 2,
                onTap: () => onTap(2),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  final IconData icon;
  final IconData activeIcon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _NavItem({
    required this.icon,
    required this.activeIcon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AnimatedContainer(
              duration: AppTheme.motionFast,
              curve: AppTheme.emphasizedCurve,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              decoration: BoxDecoration(
                color: selected
                    ? AppTheme.primary.withValues(alpha: 0.18)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppTheme.radiusPill),
              ),
              child: Icon(
                selected ? activeIcon : icon,
                color: selected ? AppTheme.primaryLight : AppTheme.textSecondary,
                size: 21,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: selected ? AppTheme.primaryLight : AppTheme.textSecondary,
                fontSize: 11,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
