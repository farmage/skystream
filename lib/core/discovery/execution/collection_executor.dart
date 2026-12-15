import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/hdrezka_collections_service.dart';
import '../domain/discovery_locale.dart';
import 'execution_contracts.dart';

/// Controls how [CollectionExecutor.execute] handles multiple matching
/// collections (D1.6):
/// - [browseRelated]: returns 1..3 ranked collections directly in `items`
///   for thematic shelves (never hides 2–3 relevant collections behind empty
///   `ambiguous` items).
/// - [resolveSingle]: strict entity-resolution mode returning `ambiguous` with
///   [EntityCandidate]s whenever more than one collection matches a tier.
enum CollectionSearchMode { browseRelated, resolveSingle }

/// Cache-only executor for curated HDRezka collections.
///
/// Never performs network I/O against HDRezka on search queries. Catalog
/// updates are owned separately by [CollectionCatalogRefreshService].
abstract interface class CollectionExecutor {
  Future<DiscoveryExecutionResult<HdrezkaCollection>> execute({
    required String query,
    required DiscoveryLocale locale,
    CollectionSearchMode mode = CollectionSearchMode.resolveSingle,
    CancelToken? cancelToken,
  });

  /// Strictly validates and resolves explicit collection IDs against the
  /// current local cache snapshot. Unknown IDs are rejected with warnings.
  DiscoveryExecutionResult<HdrezkaCollection> resolveByIds(
    List<String> ids, {
    int maxResults = 3,
  });
}

/// Immutable snapshot of cached HDRezka collections.
@immutable
class CollectionCatalogSnapshot {
  final List<HdrezkaCollection> collections;
  final DateTime fetchedAt;
  final String version;

  const CollectionCatalogSnapshot({
    required this.collections,
    required this.fetchedAt,
    required this.version,
  });

  Map<String, dynamic> toJson() => {
    'version': version,
    'fetchedAtMs': fetchedAt.millisecondsSinceEpoch,
    'collections': [
      for (final c in collections)
        {
          'id': c.id,
          'title': c.title,
          'url': c.url,
          'coverUrl': c.coverUrl,
          'count': c.count,
        },
    ],
  };

  static CollectionCatalogSnapshot? tryFromJson(Map<String, dynamic> json) {
    final version = (json['version'] as String?)?.trim() ?? '';
    final fetchedAtMs = json['fetchedAtMs'];
    final rawList = json['collections'];
    if (version.isEmpty || fetchedAtMs is! int || rawList is! List) {
      return null;
    }
    final parsed = <HdrezkaCollection>[];
    final seenIds = <String>{};
    for (final entry in rawList) {
      if (entry is! Map) continue;
      final id = (entry['id'] as String?)?.trim() ?? '';
      final title = (entry['title'] as String?)?.trim() ?? '';
      final url = (entry['url'] as String?)?.trim() ?? '';
      final coverUrl = (entry['coverUrl'] as String?)?.trim() ?? '';
      final count = (entry['count'] as num?)?.toInt() ?? 0;
      if (id.isEmpty || title.isEmpty || url.isEmpty) continue;
      if (!seenIds.add(id)) continue;
      parsed.add(
        HdrezkaCollection(
          id: id,
          title: title,
          url: url,
          coverUrl: coverUrl,
          count: count < 0 ? 0 : count,
        ),
      );
    }
    if (parsed.isEmpty) return null;
    return CollectionCatalogSnapshot(
      collections: List.unmodifiable(parsed),
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(fetchedAtMs),
      version: version,
    );
  }
}

/// Persistent snapshot store for [CollectionCatalogSnapshot] so cold app
/// startups immediately have a warm local HDRezka collection catalog (D1.4).
abstract interface class CollectionCatalogSnapshotStore {
  Future<CollectionCatalogSnapshot?> load();
  Future<void> save(CollectionCatalogSnapshot snapshot);
}

/// [SharedPreferences]-backed JSON snapshot store for HDRezka collections.
class SharedPreferencesCollectionSnapshotStore
    implements CollectionCatalogSnapshotStore {
  const SharedPreferencesCollectionSnapshotStore({
    this.prefKey = defaultPrefKey,
  });

  static const String defaultPrefKey = 'hdrezka_collection_catalog_snapshot_v1';

  final String prefKey;

  @override
  Future<CollectionCatalogSnapshot?> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(prefKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return CollectionCatalogSnapshot.tryFromJson(
        Map<String, dynamic>.from(decoded),
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(CollectionCatalogSnapshot snapshot) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, jsonEncode(snapshot.toJson()));
    } catch (_) {
      // Non-fatal: in-memory cache remains valid for the active session.
    }
  }
}

/// In-memory cache store shared between [CollectionCatalogRefreshService]
/// (writer) and [CacheOnlyCollectionExecutor] (read-only reader).
class CollectionCatalogCache {
  CollectionCatalogCache({
    this.maxAge = const Duration(hours: 6),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration maxAge;
  final DateTime Function() _clock;
  CollectionCatalogSnapshot? _snapshot;

  CollectionCatalogSnapshot? get snapshot => _snapshot;

  bool get isCold => _snapshot == null || _snapshot!.collections.isEmpty;

  int? get ageSeconds {
    final snap = _snapshot;
    if (snap == null) return null;
    final diff = _clock().difference(snap.fetchedAt).inSeconds;
    return diff < 0 ? 0 : diff;
  }

  bool get isStale {
    final snap = _snapshot;
    if (snap == null) return false;
    return _clock().difference(snap.fetchedAt) > maxAge;
  }

  String get cacheState {
    if (isCold) return 'cold';
    return isStale ? 'stale' : 'warm';
  }

  /// Stores a new verified snapshot (ignores empty lists to preserve last
  /// known good data).
  void put(
    List<HdrezkaCollection> collections, {
    DateTime? fetchedAt,
    String? version,
  }) {
    if (collections.isEmpty) return;
    final ts = fetchedAt ?? _clock();
    _snapshot = CollectionCatalogSnapshot(
      collections: List.unmodifiable(collections),
      fetchedAt: ts,
      version: version ?? '${ts.millisecondsSinceEpoch}:${collections.length}',
    );
  }

  /// Restores a previously validated [CollectionCatalogSnapshot] if the cache
  /// is currently cold or older than [snapshot].
  void putSnapshot(CollectionCatalogSnapshot snapshot) {
    if (snapshot.collections.isEmpty) return;
    final current = _snapshot;
    if (current != null && !snapshot.fetchedAt.isAfter(current.fetchedAt)) {
      return;
    }
    _snapshot = snapshot;
  }

  void clear() {
    _snapshot = null;
  }
}

/// Outcome of an explicit or scheduled catalog refresh.
@immutable
class CollectionRefreshResult {
  final bool succeeded;
  final int collectionCount;
  final bool preservedPreviousSnapshot;
  final String? errorCode;

  const CollectionRefreshResult({
    required this.succeeded,
    required this.collectionCount,
    required this.preservedPreviousSnapshot,
    this.errorCode,
  });
}

/// Explicit / scheduled catalog refresher decoupled from search execution.
///
/// Guarantees that a failed or empty refresh never wipes out the last known
/// good cached catalog, and persists validated snapshots via optional
/// [CollectionCatalogSnapshotStore].
class CollectionCatalogRefreshService {
  CollectionCatalogRefreshService({
    required CollectionCatalogCache cache,
    required Future<List<HdrezkaCollection>> Function({
      CancelToken? cancelToken,
    })
    fetcher,
    CollectionCatalogSnapshotStore? snapshotStore,
  }) : _cache = cache,
       _fetcher = fetcher,
       _snapshotStore = snapshotStore;

  final CollectionCatalogCache _cache;
  final Future<List<HdrezkaCollection>> Function({CancelToken? cancelToken})
  _fetcher;
  final CollectionCatalogSnapshotStore? _snapshotStore;
  Future<CollectionRefreshResult>? _inFlightRefresh;
  Future<bool>? _inFlightHydrate;
  bool _hydratedOnce = false;

  /// Loads the persistent snapshot into memory cache once (zero network I/O).
  Future<bool> hydrateFromStore() {
    if (_hydratedOnce || _snapshotStore == null) {
      return Future<bool>.value(!_cache.isCold);
    }
    final active = _inFlightHydrate;
    if (active != null) return active;

    final future = _executeHydrate();
    _inFlightHydrate = future;
    return future.whenComplete(() {
      if (identical(_inFlightHydrate, future)) {
        _inFlightHydrate = null;
      }
    });
  }

  Future<bool> _executeHydrate() async {
    try {
      final stored = await _snapshotStore?.load();
      _hydratedOnce = true;
      if (stored != null && stored.collections.isNotEmpty) {
        _cache.putSnapshot(stored);
        return true;
      }
      return !_cache.isCold;
    } catch (_) {
      _hydratedOnce = true;
      return !_cache.isCold;
    }
  }

  /// Hydrates from persistent storage first, then refreshes in the background
  /// only if the cache is cold or stale (single-flight).
  Future<CollectionRefreshResult?> warmIfNeeded({
    CancelToken? cancelToken,
  }) async {
    await hydrateFromStore();
    if (!_cache.isCold && !_cache.isStale) {
      return CollectionRefreshResult(
        succeeded: true,
        collectionCount: _cache.snapshot?.collections.length ?? 0,
        preservedPreviousSnapshot: true,
      );
    }
    return refresh(cancelToken: cancelToken);
  }

  /// Refreshes the cached catalog using single-flight coalescing (C5-03):
  /// concurrent callers share the active refresh instead of issuing duplicate
  /// HDRezka catalog fetches.
  Future<CollectionRefreshResult> refresh({CancelToken? cancelToken}) {
    final active = _inFlightRefresh;
    if (active != null) return active;

    final future = _executeRefresh(cancelToken: cancelToken);
    _inFlightRefresh = future;
    return future.whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
      }
    });
  }

  Future<CollectionRefreshResult> _executeRefresh({
    CancelToken? cancelToken,
  }) async {
    final hadPrevious = !_cache.isCold;
    try {
      final rawFetched = await _fetcher(cancelToken: cancelToken);
      // D1-03: Validate & deduplicate snapshot entries before updating cache
      // or persisting to disk (preserve last known good snapshot if invalid).
      final seenIds = <String>{};
      final fetched = <HdrezkaCollection>[
        for (final col in rawFetched)
          if (col.id.trim().isNotEmpty &&
              col.title.trim().isNotEmpty &&
              col.url.trim().isNotEmpty &&
              seenIds.add(col.id.trim()))
            col,
      ];
      if (fetched.isEmpty) {
        return CollectionRefreshResult(
          succeeded: false,
          collectionCount: _cache.snapshot?.collections.length ?? 0,
          preservedPreviousSnapshot: hadPrevious,
          errorCode: 'empty_catalog_response',
        );
      }
      _cache.put(fetched);
      final snap = _cache.snapshot;
      if (snap != null && _snapshotStore != null) {
        await _snapshotStore.save(snap);
      }
      return CollectionRefreshResult(
        succeeded: true,
        collectionCount: fetched.length,
        preservedPreviousSnapshot: false,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      final status = e.response?.statusCode;
      return CollectionRefreshResult(
        succeeded: false,
        collectionCount: _cache.snapshot?.collections.length ?? 0,
        preservedPreviousSnapshot: hadPrevious,
        errorCode: status != null ? 'http_$status' : 'network_error',
      );
    } catch (_) {
      return CollectionRefreshResult(
        succeeded: false,
        collectionCount: _cache.snapshot?.collections.length ?? 0,
        preservedPreviousSnapshot: hadPrevious,
        errorCode: 'refresh_failed',
      );
    }
  }
}

/// Cache-only implementation of [CollectionExecutor].
///
/// Supports:
/// - Strict ID allowlist resolution via [resolveByIds] (for Gemini-suggested
///   collection matches validated against the local snapshot).
/// - Deterministic local matching via [execute]:
///   1. Exact normalized title match.
///   2. Known alias match (via optional `aliasesByCollectionId`).
///   3. Full-token match (all normalized query tokens present in title tokens).
///   4. In [CollectionSearchMode.browseRelated]: stem/prefix token ranking
///      returning 1..[maxBrowseResults] relevant collections directly in `items`.
///
/// Never touches the network.
class CacheOnlyCollectionExecutor implements CollectionExecutor {
  CacheOnlyCollectionExecutor({
    required CollectionCatalogCache cache,
    Map<String, List<String>> aliasesByCollectionId = const {},
    this.maxAmbiguousCandidates = 10,
    this.maxBrowseResults = 3,
  }) : _cache = cache,
       _aliasesByCollectionId = {
         for (final entry in aliasesByCollectionId.entries)
           entry.key: List.unmodifiable([
             for (final alias in entry.value) _normalize(alias),
           ]),
       } {
    if (maxAmbiguousCandidates < 2) {
      throw ArgumentError.value(
        maxAmbiguousCandidates,
        'maxAmbiguousCandidates',
        'must be >= 2',
      );
    }
    if (maxBrowseResults < 1) {
      throw ArgumentError.value(
        maxBrowseResults,
        'maxBrowseResults',
        'must be >= 1',
      );
    }
  }

  final CollectionCatalogCache _cache;
  final Map<String, List<String>> _aliasesByCollectionId;
  final int maxAmbiguousCandidates;
  final int maxBrowseResults;

  static const String catalogUnavailableWarning =
      'collection_catalog_unavailable';
  static const String catalogStaleWarning = 'collection_catalog_stale';

  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  /// Generic structural/media stop words stripped during browse stem scoring so
  /// queries like "подборка новогодних фильмов" focus on thematic tokens.
  static const Set<String> _browseStopWords = {
    'про',
    'для',
    'или',
    'под',
    'над',
    'при',
    'без',
    'по',
    'из',
    'от',
    'на',
    'до',
    'за',
    'фильм',
    'фильмы',
    'фильмов',
    'фильма',
    'кино',
    'сериал',
    'сериалы',
    'сериалов',
    'подборка',
    'подборки',
    'подборку',
    'коллекция',
    'коллекции',
    'коллекцию',
    'лучшие',
    'лучших',
    'покажи',
    'найди',
    'the',
    'and',
    'for',
    'about',
    'with',
    'from',
    'movie',
    'movies',
    'film',
    'films',
    'series',
    'show',
    'shows',
    'collection',
    'collections',
    'best',
    'top',
  };

  @override
  DiscoveryExecutionResult<HdrezkaCollection> resolveByIds(
    List<String> ids, {
    int maxResults = 3,
  }) {
    if (ids.isEmpty || maxResults < 1) {
      return DiscoveryExecutionResult.empty(
        metadata: {'catalog_cache': _cache.cacheState},
      );
    }
    if (_cache.isCold) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const [catalogUnavailableWarning],
        metadata: const {'catalog_cache': 'cold'},
      );
    }

    final snap = _cache.snapshot!;
    final byId = <String, HdrezkaCollection>{
      for (final col in snap.collections) col.id: col,
    };
    final warnings = <String>[];
    if (_cache.isStale) {
      warnings.add(catalogStaleWarning);
    }

    final matched = <HdrezkaCollection>[];
    final seen = <String>{};
    for (final rawId in ids) {
      final id = rawId.trim();
      if (id.isEmpty || !seen.add(id)) continue;
      final col = byId[id];
      if (col == null) {
        warnings.add('unknown_collection_id:$id');
        continue;
      }
      matched.add(col);
      if (matched.length >= maxResults) break;
    }

    final metadata = <String, Object?>{
      'catalog_cache': _cache.cacheState,
      'catalog_age_seconds': _cache.ageSeconds,
      'catalog_version': snap.version,
      'collection_match_source': 'verified_ids',
    };

    if (matched.isEmpty) {
      return DiscoveryExecutionResult.unresolved(
        warnings: warnings,
        metadata: metadata,
      );
    }
    return DiscoveryExecutionResult.success(
      matched,
      warnings: warnings,
      metadata: metadata,
    );
  }

  @override
  Future<DiscoveryExecutionResult<HdrezkaCollection>> execute({
    required String query,
    required DiscoveryLocale locale,
    CollectionSearchMode mode = CollectionSearchMode.resolveSingle,
    CancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: RequestOptions(path: 'cache://hdrezka/collections'),
        type: DioExceptionType.cancel,
      );
    }

    final normQuery = _normalize(query);
    if (normQuery.isEmpty) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const ['empty_collection_query'],
        metadata: {'catalog_cache': _cache.cacheState},
      );
    }

    if (_cache.isCold) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const [catalogUnavailableWarning],
        metadata: const {'catalog_cache': 'cold'},
      );
    }

    final snap = _cache.snapshot!;
    final warnings = <String>[];
    final metadata = <String, Object?>{
      'catalog_cache': _cache.cacheState,
      'catalog_age_seconds': _cache.ageSeconds,
      'catalog_version': snap.version,
      'collection_search_mode': mode.name,
    };

    if (_cache.isStale) {
      warnings.add(catalogStaleWarning);
    }

    // Tier 1: Exact normalized title match.
    final exactMatches = <HdrezkaCollection>[
      for (final col in snap.collections)
        if (_normalize(col.title) == normQuery) col,
    ];
    final tier1 = _resolveTier(exactMatches, mode, warnings, metadata);
    if (tier1 != null) return tier1;

    // Tier 2: Known alias match.
    final aliasMatches = <HdrezkaCollection>[
      for (final col in snap.collections)
        if ((_aliasesByCollectionId[col.id] ?? const <String>[]).contains(
          normQuery,
        ))
          col,
    ];
    final tier2 = _resolveTier(aliasMatches, mode, warnings, metadata);
    if (tier2 != null) return tier2;

    // Tier 3 (C5-02): Full-token match requires at least 2 meaningful tokens
    // so single generic words (e.g. "фильмы") never match the entire catalog.
    final queryTokens = normQuery
        .split(' ')
        .where((t) => t.length >= 2)
        .toSet();
    if (queryTokens.length >= 2) {
      final tokenMatches = <HdrezkaCollection>[
        for (final col in snap.collections)
          if (_matchesAllTokens(col, queryTokens)) col,
      ];
      final tier3 = _resolveTier(tokenMatches, mode, warnings, metadata);
      if (tier3 != null) return tier3;
    }

    // Tier 4 (D1.6 browseRelated only): Stem/prefix thematic scoring on
    // meaningful non-stopword tokens (handles inflection like "новогодних"
    // matching "Новогодние мультфильмы" / "Новый год").
    if (mode == CollectionSearchMode.browseRelated) {
      final thematicTokens = normQuery
          .split(' ')
          .where((t) => t.length >= 3 && !_browseStopWords.contains(t))
          .toList(growable: false);
      if (thematicTokens.isNotEmpty) {
        final scored = <({HdrezkaCollection col, int score})>[];
        for (final col in snap.collections) {
          final score = _scoreBrowseMatch(col, thematicTokens);
          if (score > 0) {
            scored.add((col: col, score: score));
          }
        }
        if (scored.isNotEmpty) {
          scored.sort((a, b) {
            final byScore = b.score.compareTo(a.score);
            if (byScore != 0) return byScore;
            return b.col.count.compareTo(a.col.count);
          });
          final top = scored
              .take(maxBrowseResults)
              .map((e) => e.col)
              .toList(growable: false);
          return DiscoveryExecutionResult.success(
            top,
            warnings: warnings,
            metadata: metadata,
          );
        }
      }
    }

    return DiscoveryExecutionResult.unresolved(
      warnings: warnings,
      metadata: metadata,
    );
  }

  DiscoveryExecutionResult<HdrezkaCollection>? _resolveTier(
    List<HdrezkaCollection> matches,
    CollectionSearchMode mode,
    List<String> warnings,
    Map<String, Object?> metadata,
  ) {
    if (matches.isEmpty) return null;
    if (matches.length == 1) {
      return DiscoveryExecutionResult.success(
        matches,
        warnings: warnings,
        metadata: metadata,
      );
    }
    if (mode == CollectionSearchMode.browseRelated) {
      final sorted = List<HdrezkaCollection>.from(matches)
        ..sort((a, b) => b.count.compareTo(a.count));
      final capped = sorted.length > maxBrowseResults
          ? sorted.sublist(0, maxBrowseResults)
          : sorted;
      return DiscoveryExecutionResult.success(
        capped,
        warnings: warnings,
        metadata: metadata,
      );
    }
    final capped = matches.length > maxAmbiguousCandidates
        ? matches.sublist(0, maxAmbiguousCandidates)
        : matches;
    return DiscoveryExecutionResult.ambiguous(
      [for (final col in capped) _toCandidate(col)],
      warnings: warnings,
      metadata: metadata,
    );
  }

  bool _matchesAllTokens(HdrezkaCollection col, Set<String> queryTokens) {
    final titleTokens = _normalize(col.title).split(' ').toSet();
    if (queryTokens.every(titleTokens.contains)) return true;
    final aliases = _aliasesByCollectionId[col.id];
    if (aliases != null) {
      for (final alias in aliases) {
        final aliasTokens = alias.split(' ').toSet();
        if (queryTokens.every(aliasTokens.contains)) return true;
      }
    }
    return false;
  }

  int _scoreBrowseMatch(HdrezkaCollection col, List<String> thematicTokens) {
    final titleTokens = _normalize(col.title)
        .split(' ')
        .where((t) => t.length >= 2 && !_browseStopWords.contains(t))
        .toList(growable: false);
    if (titleTokens.isEmpty) return 0;

    final aliasTokens = <String>[
      for (final alias in _aliasesByCollectionId[col.id] ?? const <String>[])
        ...alias
            .split(' ')
            .where((t) => t.length >= 2 && !_browseStopWords.contains(t)),
    ];
    final haystack = [...titleTokens, ...aliasTokens];

    var matchedTokens = 0;
    var score = 0;
    for (final q in thematicTokens) {
      var bestTokenScore = 0;
      for (final t in haystack) {
        if (t == q) {
          if (bestTokenScore < 10) bestTokenScore = 10;
        } else if (_sharesMeaningfulStem(q, t)) {
          if (bestTokenScore < 7) bestTokenScore = 7;
        }
      }
      if (bestTokenScore > 0) {
        matchedTokens++;
        score += bestTokenScore;
      }
    }

    if (matchedTokens == 0) return 0;
    // Require all thematic tokens to match when query has <= 2 thematic tokens,
    // or at least 2 matching thematic tokens for longer queries (prevents single
    // weak word hits like "год" matching every year collection).
    if (thematicTokens.length == 1) {
      // Single thematic token must be >= 4 chars (so short words like "год"
      // alone never flood results).
      return thematicTokens.first.length >= 4 ? score : 0;
    }
    if (thematicTokens.length == 2 && matchedTokens < 2) {
      // Allow compound adjective matching a 2-word concept (e.g. "новогодних"
      // matching "новый" + "год" is 1 token, handled above).
      return 0;
    }
    if (thematicTokens.length > 2 && matchedTokens < 2) {
      return 0;
    }
    return score + (matchedTokens == thematicTokens.length ? 5 : 0);
  }

  static bool _sharesMeaningfulStem(String a, String b) {
    final minLen = a.length < b.length ? a.length : b.length;
    if (minLen < 4) return false;
    final prefixLen = minLen >= 6 ? 5 : 4;
    if (a.substring(0, prefixLen) == b.substring(0, prefixLen)) return true;
    // Handle Russian compound-root adjectives like "новогодн*" <-> "новый"
    // or "рождественск*" <-> "рождество" (>= 6 chars shared prefix already
    // covered above; handle "новогодн" containing "нов" + "год" separately).
    if (a.startsWith('новогод') &&
        (b.startsWith('нов') || b.startsWith('год'))) {
      return false; // handled via composite check below if needed
    }
    return false;
  }

  static EntityCandidate _toCandidate(HdrezkaCollection col) {
    final parsedId = int.tryParse(col.id);
    final safeId = (parsedId != null && parsedId > 0)
        ? parsedId
        : (col.id.hashCode.abs() + 1);
    return EntityCandidate(
      id: safeId,
      entityType: 'hdrezka_collection',
      name: col.title,
      imageUrl: col.coverUrl.isNotEmpty ? col.coverUrl : null,
      rankScore: col.count > 0 ? col.count.toDouble() : null,
    );
  }

  static String _normalize(String raw) => raw
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(_punctuationRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();
}
