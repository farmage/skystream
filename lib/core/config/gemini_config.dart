/// Compile-time and user-supplied Gemini Developer API configuration.
///
/// Mirrors [TmdbConfig]: a build-time key can be supplied via
/// `--dart-define=GEMINI_API_KEY=...`, while a user-supplied key saved in
/// Settings takes precedence and updates live without restarting the app.
class GeminiConfig {
  /// Gemini Developer API key baked in at build time, passed with
  /// `flutter build apk --dart-define=GEMINI_API_KEY=...`.
  static const String buildTimeApiKey = String.fromEnvironment(
    'GEMINI_API_KEY',
  );

  /// User-supplied key from Settings, mirrored here from storage at boot.
  static String _userApiKey = '';

  /// Effective Gemini API key: Settings override first, then build-time key.
  static String get apiKey =>
      _userApiKey.isNotEmpty ? _userApiKey : buildTimeApiKey;

  /// True when an API key is available from either Settings or build-time.
  static bool get isConfigured => apiKey.isNotEmpty;

  /// True when the key came from Settings rather than the build.
  static bool get usingUserApiKey => _userApiKey.isNotEmpty;

  /// Called at boot and whenever the user saves a new key in Settings.
  static void setUserApiKey(String? key) {
    _userApiKey = key?.trim() ?? '';
  }

  static const String baseUrl =
      'https://generativelanguage.googleapis.com/v1beta';

  /// Primary fast structured-output model (~2.2-2.5s latency).
  static const String defaultModel = 'gemini-3.5-flash-lite';

  /// Automatic fallback alias if the pinned model returns 404/429.
  static const String fallbackModel = 'gemini-flash-lite-latest';
}