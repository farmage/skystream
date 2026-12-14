import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/config/gemini_config.dart';
import 'package:skystream/core/discovery/ai/gemini_plan_service.dart';
import 'package:skystream/core/discovery/ai/search_plan_schema.dart';
import 'package:skystream/core/discovery/domain/domain.dart';

class _FakeGeminiAdapter implements HttpClientAdapter {
  _FakeGeminiAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
      );
    }
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _geminiJson(
  Map<String, dynamic> planJson, {
  int statusCode = 200,
}) {
  return ResponseBody.fromString(
    jsonEncode({
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': jsonEncode(planJson)},
            ],
          },
        },
      ],
    }),
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  const esLocale = DiscoveryLocale(
    uiLocale: 'en-US',
    queryLanguage: 'es',
    metadataLanguage: 'es-ES',
  );

  group('SearchPlanSchema language independence', () {
    test('system instruction contains no hardcoded localized phrase examples and embeds locale explicitly', () {
      final instruction = SearchPlanSchema.buildSystemInstruction(
        currentYear: 2026,
        locale: esLocale,
        hasActiveSession: false,
      );

      expect(instruction, contains('ui_locale=en-US'));
      expect(instruction, contains('declared_query_language=es'));
      expect(instruction, contains('metadata_language=es-ES'));
      expect(instruction, contains('clear_fields'));
      // Verify zero Cyrillic or hardcoded franchise examples
      expect(RegExp(r'[\u0400-\u04FF]').hasMatch(instruction), isFalse);
      expect(instruction, isNot(contains('Die Hard')));
      expect(instruction, isNot(contains('Marvel')));
    });
  });

  group('GeminiHttpPlanService', () {
    test('interprets multilingual NEW filter_search plan cleanly and strips any invented excluded_ids', () async {
      Map<String, dynamic>? capturedPayload;
      final dio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter((options) {
          capturedPayload = Map<String, dynamic>.from(options.data as Map);
          return _geminiJson({
            'schema_version': 1,
            'intent': 'filter_search',
            'target': 'movie',
            'session_operation': 'new',
            'detected_query_language': 'es',
            'summary': 'Películas de ciencia ficción de 2024 bien valoradas',
            'clear_fields': <String>[],
            'entity': {
              'title': null,
              'person_name': null,
              'person_role': 'any',
              'franchise_name': null,
              'collection_query': null,
            },
            'filters': {
              'genre_concepts': ['science_fiction'],
              'genre_mode': 'all',
              'year_from': 2024,
              'year_to': 2024,
              'minimum_rating': 7.5,
              'minimum_vote_count': null,
              'original_language': null,
              'region': null,
              'sort_preference': 'vote_average.desc',
            },
            'recommendation': {
              'seed_entities': <Object>[],
              'mood_concepts': <String>[],
              'keyword_concepts': <String>[],
            },
            // Even if model emits excluded_ids, service strips them
            'excluded_ids': [12345],
            'needs_clarification': false,
            'clarification_reason': null,
          });
        });

      final service = GeminiHttpPlanService(
        dio: dio,
        apiKeyProvider: () => 'test-gemini-key',
        clock: () => DateTime(2026, 12, 14),
      );

      final result = await service.interpret(
        query: 'Películas de ciencia ficción de 2024 con buena puntuación',
        session: DiscoverySessionState.empty,
        locale: esLocale,
      );

      expect(result.status, PlanInterpretationStatus.plan);
      expect(result.detectedQueryLanguage, 'es');
      expect(result.plan!.intent, SearchIntent.filterSearch);
      expect(result.plan!.filters.genreConcepts, ['science_fiction']);
      expect(result.plan!.filters.yearFrom, 2024);
      expect(result.plan!.excludedIds, isEmpty);
      expect(capturedPayload, isNotNull);
      expect(
        (capturedPayload!['generationConfig'] as Map)['responseMimeType'],
        'application/json',
      );
    });

    test('reconstructs lossless 3-state PATCH via clear_fields while preserving untouched null fields', () async {
      String? sentUserPrompt;
      final dio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter((options) {
          final data = options.data as Map;
          sentUserPrompt =
              (((data['contents'] as List).first as Map)['parts'] as List)
                      .first['text']
                  as String;
          // Model emits null for untouched `year_to` and empty [] for untouched `genre_concepts`,
          // while explicitly listing `filters.year_from` in `clear_fields` and setting `target: tv` + `minimum_rating: 8.0`.
          return _geminiJson({
            'schema_version': 1,
            'intent': 'follow_up',
            'target': 'tv',
            'session_operation': 'patch',
            'detected_query_language': 'es',
            'summary': 'Ahora solo series con puntuación mínima de 8.0',
            'clear_fields': ['filters.year_from'],
            'entity': {
              'title': null,
              'person_name': null,
              'person_role': null,
              'franchise_name': null,
              'collection_query': null,
            },
            'filters': {
              'genre_concepts': <String>[],
              'genre_mode': null,
              'year_from': null,
              'year_to': null,
              'minimum_rating': 8.0,
              'minimum_vote_count': null,
              'original_language': null,
              'region': null,
              'sort_preference': null,
            },
            'recommendation': {
              'seed_entities': <Object>[],
              'mood_concepts': <String>[],
              'keyword_concepts': <String>[],
            },
            'needs_clarification': false,
            'clarification_reason': null,
          });
        });

      const activePlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
        filters: PlanFilters(
          genreConcepts: ['science_fiction'],
          yearFrom: 2020,
          yearTo: 2024,
          minimumRating: 7.0,
        ),
      );
      final activeSession = DiscoverySessionState.empty.startNew(
        activePlan,
        locale: esLocale,
      );

      final result =
          await GeminiHttpPlanService(
            dio: dio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'Ahora solo series con nota mínima 8 y sin límite inicial de año',
            session: activeSession,
            locale: esLocale,
          );

      // Compact active plan state was sent (not 8 raw turns!)
      expect(sentUserPrompt, contains('ACTIVE_SESSION_STATE:'));
      expect(result.status, PlanInterpretationStatus.patch);

      final nextSession = activeSession.applyPatch(result.patch!);
      final updated = nextSession.activePlan!;
      // Set fields changed:
      expect(updated.target, MediaTarget.tv);
      expect(updated.filters.minimumRating, 8.0);
      // Explicitly cleared field became null:
      expect(updated.filters.yearFrom, isNull);
      // Untouched fields (even though model emitted null / []) preserved!
      expect(updated.intent, SearchIntent.filterSearch);
      expect(updated.filters.genreConcepts, ['science_fiction']);
      expect(updated.filters.yearTo, 2024);
    });

    test('handles reset, clarification, unknown intent rejection, and local Dart validation errors', () async {
      // 1. RESET
      final resetDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter(
          (_) => _geminiJson({
            'schema_version': 1,
            'intent': 'follow_up',
            'target': 'both',
            'session_operation': 'reset',
            'detected_query_language': 'en',
            'summary': 'Session cleared',
            'clear_fields': <String>[],
            'entity': <String, Object?>{},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          }),
        );
      final resetRes =
          await GeminiHttpPlanService(
            dio: resetDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'start over',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(resetRes.status, PlanInterpretationStatus.reset);

      // 2. Clarification gate
      final clarDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter(
          (_) => _geminiJson({
            'schema_version': 1,
            'intent': 'franchise_search',
            'target': 'movie',
            'session_operation': 'new',
            'detected_query_language': 'en',
            'summary': 'Clarification needed',
            'clear_fields': <String>[],
            'entity': <String, Object?>{},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': true,
            'clarification_reason': 'Which franchise did you mean?',
          }),
        );
      final clarRes =
          await GeminiHttpPlanService(
            dio: clarDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'all parts of that saga',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(clarRes.status, PlanInterpretationStatus.clarification);
      expect(clarRes.clarificationReason, 'Which franchise did you mean?');

      // 3. Unknown intent -> invalid (NEVER silently defaults to recommendation!)
      final badIntentDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter(
          (_) => _geminiJson({
            'schema_version': 1,
            'intent': 'hallucinated_intent',
            'target': 'movie',
            'session_operation': 'new',
            'detected_query_language': 'en',
            'summary': 'bad',
            'clear_fields': <String>[],
            'entity': <String, Object?>{},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          }),
        );
      final badIntentRes =
          await GeminiHttpPlanService(
            dio: badIntentDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'something weird',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(badIntentRes.status, PlanInterpretationStatus.invalid);
      expect(badIntentRes.validationErrors.single, contains('unknown_intent'));

      // 4. PATCH without active session -> invalid
      final patchNoSessionDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter(
          (_) => _geminiJson({
            'schema_version': 1,
            'intent': 'follow_up',
            'target': 'tv',
            'session_operation': 'patch',
            'detected_query_language': 'en',
            'summary': 'tv only',
            'clear_fields': <String>[],
            'entity': <String, Object?>{},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          }),
        );
      final noSessRes =
          await GeminiHttpPlanService(
            dio: patchNoSessionDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'only tv shows',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(noSessRes.status, PlanInterpretationStatus.invalid);
      expect(
        noSessRes.validationErrors,
        contains('patch_requires_active_session'),
      );
    });

    test('falls back to fallbackModel on HTTP 404, does NOT retry on HTTP 429, handles missing key and CancelToken', () async {
      // Missing API key
      final noKey =
          await GeminiHttpPlanService(
            dio: Dio(),
            apiKeyProvider: () => '',
          ).interpret(
            query: 'recommend sci-fi',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(noKey.status, PlanInterpretationStatus.failed);
      expect(noKey.errorCode, 'gemini_api_key_missing');

      // Model fallback on 404
      final requestedUrls = <String>[];
      final fallbackDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter((options) {
          requestedUrls.add(options.uri.path);
          if (options.uri.path.contains(GeminiConfig.defaultModel)) {
            return ResponseBody.fromString('not found', 404);
          }
          return _geminiJson({
            'schema_version': 1,
            'intent': 'title_search',
            'target': 'movie',
            'session_operation': 'new',
            'detected_query_language': 'en',
            'summary': 'Search for Dune',
            'clear_fields': <String>[],
            'entity': {'title': 'Dune'},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          });
        });
      final fbRes =
          await GeminiHttpPlanService(
            dio: fallbackDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'Dune',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(fbRes.status, PlanInterpretationStatus.plan);
      expect(requestedUrls.length, 2);

      // HTTP 429 must NOT retry fallbackModel
      var rateCalls = 0;
      final rateDio = Dio()
        ..httpClientAdapter = _FakeGeminiAdapter((_) {
          rateCalls++;
          return ResponseBody.fromString('rate limited', 429);
        });
      final rateRes =
          await GeminiHttpPlanService(
            dio: rateDio,
            apiKeyProvider: () => 'k',
          ).interpret(
            query: 'Dune',
            session: DiscoverySessionState.empty,
            locale: esLocale,
          );
      expect(rateRes.status, PlanInterpretationStatus.failed);
      expect(rateRes.errorCode, 'http_429');
      expect(rateCalls, 1);

      // CancelToken propagation
      final token = CancelToken()..cancel('aborted');
      await expectLater(
        () => GeminiHttpPlanService(dio: rateDio, apiKeyProvider: () => 'k')
            .interpret(
              query: 'Dune',
              session: DiscoverySessionState.empty,
              locale: esLocale,
              cancelToken: token,
            ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
    });
  });
}
