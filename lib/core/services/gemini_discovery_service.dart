import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../config/gemini_config.dart';
import '../domain/entity/multimedia_item.dart';
import '../logger/app_logger.dart';
import 'tmdb_service.dart';

/// A single structured movie/TV recommendation produced by Gemini.
class GeminiRecommendation {
  final String title;
  final String originalTitle;
  final int year;
  final String mediaType; // 'movie' | 'tv'
  final String reason;

  const GeminiRecommendation({
    required this.title,
    required this.originalTitle,
    required this.year,
    required this.mediaType,
    required this.reason,
  });

  factory GeminiRecommendation.fromJson(Map<String, dynamic> json) {
    final rawType = (json['media_type'] as String? ?? 'movie').toLowerCase();
    return GeminiRecommendation(
      title: (json['title'] as String? ?? '').trim(),
      originalTitle: (json['original_title'] as String? ?? '').trim(),
      year: (json['year'] as num?)?.toInt() ?? 0,
      mediaType: rawType == 'tv' ? 'tv' : 'movie',
      reason: (json['reason'] as String? ?? '').trim(),
    );
  }

  Map<String, dynamic> toHistoryJson() => {
    'title': title,
    'original_title': originalTitle,
    'year': year,
    'media_type': mediaType,
  };
}

/// One completed user→model exchange stored in the in-memory discovery session.
class GeminiDiscoveryTurn {
  final String query;
  final String summary;
  final List<GeminiRecommendation> recommendations;

  const GeminiDiscoveryTurn({
    required this.query,
    required this.summary,
    required this.recommendations,
  });

  /// Compact JSON representation sent back as the `model` turn in multi-turn
  /// Gemini `contents` so follow-up prompts ("already seen these", "only from
  /// the last 2 years", etc.) retain exact awareness of prior recommendations.
  String toModelHistoryText() => jsonEncode({
    'is_discovery': true,
    'is_follow_up': false,
    'summary': summary,
    'recommendations': recommendations.map((r) => r.toHistoryJson()).toList(),
  });
}

/// Result of a Gemini AI discovery query, resolved to real TMDB cards.
class GeminiDiscoveryResult {
  final bool isDiscovery;
  final bool isFollowUp;
  final String summary;
  final List<GeminiRecommendation> recommendations;
  final List<MultimediaItem> items;

  const GeminiDiscoveryResult({
    this.isDiscovery = false,
    this.isFollowUp = false,
    required this.summary,
    required this.recommendations,
    required this.items,
  });
}

/// Calls the official Gemini Developer API (`generativelanguage.googleapis.com`)
/// with JSON Structured Outputs to classify intent and interpret natural-language
/// movie/show discovery requests (including multi-turn refinements in memory),
/// then resolves each recommendation against [TmdbService] so every returned
/// card has a real TMDB ID, poster, backdrop, and rating.
class GeminiDiscoveryService {
  GeminiDiscoveryService({
    required TmdbService tmdb,
    Dio? dio,
    this.maxHistoryTurns = 8,
  }) : _tmdb = tmdb,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 18),
               headers: const {'Content-Type': 'application/json'},
             ),
           );

  final TmdbService _tmdb;
  final Dio _dio;
  final int maxHistoryTurns;

  final List<GeminiDiscoveryTurn> _history = [];

  static final _cyrillicRegex = RegExp(r'[\u0400-\u04FF]');
  static final _explicitPrefixRegex = RegExp(
    r'^(?:\?|ai:|gemini:)\s*',
    caseSensitive: false,
  );

  /// Read-only view of the active in-memory discovery conversation turns.
  List<GeminiDiscoveryTurn> get history => List.unmodifiable(_history);

  /// Number of completed turns in the current discovery session.
  int get turnCount => _history.length;

  /// Whether there is an active discovery conversation in memory.
  bool get hasHistory => _history.isNotEmpty;

  /// Most recent non-empty summary returned by Gemini in this session.
  String get lastSummary => _history.isEmpty ? '' : _history.last.summary;

  /// Clears the in-memory discovery conversation history.
  void clearHistory() {
    _history.clear();
  }

  /// Strips an explicit `?`, `ai:`, or `gemini:` prefix if present.
  static String stripExplicitPrefix(String query) =>
      query.trim().replaceFirst(_explicitPrefixRegex, '').trim();

  /// True when [query] explicitly requests Gemini AI (`? ...`, `ai: ...`,
  /// `gemini: ...`).
  static bool hasExplicitPrefix(String query) =>
      _explicitPrefixRegex.hasMatch(query.trim());

  /// Sends [query] together with any in-memory conversation history to Gemini
  /// Developer API. Gemini itself decides whether [query] is a discovery /
  /// recommendation / follow-up refinement request (`is_discovery: true`) or a
  /// plain title lookup (`is_discovery: false`) without hardcoded keyword regexes.
  ///
  /// When [query] is a discovery request, recommendations are resolved to real
  /// TMDB [MultimediaItem] cards and the exchange is appended to the session
  /// history (or starts a fresh session if the model marks `is_follow_up: false`).
  Future<GeminiDiscoveryResult> discover(
    String query, {
    CancelToken? cancelToken,
    String? language,
  }) async {
    final apiKey = GeminiConfig.apiKey;
    final forceDiscovery = hasExplicitPrefix(query);
    final cleanQuery = stripExplicitPrefix(query);
    if (apiKey.isEmpty || cleanQuery.length < 2) {
      return const GeminiDiscoveryResult(
        summary: '',
        recommendations: [],
        items: [],
      );
    }

    final historySnapshot = List<GeminiDiscoveryTurn>.from(_history);

    final rawJson = await _requestStructuredRecommendations(
      apiKey: apiKey,
      query: cleanQuery,
      forceDiscovery: forceDiscovery,
      history: historySnapshot,
      cancelToken: cancelToken,
    );
    if (rawJson == null) {
      return const GeminiDiscoveryResult(
        summary: '',
        recommendations: [],
        items: [],
      );
    }

    final modelIsDiscovery = rawJson['is_discovery'] == true;
    final isDiscovery = forceDiscovery || modelIsDiscovery;
    final isFollowUp =
        historySnapshot.isNotEmpty && (rawJson['is_follow_up'] == true);
    final summary = (rawJson['summary'] as String? ?? '').trim();

    if (!isDiscovery) {
      // Plain title search — do not emit a Gemini AI row and leave any active
      // discovery conversation intact so the user can return to it if desired.
      return GeminiDiscoveryResult(
        isDiscovery: false,
        isFollowUp: false,
        summary: summary,
        recommendations: const [],
        items: const [],
      );
    }

    final rawRecs = rawJson['recommendations'];
    final recommendations = <GeminiRecommendation>[
      if (rawRecs is List)
        for (final entry in rawRecs)
          if (entry is Map)
            GeminiRecommendation.fromJson(Map<String, dynamic>.from(entry)),
    ].where((r) => r.title.isNotEmpty || r.originalTitle.isNotEmpty).toList();

    if (recommendations.isEmpty) {
      return GeminiDiscoveryResult(
        isDiscovery: true,
        isFollowUp: isFollowUp,
        summary: summary,
        recommendations: const [],
        items: const [],
      );
    }

    final effectiveLang =
        language ?? (_cyrillicRegex.hasMatch(cleanQuery) ? 'ru-RU' : 'en-US');

    final resolved = await Future.wait(
      recommendations.map(
        (rec) => _resolveRecommendation(rec, language: effectiveLang),
      ),
    );

    final seenIds = <int>{};
    final items = <MultimediaItem>[];
    for (final item in resolved) {
      if (item == null || item.tmdbId == null) continue;
      if (seenIds.add(item.tmdbId!)) {
        items.add(item);
      }
    }

    // Update in-memory conversation history only if not cancelled.
    if (!(cancelToken?.isCancelled ?? false)) {
      if (historySnapshot.isNotEmpty && !isFollowUp) {
        _history.clear();
      }
      _history.add(
        GeminiDiscoveryTurn(
          query: cleanQuery,
          summary: summary,
          recommendations: recommendations,
        ),
      );
      if (_history.length > maxHistoryTurns) {
        _history.removeRange(0, _history.length - maxHistoryTurns);
      }
    }

    return GeminiDiscoveryResult(
      isDiscovery: true,
      isFollowUp: isFollowUp,
      summary: summary,
      recommendations: recommendations,
      items: items,
    );
  }

  Future<Map<String, dynamic>?> _requestStructuredRecommendations({
    required String apiKey,
    required String query,
    required bool forceDiscovery,
    required List<GeminiDiscoveryTurn> history,
    CancelToken? cancelToken,
  }) async {
    final nowYear = DateTime.now().year;
    final contents = <Map<String, dynamic>>[
      for (final turn in history) ...[
        {
          'role': 'user',
          'parts': [
            {'text': turn.query},
          ],
        },
        {
          'role': 'model',
          'parts': [
            {'text': turn.toModelHistoryText()},
          ],
        },
      ],
      {
        'role': 'user',
        'parts': [
          {
            'text': forceDiscovery
                ? '[EXPLICIT AI DISCOVERY REQUEST] $query'
                : query,
          },
        ],
      },
    ];

    final payload = <String, dynamic>{
      'contents': contents,
      'systemInstruction': {
        'parts': [
          {
            'text':
                'You are a smart movie and TV show discovery assistant inside a TV streaming app. '
                'Current year: $nowYear.\n'
                'First, classify the latest user message:\n'
                '- Set is_discovery = false and recommendations = [] ONLY when the user is clearly '
                'typing a specific movie, TV show, or franchise title (or person name) to look it up directly '
                '(e.g. "Die Hard", "Breaking Bad", "Матрица", "Чародеи", "Интерстеллар") AND the message does '
                'NOT start with [EXPLICIT AI DISCOVERY REQUEST].\n'
                '- Set is_discovery = true when:\n'
                '  1. The message starts with [EXPLICIT AI DISCOVERY REQUEST], OR\n'
                '  2. The user asks for recommendations, advice, mood/genre/theme/year/rating filtering, '
                'similar titles, or asks a natural-language question in any language, OR\n'
                '  3. Prior conversation turns exist and the latest message refines, narrows, rejects, or '
                'continues them (e.g. "already seen these", "newer", "last 2 years", "more", "something lighter", '
                '"нет, это я уже видел", "за последние пару лет", "поновее", "только сериалы", "еще").\n'
                'Second, set is_follow_up:\n'
                '- Set is_follow_up = true if prior turns exist and this message refines or builds on them.\n'
                '- Set is_follow_up = false if there are no prior turns OR the user starts an unrelated new topic.\n'
                'When is_discovery = true:\n'
                '- Return 8 real, well-known, high-quality movie or TV show recommendations matching the full '
                'intent across the conversation.\n'
                '- If is_follow_up = true, DO NOT repeat titles already recommended in earlier model turns '
                'unless the user explicitly asks to keep them.\n'
                '- Always provide the exact localized title in the user language, the exact original_title '
                '(as listed on TMDB), the exact release year, media_type ("movie" or "tv"), a concise '
                '1-sentence reason in the user language, and a short summary in the user language describing '
                'the selection.',
          },
        ],
      },
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseSchema': {
          'type': 'OBJECT',
          'properties': {
            'is_discovery': {'type': 'BOOLEAN'},
            'is_follow_up': {'type': 'BOOLEAN'},
            'summary': {'type': 'STRING'},
            'recommendations': {
              'type': 'ARRAY',
              'items': {
                'type': 'OBJECT',
                'properties': {
                  'title': {'type': 'STRING'},
                  'original_title': {'type': 'STRING'},
                  'year': {'type': 'INTEGER'},
                  'media_type': {
                    'type': 'STRING',
                    'enum': ['movie', 'tv'],
                  },
                  'reason': {'type': 'STRING'},
                },
                'required': [
                  'title',
                  'original_title',
                  'year',
                  'media_type',
                  'reason',
                ],
              },
            },
          },
          'required': [
            'is_discovery',
            'is_follow_up',
            'summary',
            'recommendations',
          ],
        },
        'temperature': 0.5,
      },
    };

    final models = <String>[
      GeminiConfig.defaultModel,
      if (GeminiConfig.fallbackModel != GeminiConfig.defaultModel)
        GeminiConfig.fallbackModel,
    ];

    for (var i = 0; i < models.length; i++) {
      final model = models[i];
      final url =
          'https://generativelanguage.googleapis.com/v1beta/models/$model:generateContent';
      try {
        final response = await _dio.post<Map<String, dynamic>>(
          url,
          queryParameters: {'key': apiKey},
          data: payload,
          cancelToken: cancelToken,
        );
        final parsed = _extractJsonPayload(response.data);
        if (parsed != null) return parsed;
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        final status = e.response?.statusCode;
        final hasNext = i + 1 < models.length;
        if (hasNext && (status == 404 || status == 400 || status == 503)) {
          talker.warning(
            'GeminiDiscovery: model $model returned HTTP $status, '
            'retrying with ${models[i + 1]}',
          );
          continue;
        }
        talker.warning(
          'GeminiDiscovery: request failed ($status): ${e.message}',
        );
        return null;
      } catch (e) {
        talker.warning('GeminiDiscovery: unexpected error: $e');
        return null;
      }
    }
    return null;
  }

  Map<String, dynamic>? _extractJsonPayload(Map<String, dynamic>? body) {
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

    // Strip markdown fences defensively even though responseMimeType is JSON.
    if (text.startsWith('```')) {
      final firstNewline = text.indexOf('\n');
      if (firstNewline != -1) {
        text = text.substring(firstNewline + 1);
      }
      if (text.endsWith('```')) {
        text = text.substring(0, text.length - 3);
      }
      text = text.trim();
    }

    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (e) {
      debugPrint('[GeminiDiscovery] JSON parse error: $e');
    }
    return null;
  }

  Future<MultimediaItem?> _resolveRecommendation(
    GeminiRecommendation rec, {
    required String language,
  }) async {
    final desiredType = rec.mediaType == 'tv'
        ? MultimediaContentType.series
        : MultimediaContentType.movie;

    final queries = <String>[
      if (rec.originalTitle.isNotEmpty) rec.originalTitle,
      if (rec.title.isNotEmpty && rec.title != rec.originalTitle) rec.title,
    ];

    List<MultimediaItem> candidates = const [];
    for (final q in queries) {
      try {
        final found = await _tmdb.multiSearch(
          query: q,
          language: language,
          page: 1,
        );
        if (found.isNotEmpty) {
          candidates = found;
          break;
        }
      } catch (_) {}
    }
    if (candidates.isEmpty) return null;

    MultimediaItem? best;
    var bestScore = -1;
    final normTitle = rec.title.toLowerCase();
    final normOrig = rec.originalTitle.toLowerCase();

    for (final c in candidates) {
      if (c.tmdbId == null) continue;
      var score = 0;
      if (c.contentType == desiredType) score += 20;
      if (rec.year > 0 && c.year != null) {
        final diff = (c.year! - rec.year).abs();
        if (diff == 0) {
          score += 30;
        } else if (diff == 1) {
          score += 18;
        } else if (diff <= 3) {
          score += 5;
        }
      }
      final cTitle = c.title.toLowerCase();
      if (cTitle == normTitle || cTitle == normOrig) {
        score += 25;
      } else if (cTitle.contains(normTitle) ||
          (normOrig.isNotEmpty && cTitle.contains(normOrig))) {
        score += 10;
      }
      if (c.posterUrl.isNotEmpty) score += 5;

      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }

    if (best == null) return null;

    final overview = best.description?.trim() ?? '';
    final combinedDescription = rec.reason.isNotEmpty
        ? (overview.isNotEmpty ? '${rec.reason}\n\n$overview' : rec.reason)
        : best.description;

    return MultimediaItem(
      title: best.title,
      url: best.url,
      posterUrl: best.posterUrl,
      bannerUrl: best.bannerUrl,
      logoUrl: best.logoUrl,
      description: combinedDescription,
      contentType: best.contentType,
      provider: 'gemini_ai',
      year: best.year ?? (rec.year > 0 ? rec.year : null),
      score: best.score,
      imdbRating: best.imdbRating,
      kpRating: best.kpRating,
      rezkaRating: best.rezkaRating,
      tmdbId: best.tmdbId,
      imdbId: best.imdbId,
      source: 'gemini_ai',
    );
  }
}