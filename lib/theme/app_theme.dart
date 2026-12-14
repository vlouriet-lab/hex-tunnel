import 'package:flutter/material.dart';

/// Тёмная кибер-фиолетовая дизайн-система приложения Hex Tunnel.
class AppTheme {
  AppTheme._();

  // ── Анимации ──────────────────────────────────────────────────────────────

  static const Duration motionFast = Duration(milliseconds: 220);
  static const Duration motionMedium = Duration(milliseconds: 360);
  static const Duration motionPulse = Duration(milliseconds: 2200);
  static const Curve standardCurve = Curves.easeOutCubic;
  static const Curve emphasizedCurve = Curves.easeInOutCubicEmphasized;

  // ── Единая шкала скруглений ───────────────────────────────────────────────

  static const double radiusLg = 18.0; // Основные карточки и контейнеры
  static const double radiusMd = 12.0; // Плитки, поля ввода, кнопки
  static const double radiusSm = 8.0; // Бейджи и компактные элементы
  static const double radiusPill = 999.0; // Чипы и капсулы

  // ── Цветовая палитра ──────────────────────────────────────────────────────

  static const Color background = Color(0xFF090918); // Глубокий ночной индиго
  static const Color surface = Color(0xFF121129); // Поверхность карточек
  static const Color surfaceVariant =
      Color(0xFF1A1836); // Поверхность интерактивных элементов
  static const Color surfaceElevated =
      Color(0xFF1F1C40); // Приподнятые элементы / active states

  static const Color primary = Color(0xFF7C3AED); // Фиолетовый акцент
  static const Color primaryLight = Color(0xFFA78BFA); // Светлый акцент
  static const Color primaryDark = Color(0xFF5B21B6); // Глубокий акцент
  static const Color primaryGlow = Color(0x457C3AED); // Свечение CTA

  static const Color connected = Color(0xFF10B981); // Изумрудный — подключено
  static const Color connecting = Color(0xFFF59E0B); // Янтарный — подключение
  static const Color disconnected = Color(0xFF433C6B); // Приглушённый индиго
  static const Color error = Color(0xFFEF4444); // Красный — ошибка
  static const Color warning = Color(0xFFF59E0B); // Предупреждение

  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFF9CA3AF);
  static const Color textDisabled = Color(0xFF64748B);

  static const Color hexLine = Color(0x18A855F7); // Линии гексагонов
  static const Color hexLineBright = Color(0x32A855F7);
  static const Color border = Color(0xFF221F44);
  static const Color borderHighlight = Color(0xFF36306B);

  // ── Специализированные стили текста ───────────────────────────────────────

  /// Табличные цифры для таймеров, задержек и счётчиков (без дёргания ширины).
  static const TextStyle tabularStyle = TextStyle(
    fontFeatures: [FontFeature.tabularFigures()],
  );

  /// Моноширинный стиль для IP-адресов, портов, доменов и маскированных URL.
  static const TextStyle monoStyle = TextStyle(
    fontFamily: 'monospace',
    fontFeatures: [FontFeature.tabularFigures()],
  );

  /// Единый цвет бейджа для каждого VPN-протокола.
  static Color protocolColor(String protocol) {
    switch (protocol.toLowerCase()) {
      case 'vless':
        return primaryLight;
      case 'ss':
      case 'shadowsocks':
        return const Color(0xFF38BDF8);
      case 'trojan':
        return connected;
      case 'tuic':
        return connecting;
      case 'hysteria':
      case 'hysteria2':
        return const Color(0xFFF472B6);
      case 'vmess':
        return const Color(0xFF818CF8);
      case 'wireguard':
      case 'awg':
        return const Color(0xFF2DD4BF);
      case 'ssh':
      case 'socks':
      case 'http':
        return const Color(0xFFFB923C);
      default:
        return textSecondary;
    }
  }

  // ── ThemeData ─────────────────────────────────────────────────────────────

  static ThemeData get dark {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: background,
      splashFactory: InkRipple.splashFactory,
      splashColor: primary.withValues(alpha: 0.12),
      highlightColor: primary.withValues(alpha: 0.06),
      colorScheme: const ColorScheme.dark(
        primary: primary,
        onPrimary: Color(0xFFFFFFFF),
        secondary: primaryLight,
        onSecondary: Color(0xFFFFFFFF),
        surface: surface,
        onSurface: textPrimary,
        error: error,
        onError: Color(0xFFFFFFFF),
      ),
      textTheme: const TextTheme(
        headlineLarge: TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w700,
          color: textPrimary,
          letterSpacing: -0.6,
        ),
        headlineMedium: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          color: textPrimary,
          letterSpacing: -0.3,
        ),
        titleLarge: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: textPrimary,
          letterSpacing: -0.2,
        ),
        titleMedium: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: textPrimary,
          letterSpacing: 0.05,
        ),
        bodyLarge: TextStyle(
          fontSize: 15,
          color: textPrimary,
          height: 1.35,
        ),
        bodyMedium: TextStyle(
          fontSize: 13,
          color: textSecondary,
          height: 1.35,
        ),
        labelSmall: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: textSecondary,
          letterSpacing: 0.7,
        ),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: surface,
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: textPrimary,
          letterSpacing: -0.2,
        ),
      ),
      bottomNavigationBarTheme: const BottomNavigationBarThemeData(
        backgroundColor: surface,
        selectedItemColor: primaryLight,
        unselectedItemColor: textDisabled,
        type: BottomNavigationBarType.fixed,
        elevation: 0,
      ),
      cardTheme: const CardThemeData(
        color: surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radiusLg)),
        ),
        margin: EdgeInsets.zero,
      ),
      dividerTheme: const DividerThemeData(
        color: border,
        thickness: 1,
        space: 0,
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          animationDuration: motionFast,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          animationDuration: motionFast,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          animationDuration: motionFast,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(radiusMd),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          animationDuration: motionFast,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surfaceVariant,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          borderSide: const BorderSide(color: primary, width: 1.5),
        ),
        labelStyle: const TextStyle(color: textSecondary),
        hintStyle: const TextStyle(color: textDisabled),
      ),
      listTileTheme: const ListTileThemeData(
        tileColor: Colors.transparent,
        textColor: textPrimary,
        iconColor: textSecondary,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(radiusMd)),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surfaceElevated,
        contentTextStyle: const TextStyle(color: textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusMd),
          side: const BorderSide(color: borderHighlight),
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}
