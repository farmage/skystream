import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'voice_search_state.dart';

/// Bridges SkyStream Flutter UI to Android TV's direct [SpeechRecognizer]
/// coordinator (`SpeechRecognitionCoordinator.kt`).
///
/// Contracts:
/// - Final voice results use the V1.2.1 `voiceChannelReady` /
///   `acknowledgeVoiceResult(requestId)` handshake so cold-start queries are
///   never dropped or duplicated.
/// - Partial results (`onVoicePartialResult`) ONLY update [sessionState] for
///   the lightweight Flutter listening overlay and NEVER trigger Discovery.
class VoiceSearchService {
  VoiceSearchService._();

  static const MethodChannel _channel = MethodChannel(
    'dev.akash.skystream/voice',
  );
  static const String _languagePrefKey = 'voice_input_language_mode';

  static final ValueNotifier<VoiceSessionState> sessionState =
      ValueNotifier<VoiceSessionState>(const VoiceSessionState());

  static bool _initialized = false;
  static void Function(String query)? _onResult;
  static String? _lastHandledRequestId;

  @visibleForTesting
  static bool Function() isAndroidCheck = () => !kIsWeb && Platform.isAndroid;

  static void attach({required void Function(String query) onResult}) {
    _onResult = onResult;
    if (!isAndroidCheck()) return;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler(_handleNativeCall);
      unawaited(_loadPersistedLanguage());
    }

    unawaited(
      _channel
          .invokeMethod<void>('voiceChannelReady')
          .catchError((Object _) {}),
    );
  }

  static Future<void> _loadPersistedLanguage() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final mode = VoiceInputLanguageMode.fromStorageKey(
        prefs.getString(_languagePrefKey),
      );
      sessionState.value = sessionState.value.copyWith(languageMode: mode);
      await _syncPreferredLanguageToNative(mode);
    } catch (_) {}
  }

  static Future<void> _syncPreferredLanguageToNative(
    VoiceInputLanguageMode mode,
  ) async {
    if (!isAndroidCheck()) return;
    try {
      await _channel.invokeMethod<void>('setPreferredLanguage', {
        'languageTag': mode.bcp47Tag,
      });
    } catch (_) {}
  }

  static Future<void> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onVoiceStateChanged':
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final phase = VoiceSessionPhase.fromWire(map['state'] as String?);
          if (phase == VoiceSessionPhase.idle) {
            sessionState.value = VoiceSessionState(
              phase: VoiceSessionPhase.idle,
              languageMode: sessionState.value.languageMode,
            );
          } else if (phase == VoiceSessionPhase.connecting ||
              phase == VoiceSessionPhase.starting) {
            sessionState.value = VoiceSessionState(
              phase: phase,
              languageMode: sessionState.value.languageMode,
            );
          } else {
            sessionState.value = sessionState.value.copyWith(
              phase: phase,
              clearError: phase != VoiceSessionPhase.error,
            );
          }
        }
        return;

      case 'onVoicePartialResult':
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final text = (map['text'] as String? ?? '').trim();
          if (text.isNotEmpty) {
            sessionState.value = sessionState.value.copyWith(
              partialText: text,
              clearError: true,
            );
          }
        }
        return;

      case 'onVoiceLevelChanged':
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final rms = (map['rmsDb'] as num?)?.toDouble();
          if (rms != null) {
            sessionState.value = sessionState.value.copyWith(rmsDb: rms);
          }
        }
        return;

      case 'onVoiceError':
        String code = 'unknown';
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          code = (map['errorCode'] as String? ?? 'unknown').trim();
        } else if (call.arguments is String) {
          code = (call.arguments as String).trim();
        }
        sessionState.value = sessionState.value.copyWith(
          phase: VoiceSessionPhase.error,
          errorCode: code.isEmpty ? 'unknown' : code,
          rmsDb: 0,
        );
        return;

      case 'onVoiceCancelled':
        sessionState.value = VoiceSessionState(
          phase: VoiceSessionPhase.idle,
          languageMode: sessionState.value.languageMode,
        );
        return;

      case 'onVoiceResult':
        if (call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final requestId = (map['requestId'] as String? ?? '').trim();
          final query = (map['query'] as String? ?? '').trim();

          sessionState.value = VoiceSessionState(
            phase: VoiceSessionPhase.idle,
            languageMode: sessionState.value.languageMode,
          );

          if (requestId.isNotEmpty && _lastHandledRequestId == requestId) {
            unawaited(
              _channel
                  .invokeMethod<void>('acknowledgeVoiceResult', {
                    'requestId': requestId,
                  })
                  .catchError((Object _) {}),
            );
            return;
          }

          if (query.isNotEmpty) {
            _onResult?.call(query);
          }

          if (requestId.isNotEmpty) {
            _lastHandledRequestId = requestId;
            unawaited(
              _channel
                  .invokeMethod<void>('acknowledgeVoiceResult', {
                    'requestId': requestId,
                  })
                  .catchError((Object _) {}),
            );
          }
        }
        return;
    }
  }

  static Future<bool> isAvailable() async {
    if (!isAndroidCheck()) return false;
    try {
      return await _channel.invokeMethod<bool>('isVoiceSearchAvailable') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> startVoiceSearch({
    VoiceInputLanguageMode? languageMode,
    bool forceRestart = false,
  }) async {
    if (!isAndroidCheck()) return false;
    final effectiveMode = languageMode ?? sessionState.value.languageMode;
    final method = forceRestart ? 'restartVoiceSearch' : 'startVoiceSearch';
    try {
      return await _channel.invokeMethod<bool>(method, {
            if (effectiveMode.bcp47Tag != null)
              'languageTag': effectiveMode.bcp47Tag,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> cancelVoiceSearch() async {
    sessionState.value = VoiceSessionState(
      phase: VoiceSessionPhase.idle,
      languageMode: sessionState.value.languageMode,
    );
    if (!isAndroidCheck()) return;
    try {
      await _channel.invokeMethod<void>('cancelVoiceSearch');
    } catch (_) {}
  }

  static Future<void> setLanguageMode(
    VoiceInputLanguageMode mode, {
    bool restartListening = false,
  }) async {
    sessionState.value = sessionState.value.copyWith(languageMode: mode);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_languagePrefKey, mode.storageKey);
    } catch (_) {}
    await _syncPreferredLanguageToNative(mode);
    if (restartListening) {
      await startVoiceSearch(languageMode: mode, forceRestart: true);
    }
  }

  @visibleForTesting
  static void resetForTest() {
    _initialized = false;
    _onResult = null;
    _lastHandledRequestId = null;
    sessionState.value = const VoiceSessionState();
  }
}
