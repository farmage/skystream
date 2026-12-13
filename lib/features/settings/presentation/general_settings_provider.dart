import 'dart:io';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/config/gemini_config.dart';
import '../../../core/config/tmdb_config.dart';
import '../../../core/storage/settings_repository.dart';

part 'general_settings_provider.g.dart';

class GeneralSettings {
  final bool watchHistoryEnabled;
  final String defaultHomeScreen;
  final bool githubProxyEnabled;
  final bool alwaysOnTop;
  final String titlePosition;
  final String? downloadDirectory;
  final int downloadConcurrency;
  final int downloadChunks;

  /// User-supplied TMDB API key. Empty means "fall back to the build-time
  /// `--dart-define=TMDB_API_KEY` value" (which may itself be empty).
  final String tmdbApiKey;

  /// User-supplied Gemini Developer API key. Empty means "fall back to the
  /// build-time `--dart-define=GEMINI_API_KEY` value".
  final String geminiApiKey;

  const GeneralSettings({
    this.watchHistoryEnabled = true,
    this.defaultHomeScreen = '/home',
    this.githubProxyEnabled = false,
    this.alwaysOnTop = false,
    this.titlePosition = 'below',
    this.downloadDirectory,
    this.downloadConcurrency = 3,
    this.downloadChunks = 1,
    this.tmdbApiKey = '',
    this.geminiApiKey = '',
  });

  GeneralSettings copyWith({
    bool? watchHistoryEnabled,
    String? defaultHomeScreen,
    bool? githubProxyEnabled,
    bool? alwaysOnTop,
    String? titlePosition,
    String? downloadDirectory,
    int? downloadConcurrency,
    int? downloadChunks,
    String? tmdbApiKey,
    String? geminiApiKey,
  }) {
    return GeneralSettings(
      watchHistoryEnabled: watchHistoryEnabled ?? this.watchHistoryEnabled,
      defaultHomeScreen: defaultHomeScreen ?? this.defaultHomeScreen,
      githubProxyEnabled: githubProxyEnabled ?? this.githubProxyEnabled,
      alwaysOnTop: alwaysOnTop ?? this.alwaysOnTop,
      titlePosition: titlePosition ?? this.titlePosition,
      downloadDirectory: downloadDirectory ?? this.downloadDirectory,
      downloadConcurrency: downloadConcurrency ?? this.downloadConcurrency,
      downloadChunks: downloadChunks ?? this.downloadChunks,
      tmdbApiKey: tmdbApiKey ?? this.tmdbApiKey,
      geminiApiKey: geminiApiKey ?? this.geminiApiKey,
    );
  }
}

@Riverpod(keepAlive: true)
class GeneralSettingsNotifier extends _$GeneralSettingsNotifier {
  @override
  GeneralSettings build() {
    final repository = ref.watch(settingsRepositoryProvider);
    return GeneralSettings(
      watchHistoryEnabled: repository.isWatchHistoryEnabled(),
      defaultHomeScreen: repository.getDefaultHomeScreen(),
      githubProxyEnabled: repository.isGithubProxyEnabled(),
      alwaysOnTop: repository.isAlwaysOnTop(),
      titlePosition: repository.getTitlePosition(),
      downloadDirectory: repository.getDownloadDirectory(),
      downloadConcurrency: repository.getDownloadConcurrency(),
      downloadChunks: repository.getDownloadChunks(),
      tmdbApiKey: repository.getTmdbApiKey(),
      geminiApiKey: repository.getGeminiApiKey(),
    );
  }

  Future<void> setWatchHistoryEnabled(bool enabled) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setWatchHistoryEnabled(enabled);
    state = state.copyWith(watchHistoryEnabled: enabled);
  }

  Future<void> setDefaultHomeScreen(String path) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setDefaultHomeScreen(path);
    state = state.copyWith(defaultHomeScreen: path);
  }

  Future<void> setGithubProxyEnabled(bool enabled) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setGithubProxyEnabled(enabled);
    state = state.copyWith(githubProxyEnabled: enabled);
  }

  Future<void> setAlwaysOnTop(bool enabled) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setAlwaysOnTop(enabled);
    state = state.copyWith(alwaysOnTop: enabled);
  }

  Future<void> setTitlePosition(String position) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setTitlePosition(position);
    state = state.copyWith(titlePosition: position);
  }

  Future<void> setDownloadDirectory(String? path) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setDownloadDirectory(path);
    state = state.copyWith(downloadDirectory: path);
  }

  Future<void> setDownloadConcurrency(int value) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setDownloadConcurrency(value);
    state = state.copyWith(downloadConcurrency: value);
  }

  /// Persists a user-supplied TMDB key and mirrors it into [TmdbConfig] so
  /// in-flight screens pick it up without an app restart. Passing an empty
  /// string clears the override and reverts to the build-time key.
  static const MethodChannel _nativeConfigChannel = MethodChannel(
    'dev.akash.skystream/native_config',
  );

  Future<void> setTmdbApiKey(String value) async {
    final trimmed = value.trim();
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setTmdbApiKey(trimmed);
    TmdbConfig.setUserApiKey(trimmed);
    if (Platform.isAndroid) {
      try {
        await _nativeConfigChannel.invokeMethod<void>('setTmdbApiKey', {
          'key': TmdbConfig.apiKey,
        });
      } catch (_) {}
    }
    state = state.copyWith(tmdbApiKey: trimmed);
  }

  /// Persists a user-supplied Gemini Developer API key and mirrors it into
  /// [GeminiConfig] so AI search picks it up immediately without a restart.
  Future<void> setGeminiApiKey(String value) async {
    final trimmed = value.trim();
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setGeminiApiKey(trimmed);
    GeminiConfig.setUserApiKey(trimmed);
    state = state.copyWith(geminiApiKey: trimmed);
  }

  Future<void> setDownloadChunks(int value) async {
    final repository = ref.read(settingsRepositoryProvider);
    await repository.setDownloadChunks(value);
    state = state.copyWith(downloadChunks: value);
  }
}
