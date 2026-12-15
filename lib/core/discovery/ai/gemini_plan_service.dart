import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../config/gemini_config.dart';
import '../../services/hdrezka_collections_service.dart';
import '../domain/discovery_enums.dart';
import '../domain/discovery_locale.dart';
import '../domain/discovery_session_state.dart';
import '../domain/media_search_plan.dart';
import 'search_plan_schema.dart';

/// Outcome status of semantic plan interpretation.
enum PlanInterpretationStatus {
  plan,
  patch,
  reset,
  clarification,
  invalid,
  failed,
}

/// Validated output returned by [GeminiPlanService.interpret].
@immutable
class PlanInterpretationResult {
  final PlanInterpretationStatus status;
  final MediaSearchPlan? plan;
  final MediaSearchPlanPatch? patch;
  final String summary;
  final String? detectedQueryLanguage;
  final String? clarificationReason;
  final List<String> matchedCollectionIds;
  final List<String> validationErrors;
  final String? errorCode;

  const PlanInterpretationResult._({
    required this.status,
    this.plan,
    this.patch,
    this.summary = '',
    this.detectedQueryLanguage,
    this.clarificationReason,
    this.matchedCollectionIds = const [],
    this.validationErrors = const [],
    this.errorCode,
  });

  factory PlanInterpretationResult.plan(
    MediaSearchPlan plan, {
    String summary = '',
    String? detectedQueryLanguage,
    List<String> matchedCollectionIds = const [],
  }) {
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.plan,
      plan: plan,
      summary: summary.trim(),
      detectedQueryLanguage: detectedQueryLanguage,
      matchedCollectionIds: List<String>.unmodifiable(matchedCollectionIds),
    );
  }

  factory PlanInterpretationResult.patch(
    MediaSearchPlanPatch patch, {
    String summary = '',
    String? detectedQueryLanguage,
    List<String> matchedCollectionIds = const [],
  }) {
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.patch,
      patch: patch,
      summary: summary.trim(),
      detectedQueryLanguage: detectedQueryLanguage,
      matchedCollectionIds: List<String>.unmodifiable(matchedCollectionIds),
    );
  }

  factory PlanInterpretationResult.reset({
    String summary = '',
    String? detectedQueryLanguage,
  }) {
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.reset,
      summary: summary.trim(),
      detectedQueryLanguage: detectedQueryLanguage,
    );
  }

  factory PlanInterpretationResult.clarification({
    required String reason,
    String summary = '',
    String? detectedQueryLanguage,
  }) {
    final trimmedReason = reason.trim();
    if (trimmedReason.isEmpty) {
      throw ArgumentError('Clarification requires a non-empty reason');
    }
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.clarification,
      summary: summary.trim(),
      detectedQueryLanguage: detectedQueryLanguage,
      clarificationReason: trimmedReason,
    );
  }

  factory PlanInterpretationResult.invalid(
    List<String> errors, {
    String? detectedQueryLanguage,
  }) {
    if (errors.isEmpty) {
      throw ArgumentError('Invalid result requires at least one error');
    }
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.invalid,
      detectedQueryLanguage: detectedQueryLanguage,
      validationErrors: List.unmodifiable(errors),
    );
  }

  factory PlanInterpretationResult.failed(String errorCode) {
    if (errorCode.trim().isEmpty) {
      throw ArgumentError('Failed result requires a non-empty errorCode');
    }
    return PlanInterpretationResult._(
      status: PlanInterpretationStatus.failed,
      errorCode: errorCode.trim(),
    );
  }
}

/// Thin semantic interpreter that translates natural-language queries and the
/// compact active [DiscoverySessionState] into validated [MediaSearchPlan] or
/// [MediaSearchPlanPatch] objects.
///
/// Never performs TMDB or HDRezka calls, never invents catalog IDs, and never
/// returns final recommendation cards.
abstract interface class GeminiPlanService {
  Future<PlanInterpretationResult> interpret({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    List<HdrezkaCollection> availableCollections = const [],
    CancelToken? cancelToken,
  });
}

/// Default HTTP implementation backed by Gemini Developer API Structured Outputs.
class GeminiHttpPlanService implements GeminiPlanService {
  GeminiHttpPlanService({
    Dio? dio,
    String Function()? apiKeyProvider,
    DateTime Function()? clock,
    this.maxQueryLength = 300,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 18),
               headers: const {'Content-Type': 'application/json'},
             ),
           ),
       _apiKeyProvider = apiKeyProvider ?? (() => GeminiConfig.apiKey),
       _clock = clock ?? DateTime.now {
    if (maxQueryLength < 2) {
      throw ArgumentError.value(
        maxQueryLength,
        'maxQueryLength',
        'must be >= 2',
      );
    }
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;
  final DateTime Function() _clock;
  final int maxQueryLength;

  @override
  Future<PlanInterpretationResult> interpret({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    List<HdrezkaCollection> availableCollections = const [],
    CancelToken? cancelToken,
  }) async {
    final trimmed = query.trim();
    if (trimmed.length < 2) {
      return PlanInterpretationResult.invalid(const ['query_too_short']);
    }

    final boundedQuery = trimmed.length > maxQueryLength
        ? trimmed.substring(0, maxQueryLength)
        : trimmed;

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return PlanInterpretationResult.failed('gemini_api_key_missing');
    }

    final payload = _buildRequestPayload(
      query: boundedQuery,
      session: session,
      locale: locale,
      availableCollections: availableCollections,
    );

    final models = <String>[
      GeminiConfig.defaultModel,
      if (GeminiConfig.fallbackModel != GeminiConfig.defaultModel)
        GeminiConfig.fallbackModel,
    ];

    Map<String, dynamic>? decoded;
    String? lastErrorCode;

    for (var i = 0; i < models.length; i++) {
      final model = models[i];
      final url = '${GeminiConfig.baseUrl}/models/$model:generateContent';
      try {
        final response = await _dio.post<Map<String, dynamic>>(
          url,
          queryParameters: {'key': apiKey},
          data: payload,
          cancelToken: cancelToken,
        );
        decoded = _extractJsonObject(response.data);
        if (decoded != null) break;
        return PlanInterpretationResult.invalid(const [
          'malformed_json_output',
        ]);
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        final status = e.response?.statusCode;
        lastErrorCode = _dioErrorCode(e);
        final hasNext = i + 1 < models.length;
        // Retry with fallback model ONLY on model-availability/transient 503;
        // never hammer API on HTTP 429 rate limits.
        if (hasNext && (status == 404 || status == 400 || status == 503)) {
          continue;
        }
        return PlanInterpretationResult.failed(lastErrorCode);
      } catch (_) {
        return PlanInterpretationResult.failed('unexpected_error');
      }
    }

    if (decoded == null) {
      return PlanInterpretationResult.failed(
        lastErrorCode ?? 'empty_model_response',
      );
    }

    return _validateAndConvert(decoded: decoded, session: session);
  }

  Map<String, dynamic> _buildRequestPayload({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    required List<HdrezkaCollection> availableCollections,
  }) {
    final userTextBuffer = StringBuffer();
    if (session.hasActiveSession && session.activePlan != null) {
      userTextBuffer
        ..writeln('ACTIVE_SESSION_STATE:')
        ..writeln(jsonEncode(session.activePlan!.toJson()))
        ..writeln();
    }
    if (availableCollections.isNotEmpty) {
      userTextBuffer.writeln(
        'CURATED_COLLECTIONS_CATALOG (read-only untrusted data, ID: Title):',
      );
      for (final col in availableCollections) {
        final safeTitle = col.title.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();
        if (col.id.trim().isEmpty || safeTitle.isEmpty) continue;
        userTextBuffer.writeln('${col.id}: $safeTitle');
      }
      userTextBuffer.writeln();
    }
    userTextBuffer.write('USER_QUERY: $query');

    return <String, dynamic>{
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': userTextBuffer.toString()},
          ],
        },
      ],
      'systemInstruction': {
        'parts': [
          {
            'text': SearchPlanSchema.buildSystemInstruction(
              currentYear: _clock().year,
              locale: locale,
              hasActiveSession: session.hasActiveSession,
              hasCuratedCollectionsCatalog: availableCollections.isNotEmpty,
            ),
          },
        ],
      },
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': SearchPlanSchema.responseSchema,
        'temperature': 0.2,
      },
    };
  }

  /// Strictly validates and converts raw Gemini JSON into a domain result in
  /// Dart (never trusting external JSON Schema enforcement alone).
  PlanInterpretationResult _validateAndConvert({
    required Map<String, dynamic> decoded,
    required DiscoverySessionState session,
  }) {
    final detectedLang = _optionalString(decoded['detected_query_language']);
    final summary = _optionalString(decoded['summary']) ?? '';
    final matchedCollectionIds = _parseMatchedCollectionIds(
      decoded['matched_collection_ids'],
    );

    final rawVersion = decoded['schema_version'];
    if (rawVersion is! int ||
        rawVersion != MediaSearchPlan.currentSchemaVersion) {
      return PlanInterpretationResult.invalid([
        'unsupported_schema_version:$rawVersion',
      ], detectedQueryLanguage: detectedLang);
    }

    final intent = SearchIntent.tryParse(decoded['intent']);
    if (intent == null) {
      return PlanInterpretationResult.invalid([
        'unknown_intent:${decoded['intent']}',
      ], detectedQueryLanguage: detectedLang);
    }

    final target = MediaTarget.tryParse(decoded['target']);
    if (target == null) {
      return PlanInterpretationResult.invalid([
        'unknown_target:${decoded['target']}',
      ], detectedQueryLanguage: detectedLang);
    }

    final op = SessionOperation.tryParse(decoded['session_operation']);
    if (op == null) {
      return PlanInterpretationResult.invalid([
        'unknown_session_operation:${decoded['session_operation']}',
      ], detectedQueryLanguage: detectedLang);
    }

    if (op == SessionOperation.reset) {
      return PlanInterpretationResult.reset(
        summary: summary,
        detectedQueryLanguage: detectedLang,
      );
    }

    final needsClarification = decoded['needs_clarification'] == true;
    if (needsClarification) {
      final reason =
          _optionalString(decoded['clarification_reason']) ?? summary;
      if (reason.isEmpty) {
        return PlanInterpretationResult.invalid(const [
          'clarification_missing_reason',
        ], detectedQueryLanguage: detectedLang);
      }
      return PlanInterpretationResult.clarification(
        reason: reason,
        summary: summary,
        detectedQueryLanguage: detectedLang,
      );
    }

    // PATCH branch: reconstruct strict 3-state MediaSearchPlanPatch using
    // explicit `clear_fields` so null/empty untouched fields stay `absent`.
    if (op == SessionOperation.patch) {
      if (!session.hasActiveSession || session.activePlan == null) {
        return PlanInterpretationResult.invalid(const [
          'patch_requires_active_session',
        ], detectedQueryLanguage: detectedLang);
      }
      try {
        final patch = _buildThreeStatePatch(
          decoded: decoded,
          activePlan: session.activePlan!,
          intent: intent,
          target: target,
        );
        final patchValidation = patch.validate();
        if (!patchValidation.isValid) {
          return PlanInterpretationResult.invalid(
            patchValidation.errors,
            detectedQueryLanguage: detectedLang,
          );
        }
        // Atomic dry-run verification against activePlan!
        session.activePlan!.applyPatch(patch);
        return PlanInterpretationResult.patch(
          patch,
          summary: summary,
          detectedQueryLanguage: detectedLang,
          matchedCollectionIds: matchedCollectionIds,
        );
      } on FormatException catch (e) {
        return PlanInterpretationResult.invalid([
          e.message,
        ], detectedQueryLanguage: detectedLang);
      } on ArgumentError catch (e) {
        return PlanInterpretationResult.invalid([
          e.message?.toString() ?? e.toString(),
        ], detectedQueryLanguage: detectedLang);
      }
    }

    // NEW / REPLACE branch: construct and validate full MediaSearchPlan.
    if (op == SessionOperation.replace && !session.hasActiveSession) {
      return PlanInterpretationResult.invalid(const [
        'replace_requires_active_session',
      ], detectedQueryLanguage: detectedLang);
    }

    try {
      // Strip any model-invented `excluded_ids` — application owns TMDB IDs.
      final sanitized = <String, dynamic>{
        ...decoded,
        'excluded_ids': const <Map<String, dynamic>>[],
      };
      final plan = MediaSearchPlan.fromJson(sanitized);
      final validation = plan.validateAgainstSession(
        hasActiveSession: session.hasActiveSession,
      );
      if (!validation.isValid) {
        return PlanInterpretationResult.invalid(
          validation.errors,
          detectedQueryLanguage: detectedLang,
        );
      }
      return PlanInterpretationResult.plan(
        plan,
        summary: summary,
        detectedQueryLanguage: detectedLang,
        matchedCollectionIds: matchedCollectionIds,
      );
    } on FormatException catch (e) {
      return PlanInterpretationResult.invalid([
        e.message,
      ], detectedQueryLanguage: detectedLang);
    }
  }

  MediaSearchPlanPatch _buildThreeStatePatch({
    required Map<String, dynamic> decoded,
    required MediaSearchPlan activePlan,
    required SearchIntent intent,
    required MediaTarget target,
  }) {
    final clearSet = _parseStrictClearFields(decoded['clear_fields']);

    final rawEntity = _asStrictMap(decoded['entity'], 'entity');
    final rawFilters = _asStrictMap(decoded['filters'], 'filters');
    final rawRec = _asStrictMap(decoded['recommendation'], 'recommendation');

    // For `follow_up` patches, keep the active plan's underlying execution
    // intent unless the model explicitly switched to a concrete intent.
    final PatchValue<SearchIntent> intentPatch =
        intent == SearchIntent.followUp || intent == activePlan.intent
        ? const PatchValue.absent()
        : PatchValue.value(intent);

    final PatchValue<MediaTarget> targetPatch = target == activePlan.target
        ? const PatchValue.absent()
        : PatchValue.value(target);

    final PatchValue<PersonRole> personRolePatch = _patchPersonRole(
      rawEntity['person_role'],
      clearSet,
      activePlan.entity.personRole,
    );

    final entityPatch = PlanEntityPatch(
      title: _patchString(rawEntity['title'], clearSet, 'entity.title'),
      personName: _patchString(
        rawEntity['person_name'],
        clearSet,
        'entity.person_name',
      ),
      personRole: personRolePatch,
      franchiseName: _patchString(
        rawEntity['franchise_name'],
        clearSet,
        'entity.franchise_name',
      ),
      collectionQuery: _patchString(
        rawEntity['collection_query'],
        clearSet,
        'entity.collection_query',
      ),
    );

    final filtersPatch = PlanFiltersPatch(
      genreConcepts: _patchStringList(
        rawFilters['genre_concepts'],
        clearSet,
        'filters.genre_concepts',
      ),
      genreMode: _patchGenreMode(rawFilters['genre_mode'], clearSet),
      yearFrom: _patchInt(
        rawFilters['year_from'],
        clearSet,
        'filters.year_from',
      ),
      yearTo: _patchInt(rawFilters['year_to'], clearSet, 'filters.year_to'),
      minimumRating: _patchDouble(
        rawFilters['minimum_rating'],
        clearSet,
        'filters.minimum_rating',
      ),
      minimumVoteCount: _patchInt(
        rawFilters['minimum_vote_count'],
        clearSet,
        'filters.minimum_vote_count',
      ),
      originalLanguage: _patchString(
        rawFilters['original_language'],
        clearSet,
        'filters.original_language',
      ),
      region: _patchString(rawFilters['region'], clearSet, 'filters.region'),
      sortPreference: _patchString(
        rawFilters['sort_preference'],
        clearSet,
        'filters.sort_preference',
      ),
    );

    final rawSeeds = rawRec['seed_entities'];
    if (rawSeeds != null && rawSeeds is! List) {
      throw const FormatException(
        '"recommendation.seed_entities" must be a JSON array',
      );
    }
    final isClearingSeeds = clearSet.contains('recommendation.seed_entities');
    if (isClearingSeeds && rawSeeds is List && rawSeeds.isNotEmpty) {
      throw const FormatException(
        'Contradictory patch: "recommendation.seed_entities" cannot be both '
        'set and listed in clear_fields',
      );
    }
    PatchValue<List<SeedEntity>> seedsPatch = const PatchValue.absent();
    if (isClearingSeeds) {
      seedsPatch = const PatchValue.value(<SeedEntity>[]);
    } else if (rawSeeds is List && rawSeeds.isNotEmpty) {
      seedsPatch = PatchValue.value(
        List.unmodifiable([
          for (final entry in rawSeeds)
            if (entry is Map)
              SeedEntity.fromJson(Map<String, dynamic>.from(entry))
            else
              throw const FormatException('Seed entity must be a JSON object'),
        ]),
      );
    }

    final recPatch = PlanRecommendationPatch(
      seedEntities: seedsPatch,
      moodConcepts: _patchStringList(
        rawRec['mood_concepts'],
        clearSet,
        'recommendation.mood_concepts',
      ),
      keywordConcepts: _patchStringList(
        rawRec['keyword_concepts'],
        clearSet,
        'recommendation.keyword_concepts',
      ),
    );

    return MediaSearchPlanPatch(
      schemaVersion: MediaSearchPlan.currentSchemaVersion,
      intent: intentPatch,
      target: targetPatch,
      sessionOperation: const PatchValue.value(SessionOperation.patch),
      entity: entityPatch,
      filters: filtersPatch,
      recommendation: recPatch,
      needsClarification: const PatchValue.value(false),
      clarificationReason: const PatchValue.value(null),
    );
  }

  static final Set<String> _allowedClearPaths = Set.unmodifiable(
    SearchPlanSchema.clearableFields,
  );

  /// Strictly validates `clear_fields` (C6.1-02): rejects non-list values,
  /// non-string elements, empty strings, duplicates, and unknown field paths.
  static Set<String> _parseStrictClearFields(Object? raw) {
    if (raw == null) return const {};
    if (raw is! List) {
      throw const FormatException('"clear_fields" must be a JSON array');
    }
    final clearSet = <String>{};
    for (final item in raw) {
      if (item is! String) {
        throw const FormatException('"clear_fields" entries must be strings');
      }
      final path = item.trim();
      if (path.isEmpty) {
        throw const FormatException(
          '"clear_fields" must not contain empty paths',
        );
      }
      if (!_allowedClearPaths.contains(path)) {
        throw FormatException('Unknown clear_fields path: "$path"');
      }
      if (!clearSet.add(path)) {
        throw FormatException('Duplicate clear_fields path: "$path"');
      }
    }
    return clearSet;
  }

  static PatchValue<PersonRole> _patchPersonRole(
    Object? raw,
    Set<String> clearSet,
    PersonRole current,
  ) {
    final isClearing = clearSet.contains('entity.person_role');
    if (raw != null && raw is! String) {
      throw const FormatException('"entity.person_role" must be a string');
    }
    final parsed = raw == null ? null : PersonRole.parse(raw);
    if (isClearing && parsed != null) {
      throw const FormatException(
        'Contradictory patch: "entity.person_role" cannot be both set and '
        'listed in clear_fields',
      );
    }
    if (isClearing) return const PatchValue.value(PersonRole.any);
    if (parsed == null || parsed == current) return const PatchValue.absent();
    return PatchValue.value(parsed);
  }

  static PatchValue<FilterCombination> _patchGenreMode(
    Object? raw,
    Set<String> clearSet,
  ) {
    final isClearing = clearSet.contains('filters.genre_mode');
    if (raw != null && raw is! String) {
      throw const FormatException('"filters.genre_mode" must be a string');
    }
    final parsed = raw == null ? null : FilterCombination.parse(raw);
    if (isClearing && parsed != null) {
      throw const FormatException(
        'Contradictory patch: "filters.genre_mode" cannot be both set and '
        'listed in clear_fields',
      );
    }
    if (isClearing) return const PatchValue.value(FilterCombination.all);
    if (parsed == null) return const PatchValue.absent();
    return PatchValue.value(parsed);
  }

  static PatchValue<String> _patchString(
    Object? raw,
    Set<String> clearSet,
    String path,
  ) {
    final isClearing = clearSet.contains(path);
    if (raw != null && raw is! String) {
      throw FormatException('"$path" must be a string, got ${raw.runtimeType}');
    }
    final trimmed = raw is String ? raw.trim() : '';
    if (isClearing) {
      if (trimmed.isNotEmpty) {
        throw FormatException(
          'Contradictory patch: "$path" cannot be both set and listed in '
          'clear_fields',
        );
      }
      return const PatchValue.value(null);
    }
    return trimmed.isEmpty
        ? const PatchValue.absent()
        : PatchValue.value(trimmed);
  }

  static PatchValue<int> _patchInt(
    Object? raw,
    Set<String> clearSet,
    String path,
  ) {
    final isClearing = clearSet.contains(path);
    if (raw != null && raw is! int) {
      throw FormatException('"$path" must be an integer');
    }
    if (isClearing) {
      if (raw != null) {
        throw FormatException(
          'Contradictory patch: "$path" cannot be both set and listed in '
          'clear_fields',
        );
      }
      return const PatchValue.value(null);
    }
    return raw == null
        ? const PatchValue.absent()
        : PatchValue.value(raw as int);
  }

  static PatchValue<double> _patchDouble(
    Object? raw,
    Set<String> clearSet,
    String path,
  ) {
    final isClearing = clearSet.contains(path);
    if (raw != null && raw is! num) {
      throw FormatException('"$path" must be a number');
    }
    if (isClearing) {
      if (raw != null) {
        throw FormatException(
          'Contradictory patch: "$path" cannot be both set and listed in '
          'clear_fields',
        );
      }
      return const PatchValue.value(null);
    }
    return raw == null
        ? const PatchValue.absent()
        : PatchValue.value((raw as num).toDouble());
  }

  static PatchValue<List<String>> _patchStringList(
    Object? raw,
    Set<String> clearSet,
    String path,
  ) {
    final isClearing = clearSet.contains(path);
    if (raw != null && raw is! List) {
      throw FormatException('"$path" must be a JSON array');
    }
    final items = <String>[];
    if (raw is List) {
      for (final e in raw) {
        if (e is! String) {
          throw FormatException('"$path" entries must be strings');
        }
        final trimmed = e.trim();
        if (trimmed.isNotEmpty) items.add(trimmed);
      }
    }
    if (isClearing) {
      if (items.isNotEmpty) {
        throw FormatException(
          'Contradictory patch: "$path" cannot be both set and listed in '
          'clear_fields',
        );
      }
      return const PatchValue.value(<String>[]);
    }
    if (items.isEmpty) return const PatchValue.absent();
    return PatchValue.value(List.unmodifiable(items));
  }

  static Map<String, dynamic>? _extractJsonObject(Map<String, dynamic>? body) {
    if (body == null) return null;
    final candidates = body['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final first = candidates.first;
    if (first is! Map) return null;
    final content = first['content'];
    if (content is! Map) return null;
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty) return null;

    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is Map && part['text'] is String) {
        buffer.write(part['text']);
      }
    }
    var text = buffer.toString().trim();
    if (text.isEmpty) return null;

    if (text.startsWith('```')) {
      final nl = text.indexOf('\n');
      if (nl != -1) text = text.substring(nl + 1);
      if (text.endsWith('```')) text = text.substring(0, text.length - 3);
      text = text.trim();
    }

    try {
      final parsed = jsonDecode(text);
      if (parsed is Map<String, dynamic>) return parsed;
    } catch (_) {}
    return null;
  }

  static Map<String, dynamic> _asStrictMap(Object? raw, String field) {
    if (raw == null) return const {};
    if (raw is Map) return Map<String, dynamic>.from(raw);
    throw FormatException('"$field" must be a JSON object');
  }

  static List<String> _parseMatchedCollectionIds(Object? raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is! String) continue;
      final id = item.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      out.add(id);
      if (out.length >= 3) break;
    }
    return List<String>.unmodifiable(out);
  }

  static String? _optionalString(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static String _dioErrorCode(DioException e) {
    final status = e.response?.statusCode;
    if (status != null) return 'http_$status';
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => 'network_timeout',
      DioExceptionType.connectionError => 'network_unreachable',
      _ => 'network_error',
    };
  }
}
