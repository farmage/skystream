import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Bridges SkyStream Flutter UI to Android TV's native
/// `RecognizerIntent.ACTION_RECOGNIZE_SPEECH` (preferring Google TV Katniss
/// using the Bluetooth remote microphone) with an explicit ready/ACK handshake
/// so cold-start voice queries are never dropped before Dart attaches.
class VoiceSearchService {
  VoiceSearchService._();

  static const MethodChannel _channel = MethodChannel(
    'dev.akash.skystream/voice',
  );

  static bool _initialized = false;
  static void Function(String query)? _onResult;
  static String? _lastHandledRequestId;

  static void attach({required void Function(String query) onResult}) {
    _onResult = onResult;
    if (!Platform.isAndroid) return;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onVoiceResult' && call.arguments is Map) {
          final map = Map<String, dynamic>.from(call.arguments as Map);
          final requestId = (map['requestId'] as String? ?? '').trim();
          final query = (map['query'] as String? ?? '').trim();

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
      });
    }

    unawaited(
      _channel
          .invokeMethod<void>('voiceChannelReady')
          .catchError((Object _) {}),
    );
  }

  static Future<bool> isAvailable() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isVoiceSearchAvailable') ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> startVoiceSearch({String? prompt}) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('startVoiceSearch', {
            if (prompt != null && prompt.trim().isNotEmpty) 'prompt': prompt,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
