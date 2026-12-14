import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../l10n/app_strings.dart';
import '../providers/tunnel_provider.dart';
import '../theme/app_theme.dart';

String _t(BuildContext context, String ru, String en) {
  return context.l10n.isRussian ? ru : en;
}

/// Универсальная шторка быстрого добавления ключа или Happ-подписки (в 1 тап из буфера).
Future<bool> showQuickImportSheet(
  BuildContext context,
  TunnelProvider provider,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppTheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppTheme.radiusLg),
      ),
    ),
    builder: (_) => _QuickImportSheet(
      provider: provider,
      messenger: messenger,
    ),
  );
  return result == true;
}

class _QuickImportSheet extends StatefulWidget {
  final TunnelProvider provider;
  final ScaffoldMessengerState messenger;

  const _QuickImportSheet({
    required this.provider,
    required this.messenger,
  });

  @override
  State<_QuickImportSheet> createState() => _QuickImportSheetState();
}

class _QuickImportSheetState extends State<_QuickImportSheet> {
  final _controller = TextEditingController();
  String _errorText = '';
  bool _submitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pasteFromClipboard() async {
    HapticFeedback.selectionClick();
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      setState(() {
        _errorText = _t(context, 'Буфер обмена пуст', 'Clipboard is empty');
      });
      return;
    }
    setState(() {
      _controller.text = text;
      _errorText = '';
    });
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      setState(() {
        _errorText = _t(
          context,
          'Вставьте ссылку подписки или ключ',
          'Paste a subscription link or key',
        );
      });
      return;
    }

    HapticFeedback.lightImpact();
    setState(() {
      _submitting = true;
      _errorText = '';
    });

    final result = await widget.provider.importFromLinkOrUri(raw);
    if (!mounted) return;

    if (!result.ok) {
      setState(() {
        _submitting = false;
        _errorText = result.message;
      });
      return;
    }

    Navigator.of(context).pop(true);
    widget.messenger.showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: AppTheme.connected,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 12, 20, 18 + bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 38,
                height: 4,
                margin: const EdgeInsets.only(bottom: 16),
                decoration: BoxDecoration(
                  color: AppTheme.borderHighlight,
                  borderRadius: BorderRadius.circular(AppTheme.radiusPill),
                ),
              ),
            ),
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                  child: const Icon(
                    Icons.add_link_rounded,
                    color: AppTheme.primaryLight,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _t(
                          context,
                          'Добавить подписку или ключ',
                          'Add subscription or key',
                        ),
                        style: Theme.of(context).textTheme.titleLarge?.copyWith(
                              fontSize: 16,
                            ),
                      ),
                      Text(
                        _t(
                          context,
                          'Happ, Marzban, Remnawave, vless://, awg://, ss://',
                          'Happ, Marzban, Remnawave, vless://, awg://, ss://',
                        ),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              fontSize: 11,
                            ),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: _submitting ? null : _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste_rounded, size: 16),
                  label: Text(_t(context, 'Вставить', 'Paste')),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _controller,
              enabled: !_submitting,
              style: AppTheme.monoStyle.copyWith(
                color: AppTheme.textPrimary,
                fontSize: 12.5,
              ),
              minLines: 2,
              maxLines: 4,
              decoration: InputDecoration(
                hintText:
                    'https://host/sub/token  •  happ://add/...  •  vless://...',
                hintStyle: const TextStyle(
                  color: AppTheme.textDisabled,
                  fontSize: 12,
                ),
                errorText: _errorText.isNotEmpty ? _errorText : null,
                errorMaxLines: 3,
              ),
              onChanged: (_) {
                if (_errorText.isNotEmpty) {
                  setState(() => _errorText = '');
                }
              },
            ),
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _submitting ? null : _submit,
                icon: _submitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 18),
                label: Text(
                  _submitting
                      ? _t(context, 'Загрузка…', 'Loading...')
                      : _t(context, 'Импортировать', 'Import'),
                ),
                style: FilledButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
