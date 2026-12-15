import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:skystream/core/voice/voice_search_service.dart';
import 'package:skystream/core/voice/voice_search_state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('dev.akash.skystream/voice');
  final sentCalls = <MethodCall>[];

  setUp(() {
    sentCalls.clear();
    SharedPreferences.setMockInitialValues({});
    VoiceSearchService.resetForTest();
    VoiceSearchService.isAndroidCheck = () => true;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          sentCalls.add(call);
          if (call.method == 'isVoiceSearchAvailable') return true;
          if (call.method == 'startVoiceSearch' ||
              call.method == 'restartVoiceSearch') {
            return true;
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    VoiceSearchService.resetForTest();
  });

  Future<void> simulateNative(String method, Object? arguments) async {
    const codec = StandardMethodCodec();
    final encoded = codec.encodeMethodCall(MethodCall(method, arguments));
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(channel.name, encoded, (_) {});
  }

  test(
    'partial results update overlay state without invoking onResult',
    () async {
      final delivered = <String>[];
      VoiceSearchService.attach(onResult: delivered.add);

      await simulateNative('onVoiceStateChanged', {'state': 'listening'});
      await simulateNative('onVoicePartialResult', {'text': 'найди комедии'});
      await simulateNative('onVoiceLevelChanged', {'rmsDb': 6.5});

      expect(delivered, isEmpty);
      expect(
        VoiceSearchService.sessionState.value.phase,
        VoiceSessionPhase.listening,
      );
      expect(
        VoiceSearchService.sessionState.value.partialText,
        'найди комедии',
      );
      expect(VoiceSearchService.sessionState.value.rmsDb, 6.5);
    },
  );

  test(
    'final result delivers once, clears overlay, and ACKs after delivery',
    () async {
      final events = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            events.add('channel:${call.method}');
            sentCalls.add(call);
            return null;
          });

      VoiceSearchService.attach(onResult: (q) => events.add('query:$q'));

      await simulateNative('onVoiceStateChanged', {'state': 'listening'});
      await simulateNative('onVoiceResult', {
        'requestId': 'req-42',
        'query': 'лучшие триллеры 2024',
      });
      // Duplicate replay with same requestId must NOT re-deliver query
      await simulateNative('onVoiceResult', {
        'requestId': 'req-42',
        'query': 'лучшие триллеры 2024',
      });

      expect(
        VoiceSearchService.sessionState.value.phase,
        VoiceSessionPhase.idle,
      );
      expect(events.where((e) => e.startsWith('query:')), [
        'query:лучшие триллеры 2024',
      ]);
      final queryIdx = events.indexOf('query:лучшие триллеры 2024');
      final ackIdx = events.indexOf('channel:acknowledgeVoiceResult');
      expect(ackIdx, greaterThan(queryIdx));
    },
  );

  test('setLanguageMode persists preference and forwards BCP-47 tag', () async {
    VoiceSearchService.attach(onResult: (_) {});
    await VoiceSearchService.setLanguageMode(
      VoiceInputLanguageMode.russian,
      restartListening: true,
    );

    expect(
      VoiceSearchService.sessionState.value.languageMode,
      VoiceInputLanguageMode.russian,
    );
    final startCall = sentCalls.lastWhere(
      (c) => c.method == 'restartVoiceSearch',
    );
    expect((startCall.arguments as Map)['languageTag'], 'ru-RU');
  });

  test('error transitions state to error and cancel resets to idle', () async {
    VoiceSearchService.attach(onResult: (_) {});
    await simulateNative('onVoiceError', {'errorCode': 'permission_denied'});

    expect(
      VoiceSearchService.sessionState.value.phase,
      VoiceSessionPhase.error,
    );
    expect(
      VoiceSearchService.sessionState.value.errorCode,
      'permission_denied',
    );

    await VoiceSearchService.cancelVoiceSearch();
    expect(VoiceSearchService.sessionState.value.phase, VoiceSessionPhase.idle);
    expect(sentCalls.any((c) => c.method == 'cancelVoiceSearch'), isTrue);
  });

  test('connecting phase is visible but NOT listening, and clears stale partial/error state', () async {
    VoiceSearchService.attach(onResult: (_) {});

    await simulateNative('onVoiceError', {
      'errorCode': 'remote_mic_unavailable',
    });
    expect(
      VoiceSearchService.sessionState.value.phase,
      VoiceSessionPhase.error,
    );
    expect(
      VoiceSearchService.sessionState.value.errorCode,
      'remote_mic_unavailable',
    );

    await simulateNative('onVoiceStateChanged', {'state': 'connecting'});
    final connecting = VoiceSearchService.sessionState.value;
    expect(connecting.phase, VoiceSessionPhase.connecting);
    expect(connecting.isVisible, isTrue);
    expect(connecting.isListening, isFalse);
    expect(connecting.errorCode, isNull);
    expect(connecting.partialText, isEmpty);

    await simulateNative('onVoiceStateChanged', {'state': 'starting'});
    expect(VoiceSearchService.sessionState.value.isListening, isFalse);

    await simulateNative('onVoiceStateChanged', {'state': 'listening'});
    expect(VoiceSearchService.sessionState.value.isListening, isTrue);
  });
}
