import 'package:dio/dio.dart';

import '../../config/tmdb_config.dart';
import '../../domain/entity/multimedia_item.dart';
import '../domain/discovery_locale.dart';
import 'execution_contracts.dart';

/// Resolves a franchise name into an ordered list of real TMDB works.
///
/// Independent of Gemini and HDRezka — operates exclusively against TMDB
/// collection and movie endpoints.
abstract interface class TmdbFranchiseExecutor {
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String franchiseName,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  });
}

/// Default HTTP implementation of [TmdbFranchiseExecutor] backed by TMDB v3.
///
/// Resolution flow:
/// 1. Primary search via `GET /search/collection` (at most one primary call).
///    - Single unambiguous match → fetch `GET /collection/{id}` → sort `parts[]`
///      by official release date ascending (undated items placed last, never
///      fabricating missing dates).
///    - Multiple indistinguishable candidates → return `ambiguous` with
///      candidates (never arbitrarily picking the first entry).
/// 2. Bounded fallback when `/search/collection` returns nothing:
///    - `GET /search/movie` → inspect at most [maxFallbackMovieDetails]
///      candidates via `GET /movie/{id}` to collect unique
///      `belongs_to_collection.id`.
///    - Exactly 1 unique official collection → fetch `/collection/{id}`.
///    - Multiple distinct collections → return `ambiguous`.
///    - Zero collections → if ≥2 searched movies closely match the franchise
///      name, return `partial` with `isInferred: true` and an explicit warning;
///      otherwise return `unresolved`.
class TmdbHttpFranchiseExecutor implements TmdbFranchiseExecutor {
  TmdbHttpFranchiseExecutor({
    required Dio dio,
    String Function()? apiKeyProvider,
    this.maxFallbackMovieDetails = 4,
    this.maxInferredItems = 12,
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey) {
    if (maxFallbackMovieDetails < 1) {
      throw ArgumentError.value(
        maxFallbackMovieDetails,
        'maxFallbackMovieDetails',
        'must be >= 1',
      );
    }
    if (maxInferredItems < 1) {
      throw ArgumentError.value(
        maxInferredItems,
        'maxInferredItems',
        'must be >= 1',
      );
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;

  /// Hard upper bound on `/movie/{id}` detail requests during fallback so a
  /// franchise miss never triggers a cascade of network calls on TV.
  final int maxFallbackMovieDetails;

  /// Hard upper bound on items returned by inferred movie-only fallback.
  final int maxInferredItems;

  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');
  static final RegExp _collectionSuffixRegex = RegExp(
    r'(?<!\p{L})(collection|film series|movie series|saga|trilogy|коллекция|серия фильмов|colección|série|reihe)(?!\p{L})',
    caseSensitive: false,
    unicode: true,
  );

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String franchiseName,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  }) async {
    final query = franchiseName.trim();
    if (query.isEmpty) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const ['empty_franchise_name'],
      );
    }

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return DiscoveryExecutionResult.failed('tmdb_api_key_missing');
    }

    try {
      // Step 1: Primary collection search (at most one call).
      final searchResp = await _dio.get<Map<String, dynamic>>(
        '/search/collection',
        queryParameters: {
          'api_key': apiKey,
          'query': query,
          'language': locale.metadataLanguage,
          'include_adult': false,
          'page': 1,
        },
        cancelToken: cancelToken,
      );

      final rawCollections = _extractResultList(searchResp.data);
      final resolution = _resolveCollectionCandidates(query, rawCollections);

      if (resolution.isAmbiguous) {
        return DiscoveryExecutionResult.ambiguous(resolution.candidates);
      }

      if (resolution.isResolved) {
        return await _fetchCollectionParts(
          collectionId: resolution.resolved!.id,
          apiKey: apiKey,
          locale: locale,
          cancelToken: cancelToken,
        );
      }

      // Step 2: Bounded fallback via /search/movie -> /movie/{id} -> belongs_to_collection.
      return await _executeBoundedMovieFallback(
        query: query,
        apiKey: apiKey,
        locale: locale,
        cancelToken: cancelToken,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return _mapDioFailure(e);
    } catch (_) {
      return DiscoveryExecutionResult.failed('unexpected_error');
    }
  }

  Future<DiscoveryExecutionResult<MultimediaItem>> _fetchCollectionParts({
    required int collectionId,
    required String apiKey,
    required DiscoveryLocale locale,
    required CancelToken? cancelToken,
    List<String> extraWarnings = const [],
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/collection/$collectionId',
      queryParameters: {'api_key': apiKey, 'language': locale.metadataLanguage},
      cancelToken: cancelToken,
    );

    final rawParts = resp.data?['parts'];
    if (rawParts is! List || rawParts.isEmpty) {
      return DiscoveryExecutionResult.empty(warnings: extraWarnings);
    }

    final items = _normalizeAndSortMovieRecords(rawParts);
    if (items.isEmpty) {
      return DiscoveryExecutionResult.empty(warnings: extraWarnings);
    }

    return DiscoveryExecutionResult.success(items, warnings: extraWarnings);
  }

  Future<DiscoveryExecutionResult<MultimediaItem>>
  _executeBoundedMovieFallback({
    required String query,
    required String apiKey,
    required DiscoveryLocale locale,
    required CancelToken? cancelToken,
  }) async {
    final movieSearchResp = await _dio.get<Map<String, dynamic>>(
      '/search/movie',
      queryParameters: {
        'api_key': apiKey,
        'query': query,
        'language': locale.metadataLanguage,
        'include_adult': false,
        'page': 1,
      },
      cancelToken: cancelToken,
    );

    final rawMovies = _extractResultList(movieSearchResp.data);
    if (rawMovies.isEmpty) {
      return DiscoveryExecutionResult.unresolved();
    }

    final bounded = <Map<String, dynamic>>[];
    for (final movie in rawMovies) {
      final id = movie['id'];
      if (id is int && id > 0) {
        bounded.add(movie);
        if (bounded.length >= maxFallbackMovieDetails) break;
      }
    }
    if (bounded.isEmpty) {
      return DiscoveryExecutionResult.unresolved();
    }

    final discoveredCollections = <int, EntityCandidate>{};
    final warnings = <String>[];
    var detailFailures = 0;

    for (final movie in bounded) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: '/movie/${movie['id']}'),
          type: DioExceptionType.cancel,
        );
      }
      final movieId = movie['id'] as int;
      try {
        final detailResp = await _dio.get<Map<String, dynamic>>(
          '/movie/$movieId',
          queryParameters: {
            'api_key': apiKey,
            'language': locale.metadataLanguage,
          },
          cancelToken: cancelToken,
        );
        final rawBelongs = detailResp.data?['belongs_to_collection'];
        if (rawBelongs is Map) {
          final colId = rawBelongs['id'];
          final colName = (rawBelongs['name'] as String?)?.trim() ?? '';
          if (colId is int && colId > 0 && colName.isNotEmpty) {
            discoveredCollections.putIfAbsent(
              colId,
              () => EntityCandidate(
                id: colId,
                entityType: 'collection',
                name: colName,
                imageUrl: _posterUrl(rawBelongs['poster_path'] as String?),
              ),
            );
          }
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        detailFailures++;
        warnings.add('fallback_movie_detail_failed:$movieId');
      }
    }

    if (detailFailures == bounded.length && discoveredCollections.isEmpty) {
      return DiscoveryExecutionResult.failed(
        'fallback_details_failed',
        warnings: warnings,
      );
    }

    if (discoveredCollections.length == 1) {
      final col = discoveredCollections.values.single;
      return _fetchCollectionParts(
        collectionId: col.id,
        apiKey: apiKey,
        locale: locale,
        cancelToken: cancelToken,
        extraWarnings: [...warnings, 'resolved_via_movie_fallback'],
      );
    }

    if (discoveredCollections.length >= 2) {
      return DiscoveryExecutionResult.ambiguous(
        discoveredCollections.values.toList(),
        warnings: [...warnings, 'ambiguous_collections_from_movie_fallback'],
      );
    }

    // No official TMDB Collection exists — attempt bounded inferred franchise
    // match from the already-fetched /search/movie candidates, clearly marked
    // as `partial` + `isInferred: true`.
    final normQuery = _normalizeName(query);
    final inferredRaw = <Map<String, dynamic>>[
      for (final movie in rawMovies)
        if (_matchesFranchiseQuery(movie, normQuery)) movie,
    ];
    final inferredItems = _normalizeAndSortMovieRecords(inferredRaw);
    if (inferredItems.length >= 2) {
      final capped = inferredItems.length > maxInferredItems
          ? inferredItems.sublist(0, maxInferredItems)
          : inferredItems;
      return DiscoveryExecutionResult.partial(
        capped,
        warnings: [...warnings, 'inferred_franchise_without_tmdb_collection'],
        isInferred: true,
      );
    }

    return DiscoveryExecutionResult.unresolved(warnings: warnings);
  }

  EntityResolution<EntityCandidate> _resolveCollectionCandidates(
    String query,
    List<Map<String, dynamic>> rawCollections,
  ) {
    final candidates = <EntityCandidate>[];
    final seenIds = <int>{};
    for (final raw in rawCollections) {
      final id = raw['id'];
      final name = (raw['name'] as String?)?.trim() ?? '';
      if (id is! int || id <= 0 || name.isEmpty || !seenIds.add(id)) continue;
      candidates.add(
        EntityCandidate(
          id: id,
          entityType: 'collection',
          name: name,
          originalName: (raw['original_name'] as String?)?.trim(),
          imageUrl: _posterUrl(raw['poster_path'] as String?),
        ),
      );
    }

    if (candidates.isEmpty) return EntityResolution.unresolved();

    // C3.2-01: Even a single candidate MUST satisfy an exact normalized match
    // against `name` or `original_name` (after stripping generic collection
    // suffixes). A lone non-exact match falls through to bounded movie fallback
    // instead of being blindly accepted as resolved.
    final normQuery = _normalizeCollectionTitle(query);
    final exactMatches = <EntityCandidate>[
      for (final c in candidates)
        if (_normalizeCollectionTitle(c.name) == normQuery ||
            (c.originalName != null &&
                _normalizeCollectionTitle(c.originalName!) == normQuery))
          c,
    ];

    if (exactMatches.length == 1) {
      return EntityResolution.resolved(exactMatches.single);
    }

    if (candidates.length == 1) {
      return EntityResolution.unresolved();
    }

    return EntityResolution.ambiguous(candidates);
  }

  /// Normalizes TMDB movie records into [MultimediaItem], deduplicating by
  /// `(contentType, tmdbId)` and sorting by official `release_date` ascending
  /// with undated items placed deterministically at the end (without inventing
  /// missing release dates).
  List<MultimediaItem> _normalizeAndSortMovieRecords(List<dynamic> rawRecords) {
    final entries = <({MultimediaItem item, DateTime? releaseDate})>[];
    final seenKeys = <(MultimediaContentType, int)>{};

    for (final raw in rawRecords) {
      if (raw is! Map) continue;
      final map = Map<String, dynamic>.from(raw);
      final id = map['id'];
      if (id is! int || id <= 0) continue;

      final normalizedMap = <String, dynamic>{...map, 'media_type': 'movie'};
      final base = MultimediaItem.fromTmdbJson(normalizedMap);
      final tmdbId = base.tmdbId;
      if (tmdbId == null || tmdbId <= 0) continue;

      final dedupeKey = (base.contentType, tmdbId);
      if (!seenKeys.add(dedupeKey)) continue;

      final rawDate = (map['release_date'] as String?)?.trim() ?? '';
      final parsedDate = _parseOfficialDate(rawDate);

      final item = MultimediaItem(
        title: base.title,
        url: 'tmdb://movie/$tmdbId',
        posterUrl: base.posterUrl,
        bannerUrl: base.bannerUrl,
        description: base.description,
        contentType: MultimediaContentType.movie,
        year: parsedDate?.year,
        score: base.score,
        tmdbId: tmdbId,
        imdbId: base.imdbId,
      );
      entries.add((item: item, releaseDate: parsedDate));
    }

    entries.sort((a, b) {
      final da = a.releaseDate;
      final db = b.releaseDate;
      if (da != null && db != null) {
        final cmp = da.compareTo(db);
        if (cmp != 0) return cmp;
      } else if (da != null) {
        return -1;
      } else if (db != null) {
        return 1;
      }
      return (a.item.tmdbId ?? 0).compareTo(b.item.tmdbId ?? 0);
    });

    return List.unmodifiable([for (final e in entries) e.item]);
  }

  static bool _matchesFranchiseQuery(
    Map<String, dynamic> movie,
    String normQuery,
  ) {
    if (normQuery.length < 2) return false;
    final title = _normalizeName((movie['title'] as String?) ?? '');
    final orig = _normalizeName((movie['original_title'] as String?) ?? '');
    return _startsWithFranchisePrefix(title, normQuery) ||
        _startsWithFranchisePrefix(orig, normQuery);
  }

  static bool _startsWithFranchisePrefix(String candidate, String normQuery) {
    if (candidate.isEmpty) return false;
    if (candidate == normQuery) return true;
    return candidate.startsWith('$normQuery ');
  }

  static DateTime? _parseOfficialDate(String raw) {
    if (raw.isEmpty) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed != null) return parsed;
    return null;
  }

  static String _normalizeName(String raw) => raw
      .toLowerCase()
      .replaceAll(_punctuationRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();

  static String _normalizeCollectionTitle(String raw) =>
      _normalizeName(raw.replaceAll(_collectionSuffixRegex, ' '));

  static List<Map<String, dynamic>> _extractResultList(
    Map<String, dynamic>? body,
  ) {
    final raw = body?['results'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static String? _posterUrl(String? path) {
    if (path == null || path.trim().isEmpty) return null;
    return '${TmdbConfig.posterSizeUrl}$path';
  }

  static DiscoveryExecutionResult<MultimediaItem> _mapDioFailure(
    DioException e,
  ) {
    final status = e.response?.statusCode;
    if (status != null) {
      return DiscoveryExecutionResult.failed('http_$status');
    }
    return switch (e.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => DiscoveryExecutionResult.failed(
        'network_timeout',
      ),
      DioExceptionType.connectionError => DiscoveryExecutionResult.failed(
        'network_unreachable',
      ),
      _ => DiscoveryExecutionResult.failed('network_error'),
    };
  }
}
