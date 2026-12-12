import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../../l10n/generated/app_localizations.dart';
import '../../../../shared/focus/app_focus.dart';

/// Shows a TV/D-pad-friendly scrollable radio dialog for choosing an audio
/// translator / voice [AudioVariant].
///
/// Initial TV focus lands on the row matching [initialSelectedId] (or the first
/// row when none matches). Activating a row returns that [AudioVariant]; Back
/// or Cancel returns `null` without persisting or playing.
Future<AudioVariant?> showAudioVariantPickerDialog(
  BuildContext context,
  List<AudioVariant> variants, {
  String? initialSelectedId,
  String? title,
}) {
  if (variants.isEmpty) return Future.value(null);
  return showDialog<AudioVariant>(
    context: context,
    builder: (dialogContext) => _AudioVariantPickerDialog(
      variants: variants,
      initialSelectedId: initialSelectedId,
      title: title,
    ),
  );
}

class _AudioVariantPickerDialog extends StatefulWidget {
  final List<AudioVariant> variants;
  final String? initialSelectedId;
  final String? title;

  const _AudioVariantPickerDialog({
    required this.variants,
    this.initialSelectedId,
    this.title,
  });

  @override
  State<_AudioVariantPickerDialog> createState() =>
      _AudioVariantPickerDialogState();
}

class _AudioVariantPickerDialogState extends State<_AudioVariantPickerDialog> {
  late final int _initialIndex;
  late final List<GlobalKey> _rowKeys;

  @override
  void initState() {
    super.initState();
    final matched = widget.initialSelectedId == null
        ? -1
        : widget.variants.indexWhere((v) => v.id == widget.initialSelectedId);
    _initialIndex = matched >= 0 ? matched : 0;
    _rowKeys = List<GlobalKey>.generate(
      widget.variants.length,
      (_) => GlobalKey(),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _rowKeys[_initialIndex].currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.5,
          duration: Duration.zero,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    final isRu = Localizations.localeOf(context).languageCode.startsWith('ru');
    final heading = isRu ? 'Выберите озвучку' : 'Select Voice';

    return AlertDialog(
      surfaceTintColor: Colors.transparent,
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(heading),
          if (widget.title != null && widget.title!.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              widget.title!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      content: SizedBox(
        width: 420,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.58,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < widget.variants.length; i++)
                  _VariantRadioRow(
                    key: _rowKeys[i],
                    variant: widget.variants[i],
                    selected: widget.variants[i].id == widget.initialSelectedId,
                    autofocus: i == _initialIndex,
                    onSelect: () =>
                        Navigator.of(context).pop(widget.variants[i]),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}

class _VariantRadioRow extends StatefulWidget {
  final AudioVariant variant;
  final bool selected;
  final bool autofocus;
  final VoidCallback onSelect;

  const _VariantRadioRow({
    super.key,
    required this.variant,
    required this.selected,
    required this.autofocus,
    required this.onSelect,
  });

  @override
  State<_VariantRadioRow> createState() => _VariantRadioRowState();
}

class _VariantRadioRowState extends State<_VariantRadioRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final showFocus = showFocusIndicator(context, _focused);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Focus(
        autofocus: widget.autofocus,
        onFocusChange: (f) {
          if (_focused != f) setState(() => _focused = f);
        },
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.space ||
              key == LogicalKeyboardKey.gameButtonA) {
            widget.onSelect();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            canRequestFocus: false,
            onTap: widget.onSelect,
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: AppFocus.duration,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: widget.selected
                    ? colors.primary.withValues(alpha: 0.14)
                    : AppFocus.rowTint(context, focused: showFocus),
                borderRadius: BorderRadius.circular(12),
                border:
                    AppFocus.border(context, focused: showFocus) ??
                    Border.all(
                      color: widget.selected
                          ? colors.primary.withValues(alpha: 0.45)
                          : Colors.transparent,
                      width: AppFocus.ringWidth,
                    ),
              ),
              child: Row(
                children: [
                  Icon(
                    widget.selected
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: 20,
                    color: widget.selected
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      widget.variant.label,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        fontWeight: widget.selected
                            ? FontWeight.w700
                            : FontWeight.w500,
                        color: widget.selected
                            ? colors.primary
                            : colors.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
