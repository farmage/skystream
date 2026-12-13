import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'storage_service.dart';

part 'settings_repository.g.dart';

@Riverpod(keepAlive: true)
SettingsRepository settingsRepository(Ref ref) {
  return SettingsRepository(ref.watch(storageServiceProvider));
}

class SettingsRepository {
  final StorageService _storageService;

  SettingsRepository(this._storageService);

  Future<void> saveThemeMode(String mode) async {
    await _storageService.saveThemeMode(mode);
  }

  String? getThemeMode() {
    return _storageService.getThemeMode();
  }

  Future<void> setSidebarExpanded(bool expanded) async {
    await _storageService.setSidebarExpanded(expanded);
  }

  bool? getSidebarExpanded() {
    return _storageService.getSidebarExpanded();
  }

  Future<void> setFullScreenMode(bool enabled) async {
    await _storageService.setFullScreenMode(enabled);
  }

  bool? getFullScreenMode() {
    return _storageService.getFullScreenMode();
  }

  Future<void> setDefaultHomeScreen(String path) async {
    await _storageService.setDefaultHomeScreen(path);
  }

  String getDefaultHomeScreen() {
    return _storageService.getDefaultHomeScreen();
  }

  Future<void> setDownloadDirectory(String? path) =>
      _storageService.setDownloadDirectory(path);

  String? getDownloadDirectory() => _storageService.getDownloadDirectory();

  Future<void> setDownloadConcurrency(int value) =>
      _storageService.setDownloadConcurrency(value);

  int getDownloadConcurrency() => _storageService.getDownloadConcurrency();

  Future<void> setDownloadChunks(int value) =>
      _storageService.setDownloadChunks(value);

  int getDownloadChunks() => _storageService.getDownloadChunks();

  /// User-supplied TMDB API key. Empty string means "not set" — callers fall
  /// back to the compile-time `--dart-define=TMDB_API_KEY` value.
  static const String kTmdbApiKey = 'tmdb_api_key';

  Future<void> setTmdbApiKey(String value) =>
      _storageService.setString(kTmdbApiKey, value.isEmpty ? null : value);

  String getTmdbApiKey() => _storageService.getString(kTmdbApiKey) ?? '';

  /// User-supplied Gemini Developer API key. Empty string means "not set" —
  /// callers fall back to the compile-time `--dart-define=GEMINI_API_KEY`.
  static const String kGeminiApiKey = 'gemini_api_key';

  Future<void> setGeminiApiKey(String value) =>
      _storageService.setString(kGeminiApiKey, value.isEmpty ? null : value);

  String getGeminiApiKey() => _storageService.getString(kGeminiApiKey) ?? '';

  Future<void> setTitlePosition(String position) async {
    await _storageService.setTitlePosition(position);
  }

  String getTitlePosition() {
    return _storageService.getTitlePosition();
  }

  Future<void> setDevLoadAssets(bool enabled) async {
    await _storageService.setDevLoadAssets(enabled);
  }

  bool getDevLoadAssets() {
    return _storageService.getDevLoadAssets();
  }

  Future<void> setDevQoeLog(bool enabled) async {
    await _storageService.setDevQoeLog(enabled);
  }

  bool getDevQoeLog() {
    return _storageService.getDevQoeLog();
  }

  Future<void> setActiveProviderId(String? id) =>
      _storageService.setActiveProviderId(id);

  String? getActiveProviderId() {
    return _storageService.getActiveProviderId();
  }

  Future<void> setCustomBaseUrl(String packageName, String? url) =>
      _storageService.setCustomBaseUrl(packageName, url);

  String? getCustomBaseUrl(String packageName) =>
      _storageService.getCustomBaseUrl(packageName);

  static String _scopedKey(String prefix, List<String> parts) {
    final encoded = parts.map(Uri.encodeComponent).join(':');
    final raw = '$prefix:$encoded';
    if (raw.length <= 240) return raw;
    return '$prefix:h:${md5.convert(utf8.encode(raw))}';
  }

  String? getTitleVariant(String packageName, String titleId) {
    if (packageName.isEmpty || titleId.isEmpty) return null;
    final val = _storageService.getString(
      _scopedKey('title_variant', [packageName, titleId]),
    );
    return (val == null || val.isEmpty) ? null : val;
  }

  Future<void> setTitleVariant(
    String packageName,
    String titleId,
    String? variantId,
  ) async {
    if (packageName.isEmpty || titleId.isEmpty) return;
    final clean = (variantId == null || variantId.isEmpty) ? null : variantId;
    await _storageService.setString(
      _scopedKey('title_variant', [packageName, titleId]),
      clean,
    );
  }

  String? getVariantQuality(
    String packageName,
    String titleId,
    String variantId,
  ) {
    if (packageName.isEmpty || titleId.isEmpty || variantId.isEmpty) {
      return null;
    }
    final val = _storageService.getString(
      _scopedKey('variant_quality', [packageName, titleId, variantId]),
    );
    return (val == null || val.isEmpty) ? null : val;
  }

  Future<void> setVariantQuality(
    String packageName,
    String titleId,
    String variantId,
    String? qualityKey,
  ) async {
    if (packageName.isEmpty || titleId.isEmpty || variantId.isEmpty) return;
    final clean =
        (qualityKey == null || qualityKey.isEmpty) ? null : qualityKey;
    await _storageService.setString(
      _scopedKey('variant_quality', [packageName, titleId, variantId]),
      clean,
    );
  }

  String? getGlobalPreferredQualityKey(String packageName) {
    if (packageName.isEmpty) return null;
    final val = _storageService.getString(
      _scopedKey('provider_quality', [packageName]),
    );
    return (val == null || val.isEmpty) ? null : val;
  }

  Future<void> setGlobalPreferredQualityKey(
    String packageName,
    String? qualityKey,
  ) async {
    if (packageName.isEmpty) return;
    final clean =
        (qualityKey == null || qualityKey.isEmpty) ? null : qualityKey;
    await _storageService.setString(
      _scopedKey('provider_quality', [packageName]),
      clean,
    );
  }

  Future<void> setLanguage(String lang) async {
    await _storageService.setLanguage(lang);
  }

  /// `null` when the user has never chosen a language - see
  /// [StorageService.getLanguage].
  String? getLanguage() {
    return _storageService.getLanguage();
  }

  Future<void> setExploreLanguage(String lang) async {
    await _storageService.setExploreLanguage(lang);
  }

  String getExploreLanguage() {
    return _storageService.getExploreLanguage();
  }

  Future<void> setWatchHistoryEnabled(bool enabled) async {
    await _storageService.setWatchHistoryEnabled(enabled);
  }

  bool isWatchHistoryEnabled() {
    return _storageService.isWatchHistoryEnabled();
  }

  Future<void> setSearchHistory(List<String> queries) async {
    await _storageService.setSearchHistory(queries);
  }

  List<String> getSearchHistory() {
    return _storageService.getSearchHistory();
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    await _storageService.setAlwaysOnTop(enabled);
  }

  bool isAlwaysOnTop() {
    return _storageService.isAlwaysOnTop();
  }

  Future<void> setGithubProxyEnabled(bool enabled) async {
    await _storageService.setGithubProxyEnabled(enabled);
  }

  bool isGithubProxyEnabled() {
    return _storageService.isGithubProxyEnabled();
  }

  Future<void> setIntroDbIntegrationEnabled(bool enabled) async {
    await _storageService.setIntroDbIntegrationEnabled(enabled);
  }

  bool isIntroDbIntegrationEnabled() {
    return _storageService.isIntroDbIntegrationEnabled();
  }

  Future<void> setAnimeSkipIntegrationEnabled(bool enabled) async {
    await _storageService.setAnimeSkipIntegrationEnabled(enabled);
  }

  bool isAnimeSkipIntegrationEnabled() {
    return _storageService.isAnimeSkipIntegrationEnabled();
  }

  Future<void> setPlayerSetting(String key, dynamic value) async {
    await _storageService.setPlayerSetting(key, value);
  }

  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    return _storageService.getPlayerSetting<T>(key, defaultValue: defaultValue);
  }

  Future<void> clearPreferences({bool keepRepos = true}) async {
    await _storageService.clearPreferences(keepRepos: keepRepos);
  }

  Future<void> deleteAllData() async {
    await _storageService.deleteAllData();
  }

  Future<int> computeImageVideoCacheBytes() =>
      _storageService.computeImageVideoCacheBytes();

  Future<void> clearImageVideoCache() => _storageService.clearImageVideoCache();
}
