import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../services/hdrezka_collections_service.dart';
import '../domain/discovery_locale.dart';
import 'execution_contracts.dart';

/// Cache-only executor for curated HDRezka collections.
///
/// Never performs network I/O against HDRezka on search queries. Catalog
/// updates are owned separately by [CollectionCatalogRefreshService].
abstract interface class CollectionExecutor {
  Future<DiscoveryExecutionResult<HdrezkaCollection>> execute({
    required String query,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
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
/// good cached catalog.
class CollectionCatalogRefreshService {
  CollectionCatalogRefreshService({
    required CollectionCatalogCache cache,
    required Future<List<HdrezkaCollection>> Function({
      CancelToken? cancelToken,
    })
    fetcher,
  }) : _cache = cache,
       _fetcher = fetcher;

  final CollectionCatalogCache _cache;
  final Future<List<HdrezkaCollection>> Function({CancelToken? cancelToken})
  _fetcher;
  Future<CollectionRefreshResult>? _inFlightRefresh;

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
      final fetched = await _fetcher(cancelToken: cancelToken);
      if (fetched.isEmpty) {
        return CollectionRefreshResult(
          succeeded: false,
          collectionCount: _cache.snapshot?.collections.length ?? 0,
          preservedPreviousSnapshot: hadPrevious,
          errorCode: 'empty_catalog_response',
        );
      }
      _cache.put(fetched);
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
/// Matches queries against the cached catalog in three deterministic tiers:
/// 1. Exact normalized title match.
/// 2. Known alias match (via optional `aliasesByCollectionId`).
/// 3. Full-token match (all normalized query tokens present in title tokens).
///
/// Never picks the first candidate when multiple collections match — returns
/// `ambiguous` with explicit [EntityCandidate]s. Never touches the network.
class CacheOnlyCollectionExecutor implements CollectionExecutor {
  CacheOnlyCollectionExecutor({
    required CollectionCatalogCache cache,
    Map<String, List<String>> aliasesByCollectionId = const {},
    this.maxAmbiguousCandidates = 10,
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
  }

  final CollectionCatalogCache _cache;
  final Map<String, List<String>> _aliasesByCollectionId;
  final int maxAmbiguousCandidates;

  static const String catalogUnavailableWarning =
      'collection_catalog_unavailable';
  static const String catalogStaleWarning = 'collection_catalog_stale';

  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  @override
  Future<DiscoveryExecutionResult<HdrezkaCollection>> execute({
    required String query,
    required DiscoveryLocale locale,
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
    };

    if (_cache.isStale) {
      warnings.add(catalogStaleWarning);
    }

    // Tier 1: Exact normalized title match.
    final exactMatches = <HdrezkaCollection>[
      for (final col in snap.collections)
        if (_normalize(col.title) == normQuery) col,
    ];
    final tier1 = _resolveTier(exactMatches, warnings, metadata);
    if (tier1 != null) return tier1;

    // Tier 2: Known alias match.
    final aliasMatches = <HdrezkaCollection>[
      for (final col in snap.collections)
        if ((_aliasesByCollectionId[col.id] ?? const <String>[]).contains(
          normQuery,
        ))
          col,
    ];
    final tier2 = _resolveTier(aliasMatches, warnings, metadata);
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
      final tier3 = _resolveTier(tokenMatches, warnings, metadata);
      if (tier3 != null) return tier3;
    }

    return DiscoveryExecutionResult.unresolved(
      warnings: warnings,
      metadata: metadata,
    );
  }

  DiscoveryExecutionResult<HdrezkaCollection>? _resolveTier(
    List<HdrezkaCollection> matches,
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
      .replaceAll(_punctuationRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();
}
