import 'package:dio/dio.dart';

import '../../config/tmdb_config.dart';
import '../../domain/entity/multimedia_item.dart';
import '../data/canonical_genre_mappings.dart';
import '../domain/discovery_enums.dart';
import '../domain/discovery_locale.dart';
import '../domain/media_identity.dart';
import '../domain/media_search_plan.dart';
import 'execution_contracts.dart';
import 'tmdb_keyword_resolver.dart';

/// Executes structured catalog filtering via TMDB `/discover/movie` and
/// `/discover/tv` from a validated [MediaSearchPlan].
///
/// Independent of Gemini, HDRezka, and UI layers.
abstract interface class TmdbDiscoverExecutor {
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  });
}

/// Default HTTP implementation of [TmdbDiscoverExecutor] backed by TMDB v3.
class TmdbHttpDiscoverExecutor implements TmdbDiscoverExecutor {
  TmdbHttpDiscoverExecutor({
    required Dio dio,
    String Function()? apiKeyProvider,
    TmdbKeywordResolver? keywordResolver,
    this.maxResults = 40,
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey),
       _keywordResolver =
           keywordResolver ??
           TmdbHttpKeywordResolver(dio: dio, apiKeyProvider: apiKeyProvider) {
    if (maxResults < 1) {
      throw ArgumentError.value(maxResults, 'maxResults', 'must be >= 1');
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;
  final TmdbKeywordResolver _keywordResolver;

  /// Hard upper bound on normalized items returned across catalogs.
  final int maxResults;

  static const String collapsedGenreWarning =
      'genre_concepts_collapsed_by_catalog';

  static const Set<String> _movieSortAllowlist = {
    'popularity.desc',
    'vote_average.desc',
    'vote_count.desc',
    'primary_release_date.desc',
    'primary_release_date.asc',
  };

  static const Set<String> _tvSortAllowlist = {
    'popularity.desc',
    'vote_average.desc',
    'vote_count.desc',
    'first_air_date.desc',
    'first_air_date.asc',
  };

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    // C4.1-02: Discover executor only handles filter_search plans.
    if (plan.intent != SearchIntent.filterSearch) {
      return DiscoveryExecutionResult.failed(
        'unsupported_discovery_intent',
        warnings: ['expected_filter_search_got_${plan.intent.wireValue}'],
      );
    }

    final validation = plan.validate();
    if (!validation.isValid) {
      return DiscoveryExecutionResult.failed(
        'invalid_search_plan',
        warnings: validation.errors,
      );
    }

    if (plan.blocksExecution) {
      return DiscoveryExecutionResult.failed(
        'plan_requires_clarification',
        warnings: [
          if (plan.clarificationReason != null) plan.clarificationReason!,
        ],
      );
    }

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return DiscoveryExecutionResult.failed('tmdb_api_key_missing');
    }

    final excludedIds = <MediaIdentity>{
      ...sessionExcludedIds,
      ...plan.excludedIds,
    };
    final warnings = <String>[];
    final collapsedGroups = <List<String>>[];
    final unresolvedGenres = <String>{};
    final appliedSorts = <String, String>{};
    var moviePages = 0;
    var tvPages = 0;

    // D1.1 / D1.2: Resolve explicit thematic keyword_concepts via TMDB
    // /search/keyword (strictly separate from mood_concepts).
    String? withKeywordsParam;
    KeywordResolution? keywordResolution;
    if (plan.recommendation.keywordConcepts.isNotEmpty) {
      keywordResolution = await _keywordResolver.resolve(
        queries: plan.recommendation.keywordConcepts,
        cancelToken: cancelToken,
      );
      if (keywordResolution.unresolvedQueries.isNotEmpty) {
        warnings.add(
          'unresolved_keywords:${keywordResolution.unresolvedQueries.join(',')}',
        );
      }
      if (keywordResolution.ambiguousQueries.isNotEmpty) {
        warnings.add(
          'ambiguous_keywords:${keywordResolution.ambiguousQueries.join(',')}',
        );
      }
      if (keywordResolution.failedQueries.isNotEmpty) {
        warnings.add(
          'keyword_lookup_failed:${keywordResolution.failedQueries.join(',')}',
        );
      }
      if (keywordResolution.isEmpty) {
        if (!plan.hasAnyFilter) {
          return DiscoveryExecutionResult.unresolved(
            warnings: warnings,
            metadata: {
              if (keywordResolution.unresolvedQueries.isNotEmpty)
                'unresolved_keywords': keywordResolution.unresolvedQueries,
              if (keywordResolution.ambiguousQueries.isNotEmpty)
                'ambiguous_keywords': keywordResolution.ambiguousQueries,
            },
          );
        }
      } else {
        withKeywordsParam = keywordResolution.ids.join('|');
      }
    }

    final targets = switch (plan.target) {
      MediaTarget.movie => const [MediaTarget.movie],
      MediaTarget.tv => const [MediaTarget.tv],
      MediaTarget.both => const [MediaTarget.movie, MediaTarget.tv],
    };

    final entries = <({MultimediaItem item, double popularity, int index})>[];
    final seenKeys = <MediaIdentity>{};
    var catalogsAttempted = 0;
    var catalogsSkippedForUnsupportedGenres = 0;
    var hadPartialCatalogDegradation = false;
    var genreSemanticsDegraded = false;
    String? lastFailureCode;
    var failedCatalogs = 0;

    for (final catalogTarget in targets) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(
            path: catalogTarget == MediaTarget.movie
                ? '/discover/movie'
                : '/discover/tv',
          ),
          type: DioExceptionType.cancel,
        );
      }

      final isMovie = catalogTarget == MediaTarget.movie;
      final catalogName = isMovie ? 'movie' : 'tv';

      // Strict canonical genre resolution per catalog.
      String? withGenresParam;
      if (plan.filters.genreConcepts.isNotEmpty) {
        final batch = isMovie
            ? CanonicalGenreRegistry.resolveForMovie(plan.filters.genreConcepts)
            : CanonicalGenreRegistry.resolveForTv(plan.filters.genreConcepts);

        unresolvedGenres.addAll(batch.unresolvedConcepts);
        if (batch.collapsedConceptGroups.isNotEmpty) {
          if (!warnings.contains(collapsedGenreWarning)) {
            warnings.add(collapsedGenreWarning);
          }
          collapsedGroups.addAll(batch.collapsedConceptGroups);
          // C4.1-03: In ALL mode, collapsing distinct concepts into one TMDB
          // ID degrades strict AND semantics; in ANY mode OR remains valid.
          if (plan.filters.genreMode == FilterCombination.all) {
            hadPartialCatalogDegradation = true;
            genreSemanticsDegraded = true;
          }
        }

        // C4.1-01: Never weaken AND semantics when any concept is unsupported,
        // and never run an unfiltered query when zero concepts resolve.
        final skipForUnsupportedAll =
            plan.filters.genreMode == FilterCombination.all &&
            batch.unresolvedConcepts.isNotEmpty;
        if (batch.ids.isEmpty || skipForUnsupportedAll) {
          catalogsSkippedForUnsupportedGenres++;
          warnings.add(
            'unsupported_genres_for_$catalogName:'
            '${batch.unresolvedConcepts.join(',')}',
          );
          hadPartialCatalogDegradation = true;
          genreSemanticsDegraded = true;
          continue;
        }

        if (batch.unresolvedConcepts.isNotEmpty) {
          // ANY mode with some resolved and some unresolved -> query resolved
          // genres and mark result partial.
          warnings.add(
            'unresolved_genres_for_$catalogName:'
            '${batch.unresolvedConcepts.join(',')}',
          );
          hadPartialCatalogDegradation = true;
          genreSemanticsDegraded = true;
        }

        final separator = plan.filters.genreMode == FilterCombination.all
            ? ','
            : '|';
        withGenresParam = batch.ids.join(separator);
      }

      final sortBy = _resolveSortBy(
        requested: plan.filters.sortPreference,
        isMovie: isMovie,
        isBothTarget: plan.target == MediaTarget.both,
        warnings: warnings,
      );
      appliedSorts[catalogName] = sortBy;

      final queryParams = _buildDiscoverParams(
        apiKey: apiKey,
        filters: plan.filters,
        locale: locale,
        isMovie: isMovie,
        withGenres: withGenresParam,
        withKeywords: withKeywordsParam,
        sortBy: sortBy,
      );

      catalogsAttempted++;
      final path = isMovie ? '/discover/movie' : '/discover/tv';

      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          path,
          queryParameters: queryParams,
          cancelToken: cancelToken,
        );
        if (isMovie) {
          moviePages = 1;
        } else {
          tvPages = 1;
        }

        final rawResults = _extractList(resp.data?['results']);
        for (final raw in rawResults) {
          final id = raw['id'];
          if (id is! int || id <= 0) continue;

          final contentType = isMovie
              ? MultimediaContentType.movie
              : MultimediaContentType.series;
          final identity = MediaIdentity(contentType: contentType, tmdbId: id);
          if (excludedIds.contains(identity)) continue;
          if (!seenKeys.add(identity)) continue;

          final normalized = <String, dynamic>{
            ...raw,
            'media_type': isMovie ? 'movie' : 'tv',
          };
          final base = MultimediaItem.fromTmdbJson(normalized);
          final rawDate =
              ((isMovie ? raw['release_date'] : raw['first_air_date'])
                      as String?)
                  ?.trim() ??
              '';
          final parsedDate = rawDate.isEmpty
              ? null
              : DateTime.tryParse(rawDate);

          final item = MultimediaItem(
            title: base.title,
            url: 'tmdb://${isMovie ? 'movie' : 'tv'}/$id',
            posterUrl: base.posterUrl,
            bannerUrl: base.bannerUrl,
            description: base.description,
            contentType: contentType,
            year: parsedDate?.year,
            score: base.score,
            tmdbId: id,
            imdbId: base.imdbId,
          );

          final pop = (raw['popularity'] as num?)?.toDouble() ?? 0.0;
          entries.add((
            item: item,
            popularity: pop.isFinite ? pop : 0.0,
            index: entries.length,
          ));
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        failedCatalogs++;
        lastFailureCode = _dioErrorCode(e);
        warnings.add('discover_${catalogName}_failed:$lastFailureCode');
      } catch (_) {
        failedCatalogs++;
        lastFailureCode = 'unexpected_error';
        warnings.add('discover_${catalogName}_failed:unexpected_error');
      }
    }

    final metadata = <String, Object?>{
      'movie_pages': moviePages,
      'tv_pages': tvPages,
      if (collapsedGroups.isNotEmpty)
        'collapsed_genre_groups': List<List<String>>.unmodifiable(
          collapsedGroups,
        ),
      if (unresolvedGenres.isNotEmpty)
        'unresolved_genres': List<String>.unmodifiable(unresolvedGenres),
      if (genreSemanticsDegraded) 'genre_semantics_degraded': true,
      if (appliedSorts.isNotEmpty)
        'applied_sort': Map<String, String>.unmodifiable(appliedSorts),
      if (keywordResolution != null && keywordResolution.keywords.isNotEmpty)
        'resolved_keyword_ids': keywordResolution.ids,
      if (keywordResolution != null &&
          keywordResolution.unresolvedQueries.isNotEmpty)
        'unresolved_keywords': keywordResolution.unresolvedQueries,
      if (keywordResolution != null &&
          keywordResolution.ambiguousQueries.isNotEmpty)
        'ambiguous_keywords': keywordResolution.ambiguousQueries,
    };

    // All requested catalogs were skipped due to unsupported genres -> unresolved.
    if (catalogsAttempted == 0 && catalogsSkippedForUnsupportedGenres > 0) {
      return DiscoveryExecutionResult.unresolved(
        warnings: warnings,
        metadata: metadata,
      );
    }

    // All attempted catalogs failed -> failed.
    if (catalogsAttempted > 0 && failedCatalogs == catalogsAttempted) {
      return DiscoveryExecutionResult.failed(
        lastFailureCode ?? 'discover_failed',
        warnings: warnings,
        metadata: metadata,
      );
    }

    if (entries.isEmpty) {
      return DiscoveryExecutionResult.empty(
        warnings: warnings,
        metadata: metadata,
      );
    }

    // When merging movie + tv (`both`), order deterministically by popularity
    // while preserving TMDB's own page order for single-catalog queries.
    if (plan.target == MediaTarget.both && moviePages > 0 && tvPages > 0) {
      entries.sort((a, b) {
        final cmp = b.popularity.compareTo(a.popularity);
        if (cmp != 0) return cmp;
        return a.index.compareTo(b.index);
      });
    }

    final capped = entries.length > maxResults
        ? entries.sublist(0, maxResults)
        : entries;
    final items = [for (final e in capped) e.item];

    if (failedCatalogs > 0 || hadPartialCatalogDegradation) {
      return DiscoveryExecutionResult.partial(
        items,
        warnings: warnings,
        metadata: metadata,
      );
    }

    return DiscoveryExecutionResult.success(
      items,
      warnings: warnings,
      metadata: metadata,
    );
  }

  Map<String, dynamic> _buildDiscoverParams({
    required String apiKey,
    required PlanFilters filters,
    required DiscoveryLocale locale,
    required bool isMovie,
    required String? withGenres,
    required String? withKeywords,
    required String sortBy,
  }) {
    final params = <String, dynamic>{
      'api_key': apiKey,
      'language': locale.metadataLanguage,
      'include_adult': false,
      'page': 1,
      'sort_by': sortBy,
    };

    if (withGenres != null && withGenres.isNotEmpty) {
      params['with_genres'] = withGenres;
    }
    if (withKeywords != null && withKeywords.isNotEmpty) {
      params['with_keywords'] = withKeywords;
    }

    final dateKey = isMovie ? 'primary_release_date' : 'first_air_date';
    if (filters.yearFrom != null) {
      params['$dateKey.gte'] = '${filters.yearFrom}-01-01';
    }
    if (filters.yearTo != null) {
      params['$dateKey.lte'] = '${filters.yearTo}-12-31';
    }

    if (filters.minimumRating != null) {
      params['vote_average.gte'] = filters.minimumRating;
    }
    if (filters.minimumVoteCount != null) {
      params['vote_count.gte'] = filters.minimumVoteCount;
    }

    // Never infer `with_original_language` from `locale.queryLanguage`.
    final originalLanguage =
        filters.originalLanguage ?? locale.originalLanguage;
    if (originalLanguage != null && originalLanguage.isNotEmpty) {
      params['with_original_language'] = originalLanguage;
    }

    // Only forward explicit ISO 3166-1 region to Movie Discover when requested.
    final region = filters.region ?? locale.region;
    if (isMovie && region != null && region.isNotEmpty) {
      params['region'] = region;
    }

    return params;
  }

  String _resolveSortBy({
    required String? requested,
    required bool isMovie,
    required bool isBothTarget,
    required List<String> warnings,
  }) {
    if (requested == null || requested.trim().isEmpty) {
      return 'popularity.desc';
    }
    final normalized = requested.trim().toLowerCase();
    final allowlist = isMovie ? _movieSortAllowlist : _tvSortAllowlist;
    if (allowlist.contains(normalized)) return normalized;

    // When target == both, safely translate release date sort key across
    // Movie and TV catalogs without dropping the user's sort preference.
    if (isBothTarget) {
      if (!isMovie && normalized == 'primary_release_date.desc') {
        return 'first_air_date.desc';
      }
      if (!isMovie && normalized == 'primary_release_date.asc') {
        return 'first_air_date.asc';
      }
      if (isMovie && normalized == 'first_air_date.desc') {
        return 'primary_release_date.desc';
      }
      if (isMovie && normalized == 'first_air_date.asc') {
        return 'primary_release_date.asc';
      }
    }

    final warning = 'unsupported_sort_preference:$normalized';
    if (!warnings.contains(warning)) {
      warnings.add(warning);
    }
    return 'popularity.desc';
  }

  static List<Map<String, dynamic>> _extractList(Object? raw) {
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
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
