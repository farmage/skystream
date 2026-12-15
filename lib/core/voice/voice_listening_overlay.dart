import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../shared/focus/app_focus.dart';
import 'voice_search_service.dart';
import 'voice_search_state.dart';

/// Mounts the lightweight TV Voice Listening overlay above the active route
/// without rebuilding the underlying screen tree.
class VoiceListeningHost extends StatelessWidget {
  final Widget child;

  const VoiceListeningHost({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(child: child),
        Positioned.fill(
          child: ValueListenableBuilder<VoiceSessionState>(
            valueListenable: VoiceSearchService.sessionState,
            builder: (context, state, _) {
              if (!state.isVisible) {
                return const SizedBox.shrink();
              }
              return _VoiceListeningOverlay(state: state);
            },
          ),
        ),
      ],
    );
  }
}

class _VoiceListeningOverlay extends StatefulWidget {
  final VoiceSessionState state;

  const _VoiceListeningOverlay({required this.state});

  @override
  State<_VoiceListeningOverlay> createState() => _VoiceListeningOverlayState();
}

class _VoiceListeningOverlayState extends State<_VoiceListeningOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  final FocusScopeNode _overlayScopeNode = FocusScopeNode(
    debugLabel: 'voice_overlay_scope',
  );
  final FocusNode _primaryActionNode = FocusNode(
    debugLabel: 'voice_primary_action',
  );
  final FocusNode _cancelActionNode = FocusNode(
    debugLabel: 'voice_cancel_action',
  );
  late final List<FocusNode> _langNodes = List.generate(
    VoiceInputLanguageMode.values.length,
    (i) => FocusNode(debugLabel: 'voice_lang_$i'),
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _primaryActionNode.requestFocus();
      }
    });
  }

  @override
  void didUpdateWidget(covariant _VoiceListeningOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.phase != widget.state.phase &&
        widget.state.phase == VoiceSessionPhase.error) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _primaryActionNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _overlayScopeNode.dispose();
    _primaryActionNode.dispose();
    _cancelActionNode.dispose();
    for (final n in _langNodes) {
      n.dispose();
    }
    super.dispose();
  }

  String _headline(VoiceSessionState state) {
    switch (state.phase) {
      case VoiceSessionPhase.connecting:
        return 'Connecting microphone…';
      case VoiceSessionPhase.starting:
        return 'Preparing voice recognition…';
      case VoiceSessionPhase.listening:
        return 'Listening…';
      case VoiceSessionPhase.processing:
        return 'Processing speech…';
      case VoiceSessionPhase.error:
        switch (state.errorCode) {
          case 'permission_denied':
            return 'Microphone permission denied';
          case 'remote_mic_unavailable':
            return 'Remote microphone not ready';
          case 'no_match':
          case 'timeout':
            return 'Didn’t catch that';
          case 'network':
            return 'Speech service offline';
          case 'previous_result_pending':
            return 'Finishing previous request…';
          case 'unavailable':
            return 'Voice search unavailable';
          default:
            return 'Voice recognition error';
        }
      case VoiceSessionPhase.permissionRequesting:
      case VoiceSessionPhase.idle:
        return '';
    }
  }

  String _subtitle(VoiceSessionState state) {
    if (state.phase == VoiceSessionPhase.error) {
      switch (state.errorCode) {
        case 'permission_denied':
          return 'Allow microphone access in Android TV settings, or continue using text search.';
        case 'remote_mic_unavailable':
          return 'Could not wake the Bluetooth remote microphone. Press OK to try again.';
        case 'no_match':
        case 'timeout':
          return 'Press OK to speak again, or switch the recognition language below.';
        case 'network':
          return 'Check your internet connection and press OK to retry.';
        default:
          return 'Press OK to try again, or Back to close.';
      }
    }
    if (state.phase == VoiceSessionPhase.connecting) {
      return 'Waking up remote microphone — please wait before speaking…';
    }
    if (state.phase == VoiceSessionPhase.starting) {
      return 'Almost ready…';
    }
    if (state.partialText.isNotEmpty) {
      return state.partialText;
    }
    return 'Speak a movie, actor, mood, or discovery request into your remote';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final state = widget.state;
    final isError = state.phase == VoiceSessionPhase.error;
    final isConnecting =
        state.phase == VoiceSessionPhase.connecting ||
        state.phase == VoiceSessionPhase.starting;
    final primaryColor = isError
        ? theme.colorScheme.error
        : (isConnecting ? const Color(0xFFF59E0B) : theme.colorScheme.primary);

    // Normalize rmsDb (-2..10 dB typical on Android) into 0.0..1.0 gracefully.
    final normalizedLevel = ((state.rmsDb + 2.0) / 12.0).clamp(0.0, 1.0);

    return FocusScope(
      node: _overlayScopeNode,
      autofocus: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent) {
          final key = event.logicalKey;
          if (key == LogicalKeyboardKey.escape ||
              key == LogicalKeyboardKey.goBack ||
              key == LogicalKeyboardKey.browserBack) {
            unawaited(VoiceSearchService.cancelVoiceSearch());
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.black.withValues(alpha: 0.72),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => unawaited(VoiceSearchService.cancelVoiceSearch()),
          child: Center(
            child: GestureDetector(
              onTap: () {},
              child: Container(
                width: 560,
                constraints: const BoxConstraints(maxWidth: 620),
                padding: const EdgeInsets.symmetric(
                  horizontal: 32,
                  vertical: 28,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF14161D),
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: primaryColor.withValues(alpha: 0.45),
                    width: 1.5,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.55),
                      blurRadius: 36,
                      offset: const Offset(0, 14),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Animated pulsing mic orb
                    AnimatedBuilder(
                      animation: _pulseController,
                      builder: (context, _) {
                        final idlePulse = state.isListening
                            ? _pulseController.value * 0.14
                            : 0.0;
                        final levelBoost =
                            state.phase == VoiceSessionPhase.listening
                            ? normalizedLevel * 0.24
                            : 0.0;
                        final scale = 1.0 + idlePulse + levelBoost;
                        return SizedBox(
                          width: 108,
                          height: 108,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Transform.scale(
                                scale: scale,
                                child: Container(
                                  width: 84,
                                  height: 84,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: primaryColor.withValues(
                                      alpha: state.isListening ? 0.22 : 0.14,
                                    ),
                                  ),
                                ),
                              ),
                              Container(
                                width: 68,
                                height: 68,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: primaryColor,
                                  boxShadow: [
                                    BoxShadow(
                                      color: primaryColor.withValues(
                                        alpha: 0.45,
                                      ),
                                      blurRadius: 20,
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  isError
                                      ? Icons.mic_off_rounded
                                      : (isConnecting
                                            ? Icons.bluetooth_searching_rounded
                                            : Icons.mic_rounded),
                                  size: 34,
                                  color: theme.colorScheme.onPrimary,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                    const SizedBox(height: 16),
                    Text(
                      _headline(state),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 10),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 160),
                      child: Text(
                        _subtitle(state),
                        key: ValueKey(_subtitle(state)),
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: state.partialText.isNotEmpty && !isError
                              ? Colors.white
                              : Colors.white70,
                          fontWeight: state.partialText.isNotEmpty && !isError
                              ? FontWeight.w500
                              : FontWeight.w400,
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),

                    // Language selector pills (RU / EN / ES / DE / FR / Auto)
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        for (
                          int i = 0;
                          i < VoiceInputLanguageMode.values.length;
                          i++
                        )
                          _LanguagePill(
                            mode: VoiceInputLanguageMode.values[i],
                            selected:
                                state.languageMode ==
                                VoiceInputLanguageMode.values[i],
                            focusNode: _langNodes[i],
                            onSelect: () => unawaited(
                              VoiceSearchService.setLanguageMode(
                                VoiceInputLanguageMode.values[i],
                                restartListening: true,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),

                    // Action row: Retry (on error) / Cancel
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (isError &&
                            state.errorCode != 'permission_denied') ...[
                          _OverlayActionButton(
                            focusNode: _primaryActionNode,
                            label: 'Try Again',
                            primary: true,
                            onPressed: () => unawaited(
                              VoiceSearchService.startVoiceSearch(),
                            ),
                          ),
                          const SizedBox(width: 12),
                          _OverlayActionButton(
                            focusNode: _cancelActionNode,
                            label: 'Cancel',
                            primary: false,
                            onPressed: () => unawaited(
                              VoiceSearchService.cancelVoiceSearch(),
                            ),
                          ),
                        ] else ...[
                          _OverlayActionButton(
                            focusNode: _primaryActionNode,
                            label: isError ? 'Close' : 'Cancel (Back)',
                            primary: false,
                            onPressed: () => unawaited(
                              VoiceSearchService.cancelVoiceSearch(),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LanguagePill extends StatefulWidget {
  final VoiceInputLanguageMode mode;
  final bool selected;
  final FocusNode focusNode;
  final VoidCallback onSelect;

  const _LanguagePill({
    required this.mode,
    required this.selected,
    required this.focusNode,
    required this.onSelect,
  });

  @override
  State<_LanguagePill> createState() => _LanguagePillState();
}

class _LanguagePillState extends State<_LanguagePill> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showFocus = showFocusIndicator(context, _focused);
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (v) => setState(() => _focused = v),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          widget.onSelect();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onSelect,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: showFocus
                ? theme.colorScheme.primary
                : (widget.selected
                      ? theme.colorScheme.primary.withValues(alpha: 0.24)
                      : Colors.white.withValues(alpha: 0.08)),
            border: Border.all(
              color: showFocus
                  ? Colors.white
                  : (widget.selected
                        ? theme.colorScheme.primary
                        : Colors.white.withValues(alpha: 0.16)),
              width: showFocus ? 2 : 1,
            ),
          ),
          child: Text(
            widget.mode.shortLabel,
            style: TextStyle(
              color: showFocus
                  ? theme.colorScheme.onPrimary
                  : (widget.selected ? Colors.white : Colors.white70),
              fontSize: 13,
              fontWeight: widget.selected || showFocus
                  ? FontWeight.w700
                  : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _OverlayActionButton extends StatefulWidget {
  final FocusNode focusNode;
  final String label;
  final bool primary;
  final VoidCallback onPressed;

  const _OverlayActionButton({
    required this.focusNode,
    required this.label,
    required this.primary,
    required this.onPressed,
  });

  @override
  State<_OverlayActionButton> createState() => _OverlayActionButtonState();
}

class _OverlayActionButtonState extends State<_OverlayActionButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final showFocus = showFocusIndicator(context, _focused);
    return Focus(
      focusNode: widget.focusNode,
      onFocusChange: (v) => setState(() => _focused = v),
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            (event.logicalKey == LogicalKeyboardKey.select ||
                event.logicalKey == LogicalKeyboardKey.enter ||
                event.logicalKey == LogicalKeyboardKey.space)) {
          widget.onPressed();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: GestureDetector(
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            color: showFocus || widget.primary
                ? theme.colorScheme.primary
                : Colors.white.withValues(alpha: 0.10),
            border: Border.all(
              color: showFocus
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.22),
              width: showFocus ? 2 : 1,
            ),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: showFocus || widget.primary
                  ? theme.colorScheme.onPrimary
                  : Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: 14,
            ),
          ),
        ),
      ),
    );
  }
}
