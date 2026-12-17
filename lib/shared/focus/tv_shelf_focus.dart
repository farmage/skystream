import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Identifies a horizontal shelf and its entry card to the dashboard's D-pad
/// handler. It adds no focus stop of its own.
class TvShelfFocus extends StatelessWidget {
  const TvShelfFocus({
    super.key,
    required this.firstCard,
    required this.scrollController,
    required this.child,
  });

  final FocusNode firstCard;
  final ScrollController scrollController;
  final Widget child;

  static KeyEventResult handleVerticalKey(FocusNode scope, KeyEvent event) {
    final key = event.logicalKey;
    if ((event is! KeyDownEvent && event is! KeyRepeatEvent) ||
        (key != LogicalKeyboardKey.arrowUp &&
            key != LogicalKeyboardKey.arrowDown)) {
      return KeyEventResult.ignored;
    }

    final primary = FocusManager.instance.primaryFocus;
    final current = _shelfOf(primary);
    final rows = <TvShelfFocus, double>{};
    for (final node in scope.traversalDescendants) {
      final shelf = _shelfOf(node);
      if (shelf != null) {
        rows.putIfAbsent(shelf, () => node.rect.center.dy);
      }
    }
    final origin = rows[current];
    if (origin == null || primary == null) return KeyEventResult.ignored;

    TvShelfFocus? target;
    var closest = double.infinity;
    for (final entry in rows.entries) {
      final distance = key == LogicalKeyboardKey.arrowDown
          ? entry.value - origin
          : origin - entry.value;
      if (distance > 0 && distance < closest) {
        closest = distance;
        target = entry.key;
      }
    }
    if (target == null) return KeyEventResult.ignored;

    final node = target.firstCard;
    if (node.parent != null) {
      // CardsWrapper reveals the shelf with an animated scroll on focus.
      // Flutter's default traversal callback also scrolls, immediately.
      node.requestFocus();
    } else if (target.scrollController.hasClients) {
      // The first card may have been recycled after horizontally browsing
      // this shelf. Bring it back before requesting focus.
      final position = target.scrollController.position;
      position.jumpTo(position.minScrollExtent);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (FocusManager.instance.primaryFocus == primary &&
            node.parent != null) {
          node.requestFocus();
        }
      });
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static TvShelfFocus? _shelfOf(FocusNode? node) =>
      node?.context?.findAncestorWidgetOfExactType<TvShelfFocus>();

  @override
  Widget build(BuildContext context) => child;
}
