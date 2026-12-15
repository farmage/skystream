/// Independent voice recognition language preference (decoupled from Android
/// system locale and TMDB metadata locale).
enum VoiceInputLanguageMode {
  systemDefault('auto', 'Auto (RU+EN)', null),
  russian('ru', 'RU', 'ru-RU'),
  english('en', 'EN', 'en-US'),
  spanish('es', 'ES', 'es-ES'),
  german('de', 'DE', 'de-DE'),
  french('fr', 'FR', 'fr-FR');

  const VoiceInputLanguageMode(this.storageKey, this.shortLabel, this.bcp47Tag);

  final String storageKey;
  final String shortLabel;
  final String? bcp47Tag;

  static VoiceInputLanguageMode fromStorageKey(String? key) {
    for (final mode in values) {
      if (mode.storageKey == key) return mode;
    }
    return VoiceInputLanguageMode.systemDefault;
  }
}

enum VoiceSessionPhase {
  idle,
  permissionRequesting,
  connecting,
  starting,
  listening,
  processing,
  error;

  static VoiceSessionPhase fromWire(String? value) {
    switch (value) {
      case 'permission_requesting':
        return VoiceSessionPhase.permissionRequesting;
      case 'connecting':
        return VoiceSessionPhase.connecting;
      case 'starting':
        return VoiceSessionPhase.starting;
      case 'listening':
        return VoiceSessionPhase.listening;
      case 'processing':
        return VoiceSessionPhase.processing;
      case 'error':
        return VoiceSessionPhase.error;
      case 'cancelled':
      case 'idle':
      default:
        return VoiceSessionPhase.idle;
    }
  }
}

class VoiceSessionState {
  final VoiceSessionPhase phase;
  final String partialText;
  final double rmsDb;
  final String? errorCode;
  final VoiceInputLanguageMode languageMode;

  const VoiceSessionState({
    this.phase = VoiceSessionPhase.idle,
    this.partialText = '',
    this.rmsDb = 0,
    this.errorCode,
    this.languageMode = VoiceInputLanguageMode.systemDefault,
  });

  bool get isVisible =>
      phase == VoiceSessionPhase.connecting ||
      phase == VoiceSessionPhase.starting ||
      phase == VoiceSessionPhase.listening ||
      phase == VoiceSessionPhase.processing ||
      phase == VoiceSessionPhase.error;

  /// True only once SpeechRecognizer is actively listening or finalizing
  /// (never during BLE remote mic pre-warm or startup).
  bool get isListening =>
      phase == VoiceSessionPhase.listening ||
      phase == VoiceSessionPhase.processing;

  VoiceSessionState copyWith({
    VoiceSessionPhase? phase,
    String? partialText,
    double? rmsDb,
    String? errorCode,
    bool clearError = false,
    VoiceInputLanguageMode? languageMode,
  }) {
    return VoiceSessionState(
      phase: phase ?? this.phase,
      partialText: partialText ?? this.partialText,
      rmsDb: rmsDb ?? this.rmsDb,
      errorCode: clearError ? null : (errorCode ?? this.errorCode),
      languageMode: languageMode ?? this.languageMode,
    );
  }
}
