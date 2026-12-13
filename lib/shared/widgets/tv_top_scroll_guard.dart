import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Wraps a vertical scroll view so pressing D-pad Up from its topmost
/// focusable widget scrolls smoothly back to `offset = 0` when a
/// non-focusable header (title, banner, bio, description) sits above it.
class TvTopScrollGuard extends StatefulWidget {
  const TvTopScrollGuard({
    required this.builder,
    this.controller,
    super.key,
  });

  final ScrollController? controller;
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<TvTopScrollGuard> createState() => _TvTopScrollGuardState();
}

class _TvTopScrollGuardState extends State<TvTopScrollGuard> {
  ScrollController? _ownedController;

  ScrollController get _controller =>
      widget.controller ?? (_ownedController ??= ScrollController());

  @override
  void didUpdateWidget(TvTopScrollGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != null && _ownedController != null) {
      _ownedController!.dispose();
      _ownedController = null;
    }
  }

  @override
  void dispose() {
    _ownedController?.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final controller = _controller;
    if (!controller.hasClients || controller.offset <= 0.5) {
      return KeyEventResult.ignored;
    }
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;

    final currentRect = current.rect;
    final hasFocusableAbove = node.traversalDescendants.any((candidate) {
      if (candidate == current || !candidate.canRequestFocus) return false;
      final r = candidate.rect;
      if (r.width <= 0 || r.height <= 0) return false;
      return r.bottom <= currentRect.top + 4;
    });

    if (hasFocusableAbove) {
      return KeyEventResult.ignored;
    }

    unawaited(
      controller.animateTo(
        0.0,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOutCubic,
      ),
    );
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      skipTraversal: true,
      canRequestFocus: false,
      onKeyEvent: _handleKeyEvent,
      child: widget.builder(context, _controller),
    );
  }
}
