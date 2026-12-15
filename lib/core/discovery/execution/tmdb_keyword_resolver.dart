import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../config/tmdb_config.dart';

/// A verified TMDB keyword resolved via `/search/keyword`.
@immutable
class ResolvedTmdbKeyword {
  final int id;
  final String canonicalName;
  final String requestedQuery;

  const ResolvedTmdbKeyword({
    required this.id,
    required this.canonicalName,
    required this.requestedQuery,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ResolvedTmdbKeyword &&
          other.id == id &&
          other.canonicalName == canonicalName &&
          other.requestedQuery == requestedQuery;

  @override
  int get hashCode => Object.hash(id, canonicalName, requestedQuery);
}

/// Outcome of resolving thematic keyword concepts into verified TMDB IDs.
@immutable
class KeywordResolution {
  final List<ResolvedTmdbKeyword> keywords;
  final List<String> unresolvedQueries;
  final List<String> ambiguousQueries;
  final List<String> failedQueries;

  const KeywordResolution({
    this.keywords = const [],
    this.unresolvedQueries = const [],
    this.ambiguousQueries = const [],
    this.failedQueries = const [],
  });

  bool get isEmpty => keywords.isEmpty;

  List<int> get ids => List<int>.unmodifiable([for (final k in keywords) k.id]);
}

/// Resolves canonical thematic keyword concepts against TMDB `/search/keyword`.
///
/// Never invents TMDB IDs and never conflates `mood_concepts` with TMDB
/// keywords.
abstract interface class TmdbKeywordResolver {
  Future<KeywordResolution> resolve({
    required List<String> queries,
    CancelToken? cancelToken,
  });
}

class _CachedKeywordEntry {
  final List<ResolvedTmdbKeyword> matches;
  final bool ambiguous;
  final DateTime cachedAt;

  const _CachedKeywordEntry({
    required this.matches,
    required this.ambiguous,
    required this.cachedAt,
  });
}

/// Default HTTP + in-memory LRU cached implementation of [TmdbKeywordResolver].
///
/// Rules enforced (D1.1):
/// - Max [maxQueriesPerPlan] unique normalized queries per call (default 5).
/// - At most one `/search/keyword` request per unique uncached query.
/// - Bounded LRU cache ([maxCacheEntries] = 128, [cacheTtl] = 24h).
/// - Never picks the first result blindly: prefers exact normalized match,
///   then unambiguous short full-token match; marks multi-sense ties ambiguous.
class TmdbHttpKeywordResolver implements TmdbKeywordResolver {
  TmdbHttpKeywordResolver({
    required Dio dio,
    String Function()? apiKeyProvider,
    DateTime Function()? clock,
    this.maxQueriesPerPlan = 5,
    this.maxCacheEntries = 128,
    this.cacheTtl = const Duration(hours: 24),
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey),
       _clock = clock ?? DateTime.now {
    if (maxQueriesPerPlan < 1) {
      throw ArgumentError.value(
        maxQueriesPerPlan,
        'maxQueriesPerPlan',
        'must be >= 1',
      );
    }
    if (maxCacheEntries < 1) {
      throw ArgumentError.value(
        maxCacheEntries,
        'maxCacheEntries',
        'must be >= 1',
      );
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;
  final DateTime Function() _clock;
  final int maxQueriesPerPlan;
  final int maxCacheEntries;
  final Duration cacheTtl;

  final LinkedHashMap<String, _CachedKeywordEntry> _cache =
      LinkedHashMap<String, _CachedKeywordEntry>();

  static const int _maxTagNameLength = 42;
  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  @visibleForTesting
  int get cacheSize => _cache.length;

  @visibleForTesting
  void clearCache() => _cache.clear();

  @override
  Future<KeywordResolution> resolve({
    required List<String> queries,
    CancelToken? cancelToken,
  }) async {
    if (queries.isEmpty) return const KeywordResolution();

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return KeywordResolution(
        failedQueries: List<String>.unmodifiable(
          queries.map((q) => q.trim()).where((q) => q.isNotEmpty),
        ),
      );
    }

    // Deduplicate by normalized query and enforce per-plan budget.
    final uniqueQueries = <({String raw, String norm})>[];
    final seenNorms = <String>{};
    for (final raw in queries) {
      final trimmed = raw.trim();
      final norm = _normalize(trimmed);
      if (norm.length < 2) continue;
      if (!seenNorms.add(norm)) continue;
      uniqueQueries.add((raw: trimmed, norm: norm));
      if (uniqueQueries.length >= maxQueriesPerPlan) break;
    }

    if (uniqueQueries.isEmpty) return const KeywordResolution();

    final resolved = <ResolvedTmdbKeyword>[];
    final seenKeywordIds = <int>{};
    final unresolved = <String>[];
    final ambiguous = <String>[];
    final failed = <String>[];

    for (final entry in uniqueQueries) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: '/search/keyword'),
          type: DioExceptionType.cancel,
        );
      }

      final cached = _readCache(entry.norm);
      if (cached != null) {
        _collectCached(
          cached: cached,
          requestedQuery: entry.raw,
          resolved: resolved,
          seenKeywordIds: seenKeywordIds,
          unresolved: unresolved,
          ambiguous: ambiguous,
        );
        continue;
      }

      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          '/search/keyword',
          queryParameters: {'api_key': apiKey, 'query': entry.raw, 'page': 1},
          cancelToken: cancelToken,
        );
        final rawList = resp.data?['results'];
        final candidates = _parseCandidates(rawList);
        final outcome = _selectVerifiedMatch(
          requestedQuery: entry.raw,
          normQuery: entry.norm,
          candidates: candidates,
        );
        _writeCache(entry.norm, outcome);
        _collectCached(
          cached: outcome,
          requestedQuery: entry.raw,
          resolved: resolved,
          seenKeywordIds: seenKeywordIds,
          unresolved: unresolved,
          ambiguous: ambiguous,
        );
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        failed.add(entry.raw);
      } catch (_) {
        failed.add(entry.raw);
      }
    }

    return KeywordResolution(
      keywords: List<ResolvedTmdbKeyword>.unmodifiable(resolved),
      unresolvedQueries: List<String>.unmodifiable(unresolved),
      ambiguousQueries: List<String>.unmodifiable(ambiguous),
      failedQueries: List<String>.unmodifiable(failed),
    );
  }

  void _collectCached({
    required _CachedKeywordEntry cached,
    required String requestedQuery,
    required List<ResolvedTmdbKeyword> resolved,
    required Set<int> seenKeywordIds,
    required List<String> unresolved,
    required List<String> ambiguous,
  }) {
    if (cached.ambiguous) {
      ambiguous.add(requestedQuery);
      return;
    }
    if (cached.matches.isEmpty) {
      unresolved.add(requestedQuery);
      return;
    }
    for (final m in cached.matches) {
      if (seenKeywordIds.add(m.id)) {
        resolved.add(
          ResolvedTmdbKeyword(
            id: m.id,
            canonicalName: m.canonicalName,
            requestedQuery: requestedQuery,
          ),
        );
      }
    }
  }

  _CachedKeywordEntry? _readCache(String normKey) {
    final entry = _cache.remove(normKey);
    if (entry == null) return null;
    if (_clock().difference(entry.cachedAt) > cacheTtl) {
      return null;
    }
    // Re-insert at tail to preserve LRU recency.
    _cache[normKey] = entry;
    return entry;
  }

  void _writeCache(String normKey, _CachedKeywordEntry entry) {
    _cache.remove(normKey);
    while (_cache.length >= maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[normKey] = entry;
  }

  List<({int id, String name, String norm})> _parseCandidates(Object? rawList) {
    if (rawList is! List) return const [];
    final out = <({int id, String name, String norm})>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final id = item['id'];
      final name = (item['name'] as String?)?.trim() ?? '';
      if (id is! int || id <= 0 || name.isEmpty) continue;
      // Filter out noisy spam comma-stuffed TMDB tags.
      if (name.length > _maxTagNameLength || name.contains(',')) continue;
      final norm = _normalize(name);
      if (norm.isEmpty) continue;
      out.add((id: id, name: name, norm: norm));
    }
    return out;
  }

  _CachedKeywordEntry _selectVerifiedMatch({
    required String requestedQuery,
    required String normQuery,
    required List<({int id, String name, String norm})> candidates,
  }) {
    final now = _clock();
    if (candidates.isEmpty) {
      return _CachedKeywordEntry(
        matches: const [],
        ambiguous: false,
        cachedAt: now,
      );
    }

    // Tier 1: Exact normalized name match (or simple singular/plural variant).
    final exact = [
      for (final c in candidates)
        if (c.norm == normQuery) c,
    ];
    if (exact.length == 1) {
      return _CachedKeywordEntry(
        matches: [
          ResolvedTmdbKeyword(
            id: exact.first.id,
            canonicalName: exact.first.name,
            requestedQuery: requestedQuery,
          ),
        ],
        ambiguous: false,
        cachedAt: now,
      );
    }
    if (exact.length > 1) {
      return _CachedKeywordEntry(
        matches: const [],
        ambiguous: true,
        cachedAt: now,
      );
    }

    // Tier 1b: Exact singular/plural normalized match (e.g. "vampires" -> "vampire").
    final singularOrPlural = [
      for (final c in candidates)
        if (_isSingularPluralMatch(c.norm, normQuery)) c,
    ];
    if (singularOrPlural.length == 1) {
      return _CachedKeywordEntry(
        matches: [
          ResolvedTmdbKeyword(
            id: singularOrPlural.first.id,
            canonicalName: singularOrPlural.first.name,
            requestedQuery: requestedQuery,
          ),
        ],
        ambiguous: false,
        cachedAt: now,
      );
    }

    // Tier 2: Full-token containment match. Accept ONLY if unambiguous (single
    // clean match) so we never guess among unrelated sub-concepts like
    // "chinese new year" vs "iranian new year".
    final queryTokens = normQuery
        .split(' ')
        .where((t) => t.length >= 2)
        .toSet();
    if (queryTokens.isNotEmpty) {
      final tokenMatches = [
        for (final c in candidates)
          if (queryTokens.every(c.norm.split(' ').toSet().contains)) c,
      ];
      if (tokenMatches.length == 1) {
        return _CachedKeywordEntry(
          matches: [
            ResolvedTmdbKeyword(
              id: tokenMatches.first.id,
              canonicalName: tokenMatches.first.name,
              requestedQuery: requestedQuery,
            ),
          ],
          ambiguous: false,
          cachedAt: now,
        );
      }
      if (tokenMatches.length > 1) {
        return _CachedKeywordEntry(
          matches: const [],
          ambiguous: true,
          cachedAt: now,
        );
      }
    }

    return _CachedKeywordEntry(
      matches: const [],
      ambiguous: false,
      cachedAt: now,
    );
  }

  static bool _isSingularPluralMatch(String a, String b) {
    if (a == '${b}s' || b == '${a}s') return true;
    if (a == '${b}es' || b == '${a}es') return true;
    if (a.endsWith('ies') && b.endsWith('y') && a.length > 3) {
      return a.substring(0, a.length - 3) == b.substring(0, b.length - 1);
    }
    if (b.endsWith('ies') && a.endsWith('y') && b.length > 3) {
      return b.substring(0, b.length - 3) == a.substring(0, a.length - 1);
    }
    return false;
  }

  static String _normalize(String raw) => raw
      .toLowerCase()
      .replaceAll(_punctuationRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();
}
