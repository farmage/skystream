import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// Bridges SkyStream Flutter UI to Android TV's native
/// `RecognizerIntent.ACTION_RECOGNIZE_SPEECH` (e.g. Google TV Katniss
/// `VoiceInputActivity` using the Bluetooth remote microphone).
class VoiceSearchService {
  VoiceSearchService._();

  static const MethodChannel _channel = MethodChannel(
    'dev.akash.skystream/voice',
  );

  static bool _initialized = false;
  static void Function(String query)? _onResult;

  static void attach({required void Function(String query) onResult}) {
    _onResult = onResult;
    if (_initialized || !Platform.isAndroid) return;
    _initialized = true;

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onVoiceResult' && call.arguments is Map) {
        final map = Map<String, dynamic>.from(call.arguments as Map);
        final query = (map['query'] as String? ?? '').trim();
        if (query.isNotEmpty) {
          _onResult?.call(query);
        }
      }
    });

    unawaited(
      _channel
          .invokeMethod<String>('getPendingVoiceQuery')
          .then((pending) {
            final q = pending?.trim() ?? '';
            if (q.isNotEmpty) {
              _onResult?.call(q);
            }
          })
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
