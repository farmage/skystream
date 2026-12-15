import 'package:dio/dio.dart';

import '../../config/tmdb_config.dart';
import '../../domain/entity/multimedia_item.dart';
import '../data/canonical_genre_mappings.dart';
import '../domain/discovery_enums.dart';
import '../domain/discovery_locale.dart';
import '../domain/media_identity.dart';
import '../domain/media_search_plan.dart';
import 'execution_contracts.dart';
import 'tmdb_discover_executor.dart';

/// Executes verified TMDB recommendation lookups from a validated
/// [MediaSearchPlan] with [SearchIntent.recommendation].
///
/// Resolves `seedEntities` strictly to TMDB IDs before querying
/// `/{movie|tv}/{id}/recommendations` (falling back to `/similar` only when
/// filtered recommendations are insufficient), applies remaining plan filters,
/// deduplicates by `(contentType, tmdbId)`, and records seed provenance in
/// `metadata`.
abstract interface class TmdbRecommendationExecutor {
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  });
}

class _ResolvedSeed {
  final SeedEntity seed;
  final int tmdbId;
  final String mediaType; // 'movie' or 'tv'

  const _ResolvedSeed({
    required this.seed,
    required this.tmdbId,
    required this.mediaType,
  });

  MediaIdentity get identity => MediaIdentity(
    contentType: mediaType == 'tv'
        ? MultimediaContentType.series
        : MultimediaContentType.movie,
    tmdbId: tmdbId,
  );
}

/// Default HTTP implementation of [TmdbRecommendationExecutor] backed by TMDB v3.
class TmdbHttpRecommendationExecutor implements TmdbRecommendationExecutor {
  TmdbHttpRecommendationExecutor({
    required Dio dio,
    String Function()? apiKeyProvider,
    TmdbDiscoverExecutor? discoverFallback,
    this.maxResults = 30,
    this.minResultsPerSeed = 8,
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey),
       _discoverFallback =
           discoverFallback ??
           TmdbHttpDiscoverExecutor(
             dio: dio,
             apiKeyProvider: apiKeyProvider,
             maxResults: maxResults,
           ) {
    if (maxResults < 1) {
      throw ArgumentError.value(maxResults, 'maxResults', 'must be >= 1');
    }
    if (minResultsPerSeed < 1) {
      throw ArgumentError.value(
        minResultsPerSeed,
        'minResultsPerSeed',
        'must be >= 1',
      );
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;
  final TmdbDiscoverExecutor _discoverFallback;
  final int maxResults;
  final int minResultsPerSeed;

  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    if (plan.intent != SearchIntent.recommendation) {
      return DiscoveryExecutionResult.failed(
        'unsupported_discovery_intent',
        warnings: ['expected_recommendation_got_${plan.intent.wireValue}'],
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

    final seeds = plan.recommendation.seedEntities;

    // Seedless recommendation: delegate to Discover when catalog filters or
    // explicit thematic keyword_concepts exist (mood_concepts stay separate).
    if (seeds.isEmpty) {
      final hasKeywords = plan.recommendation.keywordConcepts.isNotEmpty;
      if (!plan.hasAnyFilter && !hasKeywords) {
        return DiscoveryExecutionResult.unresolved(
          warnings: const ['no_seed_entities_or_catalog_filters'],
        );
      }
      final filterPlan = MediaSearchPlan(
        schemaVersion: plan.schemaVersion,
        intent: SearchIntent.filterSearch,
        target: plan.target,
        sessionOperation: plan.sessionOperation,
        filters: plan.filters,
        recommendation: hasKeywords
            ? PlanRecommendation(
                keywordConcepts: plan.recommendation.keywordConcepts,
              )
            : PlanRecommendation.empty,
        excludedIds: plan.excludedIds,
      );
      final discoverResult = await _discoverFallback.execute(
        plan: filterPlan,
        locale: locale,
        sessionExcludedIds: sessionExcludedIds,
        cancelToken: cancelToken,
      );
      return _withSourceMetadata(discoverResult, const ['discover']);
    }

    final warnings = <String>[];
    final resolvedSeeds = <_ResolvedSeed>[];
    final unresolvedSeedTitles = <String>[];
    final ambiguousCandidatesBySeed = <String, List<EntityCandidate>>{};
    final allAmbiguousCandidates = <EntityCandidate>[];
    var seedNetworkFailures = 0;
    String? lastErrorCode;

    // Step 1: Strictly resolve each SeedEntity (max 5 enforced by validation).
    for (final seed in seeds) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: '/search/movie'),
          type: DioExceptionType.cancel,
        );
      }
      try {
        final resolution = await _resolveSeed(
          seed: seed,
          apiKey: apiKey,
          locale: locale,
          cancelToken: cancelToken,
        );
        if (resolution.isResolved) {
          resolvedSeeds.add(resolution.resolved!);
        } else if (resolution.isAmbiguous) {
          warnings.add('ambiguous_seed:${seed.title}');
          ambiguousCandidatesBySeed[seed.title] = resolution.candidates;
          allAmbiguousCandidates.addAll(resolution.candidates);
        } else {
          warnings.add('unresolved_seed:${seed.title}');
          unresolvedSeedTitles.add(seed.title);
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        seedNetworkFailures++;
        lastErrorCode = _dioErrorCode(e);
        warnings.add('seed_lookup_failed:${seed.title}:$lastErrorCode');
      }
    }

    final canFallbackToDiscover =
        plan.hasAnyFilter || plan.recommendation.keywordConcepts.isNotEmpty;

    if (resolvedSeeds.isEmpty) {
      // Never mask network failures / rate limits.
      if (seedNetworkFailures > 0) {
        return DiscoveryExecutionResult.failed(
          lastErrorCode ?? 'seed_lookup_failed',
          warnings: warnings,
        );
      }
      // Never bypass seed disambiguation when ambiguous candidates exist.
      if (allAmbiguousCandidates.length >= 2) {
        return DiscoveryExecutionResult.ambiguous(
          allAmbiguousCandidates,
          warnings: warnings,
          metadata: {
            if (unresolvedSeedTitles.isNotEmpty)
              'unresolved_seeds': List<String>.unmodifiable(
                unresolvedSeedTitles,
              ),
          },
        );
      }
      // D1.7b: All seeds unresolved (no network failure, not ambiguous) — when
      // explicit filters or keyword_concepts exist, delegate strictly to
      // TmdbDiscoverExecutor while preserving unresolved_seeds + partial status.
      if (canFallbackToDiscover && unresolvedSeedTitles.isNotEmpty) {
        return _executeDiscoverFallback(
          plan: plan,
          locale: locale,
          sessionExcludedIds: sessionExcludedIds,
          resolvedSeeds: const [],
          unresolvedSeedTitles: unresolvedSeedTitles,
          priorWarnings: warnings,
          priorSources: const [],
          fallbackReason: 'unresolved_seeds',
          fallbackWarning: 'unresolved_seeds_used_discover_fallback',
          forcePartialOnItems: true,
          cancelToken: cancelToken,
        );
      }
      return DiscoveryExecutionResult.unresolved(
        warnings: warnings,
        metadata: {
          if (unresolvedSeedTitles.isNotEmpty)
            'unresolved_seeds': List<String>.unmodifiable(unresolvedSeedTitles),
        },
      );
    }

    // Step 2: Fetch /recommendations (and /similar fallback if insufficient)
    // for each verified seed, tracking provenance per item.
    final excludedIds = <MediaIdentity>{
      ...sessionExcludedIds,
      ...plan.excludedIds,
      for (final s in resolvedSeeds) s.identity,
    };

    final sourcesUsed = <String>{};
    final itemsByKey = <MediaIdentity, MultimediaItem>{};
    final scoreByKey = <MediaIdentity, double>{};
    final provenanceByKey = <MediaIdentity, List<MediaIdentity>>{};
    var seedEndpointFailures = 0;
    var anyHitRateLimit = false;

    // C4.2-03: Align genre filter semantics strictly with TmdbDiscoverExecutor.
    final movieGenreBatch = plan.filters.genreConcepts.isEmpty
        ? null
        : CanonicalGenreRegistry.resolveForMovie(plan.filters.genreConcepts);
    final tvGenreBatch = plan.filters.genreConcepts.isEmpty
        ? null
        : CanonicalGenreRegistry.resolveForTv(plan.filters.genreConcepts);

    final collapsedGenreGroups = <List<String>>[];
    final unresolvedGenreConcepts = <String>{};
    var genreDegraded = false;

    void recordGenreDiagnostics(
      String catalogName,
      GenreBatchResolution? batch,
    ) {
      if (batch == null) return;
      if (batch.collapsedConceptGroups.isNotEmpty) {
        if (!warnings.contains(
          TmdbHttpDiscoverExecutor.collapsedGenreWarning,
        )) {
          warnings.add(TmdbHttpDiscoverExecutor.collapsedGenreWarning);
        }
        collapsedGenreGroups.addAll(batch.collapsedConceptGroups);
        if (plan.filters.genreMode == FilterCombination.all) {
          genreDegraded = true;
        }
      }
      if (batch.unresolvedConcepts.isNotEmpty) {
        unresolvedGenreConcepts.addAll(batch.unresolvedConcepts);
        final prefix =
            (batch.ids.isEmpty ||
                plan.filters.genreMode == FilterCombination.all)
            ? 'unsupported_genres_for_$catalogName'
            : 'unresolved_genres_for_$catalogName';
        final warn = '$prefix:${batch.unresolvedConcepts.join(',')}';
        if (!warnings.contains(warn)) warnings.add(warn);
        genreDegraded = true;
      }
    }

    final hasMovieSeed = resolvedSeeds.any((s) => s.mediaType == 'movie');
    final hasTvSeed = resolvedSeeds.any((s) => s.mediaType == 'tv');
    if (hasMovieSeed) recordGenreDiagnostics('movie', movieGenreBatch);
    if (hasTvSeed) recordGenreDiagnostics('tv', tvGenreBatch);

    var seedsSkippedForUnsupportedGenres = 0;

    for (final resolved in resolvedSeeds) {
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(
            path: '/${resolved.mediaType}/${resolved.tmdbId}/recommendations',
          ),
          type: DioExceptionType.cancel,
        );
      }

      // Skip querying a catalog whose genre constraints cannot be satisfied
      // (ALL with any unresolved concept, or zero resolved concepts).
      final seedBatch = resolved.mediaType == 'movie'
          ? movieGenreBatch
          : tvGenreBatch;
      if (seedBatch != null &&
          (seedBatch.ids.isEmpty ||
              (plan.filters.genreMode == FilterCombination.all &&
                  seedBatch.unresolvedConcepts.isNotEmpty))) {
        seedsSkippedForUnsupportedGenres++;
        continue;
      }

      var acceptedForSeed = 0;
      var recFailed = false;
      var hitRateLimit = false;

      try {
        final recResp = await _dio.get<Map<String, dynamic>>(
          '/${resolved.mediaType}/${resolved.tmdbId}/recommendations',
          queryParameters: {
            'api_key': apiKey,
            'language': locale.metadataLanguage,
            'page': 1,
          },
          cancelToken: cancelToken,
        );
        sourcesUsed.add('recommendations');
        acceptedForSeed += _ingestCandidates(
          rawList: _extractList(recResp.data?['results']),
          seed: resolved,
          plan: plan,
          locale: locale,
          excludedIds: excludedIds,
          movieGenreBatch: movieGenreBatch,
          tvGenreBatch: tvGenreBatch,
          itemsByKey: itemsByKey,
          scoreByKey: scoreByKey,
          provenanceByKey: provenanceByKey,
        );
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        recFailed = true;
        final code = _dioErrorCode(e);
        lastErrorCode = code;
        hitRateLimit = e.response?.statusCode == 429;
        if (hitRateLimit) anyHitRateLimit = true;
        warnings.add(
          'recommendations_failed:${resolved.mediaType}:${resolved.tmdbId}:$code',
        );
      }

      // C4.2-04: Allow one bounded /similar fallback when /recommendations
      // yielded too few filtered results OR hit a transient error (never on
      // HTTP 429 rate-limit!).
      if (!hitRateLimit && acceptedForSeed < minResultsPerSeed) {
        try {
          final simResp = await _dio.get<Map<String, dynamic>>(
            '/${resolved.mediaType}/${resolved.tmdbId}/similar',
            queryParameters: {
              'api_key': apiKey,
              'language': locale.metadataLanguage,
              'page': 1,
            },
            cancelToken: cancelToken,
          );
          final simRaw = _extractList(simResp.data?['results']);
          if (simRaw.isNotEmpty) {
            sourcesUsed.add('similar');
            final simAccepted = _ingestCandidates(
              rawList: simRaw,
              seed: resolved,
              plan: plan,
              locale: locale,
              excludedIds: excludedIds,
              movieGenreBatch: movieGenreBatch,
              tvGenreBatch: tvGenreBatch,
              itemsByKey: itemsByKey,
              scoreByKey: scoreByKey,
              provenanceByKey: provenanceByKey,
            );
            if (recFailed && simAccepted > 0) {
              recFailed = false;
            }
          }
        } on DioException catch (e) {
          if (CancelToken.isCancel(e)) rethrow;
          if (e.response?.statusCode == 429) anyHitRateLimit = true;
          warnings.add(
            'similar_fallback_failed:${resolved.mediaType}:${resolved.tmdbId}:${_dioErrorCode(e)}',
          );
        }
      }

      if (recFailed) {
        seedEndpointFailures++;
      }
    }

    final metadata = <String, Object?>{
      'seed_tmdb_ids': List<int>.unmodifiable([
        for (final s in resolvedSeeds) s.tmdbId,
      ]),
      'recommendation_sources': List<String>.unmodifiable(sourcesUsed),
      if (collapsedGenreGroups.isNotEmpty)
        'collapsed_genre_groups': List<List<String>>.unmodifiable(
          collapsedGenreGroups,
        ),
      if (unresolvedGenreConcepts.isNotEmpty)
        'unresolved_genres': List<String>.unmodifiable(unresolvedGenreConcepts),
      if (genreDegraded) 'genre_semantics_degraded': true,
      if (unresolvedSeedTitles.isNotEmpty)
        'unresolved_seeds': List<String>.unmodifiable(unresolvedSeedTitles),
      if (ambiguousCandidatesBySeed.isNotEmpty)
        'ambiguous_seeds': List<String>.unmodifiable(
          ambiguousCandidatesBySeed.keys,
        ),
    };

    if (seedsSkippedForUnsupportedGenres == resolvedSeeds.length) {
      return DiscoveryExecutionResult.unresolved(
        warnings: warnings,
        metadata: metadata,
      );
    }

    final attemptedSeeds =
        resolvedSeeds.length - seedsSkippedForUnsupportedGenres;
    if (itemsByKey.isEmpty &&
        attemptedSeeds > 0 &&
        seedEndpointFailures == attemptedSeeds) {
      return DiscoveryExecutionResult.failed(
        lastErrorCode ?? 'recommendations_failed',
        warnings: warnings,
        metadata: metadata,
      );
    }

    if (itemsByKey.isEmpty) {
      // D1.7a: Seed recommendations + /similar yielded zero items after
      // applying plan filters (e.g. cross-language/cross-country query like
      // "like Yolki, but Polish"). Delegate to verified TmdbDiscoverExecutor
      // ONLY when no network/rate-limit/ambiguous/unsupported-genre blockers
      // occurred and explicit filters or keyword_concepts exist.
      final hasBlocker =
          anyHitRateLimit ||
          seedNetworkFailures > 0 ||
          seedEndpointFailures > 0 ||
          allAmbiguousCandidates.isNotEmpty;
      if (!hasBlocker && canFallbackToDiscover) {
        return _executeDiscoverFallback(
          plan: plan,
          locale: locale,
          sessionExcludedIds: sessionExcludedIds,
          resolvedSeeds: resolvedSeeds,
          unresolvedSeedTitles: unresolvedSeedTitles,
          priorWarnings: warnings,
          priorSources: sourcesUsed.toList(growable: false),
          fallbackReason: 'seed_recommendations_filtered_empty',
          fallbackWarning:
              'seed_recommendations_filtered_empty_used_discover_fallback',
          forcePartialOnItems: unresolvedSeedTitles.isNotEmpty || genreDegraded,
          cancelToken: cancelToken,
        );
      }
      return DiscoveryExecutionResult.empty(
        warnings: warnings,
        metadata: metadata,
      );
    }

    // Rank: items corroborated by multiple seeds first, then TMDB popularity/score,
    // with deterministic TMDB ID tie-breaker.
    final keys = itemsByKey.keys.toList()
      ..sort((a, b) {
        final provCmp = provenanceByKey[b]!.length.compareTo(
          provenanceByKey[a]!.length,
        );
        if (provCmp != 0) return provCmp;
        final scoreCmp = scoreByKey[b]!.compareTo(scoreByKey[a]!);
        if (scoreCmp != 0) return scoreCmp;
        return a.tmdbId.compareTo(b.tmdbId);
      });

    final cappedKeys = keys.length > maxResults
        ? keys.sublist(0, maxResults)
        : keys;
    final items = [for (final k in cappedKeys) itemsByKey[k]!];
    final provenanceMap = <String, List<String>>{
      for (final k in cappedKeys)
        k.wireKey: List<String>.unmodifiable([
          for (final seedId in provenanceByKey[k]!) seedId.wireKey,
        ]),
    };
    final finalMetadata = <String, Object?>{
      ...metadata,
      'item_provenance': Map<String, List<String>>.unmodifiable(provenanceMap),
    };

    final isPartial =
        unresolvedSeedTitles.isNotEmpty ||
        ambiguousCandidatesBySeed.isNotEmpty ||
        seedNetworkFailures > 0 ||
        seedEndpointFailures > 0 ||
        genreDegraded;

    if (isPartial) {
      return DiscoveryExecutionResult.partial(
        items,
        candidates: allAmbiguousCandidates,
        warnings: warnings,
        metadata: finalMetadata,
      );
    }

    return DiscoveryExecutionResult.success(
      items,
      warnings: warnings,
      metadata: finalMetadata,
    );
  }

  Future<EntityResolution<_ResolvedSeed>> _resolveSeed({
    required SeedEntity seed,
    required String apiKey,
    required DiscoveryLocale locale,
    required CancelToken? cancelToken,
  }) async {
    final searchTargets = switch (seed.target) {
      MediaTarget.movie => const ['movie'],
      MediaTarget.tv => const ['tv'],
      MediaTarget.both => const ['movie', 'tv'],
    };

    final normTitle = _normalize(seed.title);
    final normOrig = seed.originalTitle != null
        ? _normalize(seed.originalTitle!)
        : null;

    final exactCandidates = <({EntityCandidate candidate, String mediaType})>[];
    final seen = <(String, int)>{};

    // C4.2-01: Search originalTitle first; if no exact match is found and
    // localized title differs, run one bounded fallback search by title.
    final queryAttempts = <String>[
      if (seed.originalTitle != null && seed.originalTitle!.trim().isNotEmpty)
        seed.originalTitle!.trim(),
      if (seed.title.trim().isNotEmpty &&
          seed.title.trim().toLowerCase() !=
              (seed.originalTitle ?? '').trim().toLowerCase())
        seed.title.trim(),
    ];

    for (var attempt = 0; attempt < queryAttempts.length; attempt++) {
      final searchQuery = queryAttempts[attempt];
      for (final mediaType in searchTargets) {
        final path = mediaType == 'movie' ? '/search/movie' : '/search/tv';
        final params = <String, dynamic>{
          'api_key': apiKey,
          'query': searchQuery,
          'language': locale.metadataLanguage,
          'include_adult': false,
          'page': 1,
        };
        if (seed.year != null) {
          params[mediaType == 'movie' ? 'year' : 'first_air_date_year'] =
              seed.year;
        }

        final resp = await _dio.get<Map<String, dynamic>>(
          path,
          queryParameters: params,
          cancelToken: cancelToken,
        );

        for (final raw in _extractList(resp.data?['results'])) {
          final id = raw['id'];
          if (id is! int || id <= 0) continue;
          if (!seen.add((mediaType, id))) continue;

          final rawName =
              ((mediaType == 'movie' ? raw['title'] : raw['name']) as String?)
                  ?.trim() ??
              '';
          final rawOrig =
              ((mediaType == 'movie'
                          ? raw['original_title']
                          : raw['original_name'])
                      as String?)
                  ?.trim() ??
              '';
          final rawDate =
              ((mediaType == 'movie'
                          ? raw['release_date']
                          : raw['first_air_date'])
                      as String?)
                  ?.trim() ??
              '';
          final year = rawDate.isEmpty
              ? null
              : DateTime.tryParse(rawDate)?.year;

          final normName = _normalize(rawName);
          final normCandOrig = _normalize(rawOrig);
          final titleMatches =
              normName == normTitle ||
              normCandOrig == normTitle ||
              (normOrig != null &&
                  (normName == normOrig || normCandOrig == normOrig));
          if (!titleMatches) continue;

          if (seed.year != null && year != seed.year) continue;

          final popularity = (raw['popularity'] as num?)?.toDouble();
          exactCandidates.add((
            mediaType: mediaType,
            candidate: EntityCandidate(
              id: id,
              entityType: mediaType,
              name: rawName.isNotEmpty ? rawName : rawOrig,
              originalName: rawOrig.isNotEmpty ? rawOrig : null,
              year: year,
              imageUrl: _posterUrl(raw['poster_path'] as String?),
              rankScore: popularity != null && popularity.isFinite
                  ? popularity
                  : null,
            ),
          ));
        }
      }
      if (exactCandidates.isNotEmpty) break;
    }

    if (exactCandidates.isEmpty) {
      return EntityResolution.unresolved();
    }
    if (exactCandidates.length == 1) {
      final only = exactCandidates.single;
      return EntityResolution.resolved(
        _ResolvedSeed(
          seed: seed,
          tmdbId: only.candidate.id,
          mediaType: only.mediaType,
        ),
      );
    }
    return EntityResolution.ambiguous([
      for (final c in exactCandidates) c.candidate,
    ]);
  }

  int _ingestCandidates({
    required List<Map<String, dynamic>> rawList,
    required _ResolvedSeed seed,
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    required Set<MediaIdentity> excludedIds,
    required GenreBatchResolution? movieGenreBatch,
    required GenreBatchResolution? tvGenreBatch,
    required Map<MediaIdentity, MultimediaItem> itemsByKey,
    required Map<MediaIdentity, double> scoreByKey,
    required Map<MediaIdentity, List<MediaIdentity>> provenanceByKey,
  }) {
    var accepted = 0;

    for (final raw in rawList) {
      final id = raw['id'];
      if (id is! int || id <= 0) continue;

      final mediaType =
          (raw['media_type'] as String?)?.trim().toLowerCase() ??
          seed.mediaType;
      if (mediaType != 'movie' && mediaType != 'tv') continue;
      if (plan.target == MediaTarget.movie && mediaType != 'movie') continue;
      if (plan.target == MediaTarget.tv && mediaType != 'tv') continue;

      final contentType = mediaType == 'tv'
          ? MultimediaContentType.series
          : MultimediaContentType.movie;
      final key = MediaIdentity(contentType: contentType, tmdbId: id);
      if (excludedIds.contains(key)) continue;

      if (!_passesPlanFilters(
        raw: raw,
        mediaType: mediaType,
        filters: plan.filters,
        locale: locale,
        genreBatch: mediaType == 'movie' ? movieGenreBatch : tvGenreBatch,
      )) {
        continue;
      }

      final prov = provenanceByKey.putIfAbsent(key, () => <MediaIdentity>[]);
      if (!prov.contains(seed.identity)) {
        prov.add(seed.identity);
      }

      if (!itemsByKey.containsKey(key)) {
        final normalized = <String, dynamic>{...raw, 'media_type': mediaType};
        final base = MultimediaItem.fromTmdbJson(normalized);
        final rawDate =
            ((mediaType == 'movie'
                        ? raw['release_date']
                        : raw['first_air_date'])
                    as String?)
                ?.trim() ??
            '';
        final parsedDate = rawDate.isEmpty ? null : DateTime.tryParse(rawDate);

        itemsByKey[key] = MultimediaItem(
          title: base.title,
          url: 'tmdb://$mediaType/$id',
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
        final vote = (raw['vote_average'] as num?)?.toDouble() ?? 0.0;
        scoreByKey[key] = (pop.isFinite ? pop : 0.0) + (vote * 5.0);
        accepted++;
      }
    }

    return accepted;
  }

  bool _passesPlanFilters({
    required Map<String, dynamic> raw,
    required String mediaType,
    required PlanFilters filters,
    required DiscoveryLocale locale,
    required GenreBatchResolution? genreBatch,
  }) {
    if (filters.genreConcepts.isNotEmpty) {
      if (genreBatch == null || genreBatch.ids.isEmpty) return false;
      if (filters.genreMode == FilterCombination.all &&
          genreBatch.unresolvedConcepts.isNotEmpty) {
        return false;
      }
      final rawGenreIds = raw['genre_ids'];
      final itemGenres = <int>{
        if (rawGenreIds is List)
          for (final g in rawGenreIds)
            if (g is int) g,
      };
      if (filters.genreMode == FilterCombination.all) {
        if (!genreBatch.ids.every(itemGenres.contains)) return false;
      } else {
        if (!genreBatch.ids.any(itemGenres.contains)) return false;
      }
    }

    final rawDate =
        ((mediaType == 'movie' ? raw['release_date'] : raw['first_air_date'])
                as String?)
            ?.trim() ??
        '';
    final year = rawDate.isEmpty ? null : DateTime.tryParse(rawDate)?.year;
    if (filters.yearFrom != null &&
        (year == null || year < filters.yearFrom!)) {
      return false;
    }
    if (filters.yearTo != null && (year == null || year > filters.yearTo!)) {
      return false;
    }

    if (filters.minimumRating != null) {
      final rating = (raw['vote_average'] as num?)?.toDouble();
      if (rating == null || rating < filters.minimumRating!) return false;
    }

    if (filters.minimumVoteCount != null) {
      final votes = (raw['vote_count'] as num?)?.toInt();
      if (votes == null || votes < filters.minimumVoteCount!) return false;
    }

    final origLang = filters.originalLanguage ?? locale.originalLanguage;
    if (origLang != null && origLang.isNotEmpty) {
      final itemLang = (raw['original_language'] as String?)
          ?.trim()
          .toLowerCase();
      if (itemLang != origLang.toLowerCase()) return false;
    }

    return true;
  }

  Future<DiscoveryExecutionResult<MultimediaItem>> _executeDiscoverFallback({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    required Set<MediaIdentity> sessionExcludedIds,
    required List<_ResolvedSeed> resolvedSeeds,
    required List<String> unresolvedSeedTitles,
    required List<String> priorWarnings,
    required List<String> priorSources,
    required String fallbackReason,
    required String fallbackWarning,
    required bool forcePartialOnItems,
    required CancelToken? cancelToken,
  }) async {
    final hasKeywords = plan.recommendation.keywordConcepts.isNotEmpty;
    final combinedExcluded = <MediaIdentity>{
      ...plan.excludedIds,
      for (final s in resolvedSeeds) s.identity,
    };
    final filterPlan = MediaSearchPlan(
      schemaVersion: plan.schemaVersion,
      intent: SearchIntent.filterSearch,
      target: plan.target,
      sessionOperation: plan.sessionOperation,
      filters: plan.filters,
      recommendation: hasKeywords
          ? PlanRecommendation(
              keywordConcepts: plan.recommendation.keywordConcepts,
            )
          : PlanRecommendation.empty,
      excludedIds: combinedExcluded.toList(growable: false),
    );

    final discoverResult = await _discoverFallback.execute(
      plan: filterPlan,
      locale: locale,
      sessionExcludedIds: sessionExcludedIds,
      cancelToken: cancelToken,
    );

    final mergedWarnings = <String>[
      ...priorWarnings,
      fallbackWarning,
      for (final w in discoverResult.warnings)
        if (!priorWarnings.contains(w)) w,
    ];
    final sources = <String>[...priorSources, 'discover_fallback'];
    final provenanceMap = <String, List<String>>{
      for (final item in discoverResult.items)
        if (MediaIdentity.tryFromItem(item) case final id?)
          id.wireKey: const ['discover_fallback'],
    };

    final mergedMetadata = <String, Object?>{
      ...discoverResult.metadata,
      if (resolvedSeeds.isNotEmpty)
        'seed_tmdb_ids': List<int>.unmodifiable([
          for (final s in resolvedSeeds) s.tmdbId,
        ]),
      if (unresolvedSeedTitles.isNotEmpty)
        'unresolved_seeds': List<String>.unmodifiable(unresolvedSeedTitles),
      'recommendation_sources': List<String>.unmodifiable(sources),
      'fallback_reason': fallbackReason,
      if (provenanceMap.isNotEmpty)
        'item_provenance': Map<String, List<String>>.unmodifiable(
          provenanceMap,
        ),
    };

    return switch (discoverResult.status) {
      DiscoveryExecutionStatus.success =>
        forcePartialOnItems
            ? DiscoveryExecutionResult.partial(
                discoverResult.items,
                warnings: mergedWarnings,
                isInferred: discoverResult.isInferred,
                metadata: mergedMetadata,
              )
            : DiscoveryExecutionResult.success(
                discoverResult.items,
                warnings: mergedWarnings,
                isInferred: discoverResult.isInferred,
                metadata: mergedMetadata,
              ),
      DiscoveryExecutionStatus.partial => DiscoveryExecutionResult.partial(
        discoverResult.items,
        warnings: mergedWarnings,
        isInferred: discoverResult.isInferred,
        metadata: mergedMetadata,
      ),
      DiscoveryExecutionStatus.empty => DiscoveryExecutionResult.empty(
        warnings: mergedWarnings,
        metadata: mergedMetadata,
      ),
      DiscoveryExecutionStatus.ambiguous => DiscoveryExecutionResult.ambiguous(
        discoverResult.candidates,
        warnings: mergedWarnings,
        metadata: mergedMetadata,
      ),
      DiscoveryExecutionStatus.unresolved =>
        DiscoveryExecutionResult.unresolved(
          warnings: mergedWarnings,
          metadata: mergedMetadata,
        ),
      DiscoveryExecutionStatus.failed => DiscoveryExecutionResult.failed(
        discoverResult.errorCode ?? 'discover_fallback_failed',
        warnings: mergedWarnings,
        metadata: mergedMetadata,
      ),
    };
  }

  static DiscoveryExecutionResult<MultimediaItem> _withSourceMetadata(
    DiscoveryExecutionResult<MultimediaItem> base,
    List<String> sources,
  ) {
    final merged = <String, Object?>{
      ...base.metadata,
      'recommendation_sources': List<String>.unmodifiable(sources),
    };
    return switch (base.status) {
      DiscoveryExecutionStatus.success => DiscoveryExecutionResult.success(
        base.items,
        warnings: base.warnings,
        isInferred: base.isInferred,
        metadata: merged,
      ),
      DiscoveryExecutionStatus.partial => DiscoveryExecutionResult.partial(
        base.items,
        warnings: base.warnings,
        isInferred: base.isInferred,
        metadata: merged,
      ),
      DiscoveryExecutionStatus.empty => DiscoveryExecutionResult.empty(
        warnings: base.warnings,
        metadata: merged,
      ),
      DiscoveryExecutionStatus.ambiguous => DiscoveryExecutionResult.ambiguous(
        base.candidates,
        warnings: base.warnings,
        metadata: merged,
      ),
      DiscoveryExecutionStatus.unresolved =>
        DiscoveryExecutionResult.unresolved(
          warnings: base.warnings,
          metadata: merged,
        ),
      DiscoveryExecutionStatus.failed => DiscoveryExecutionResult.failed(
        base.errorCode ?? 'discover_failed',
        warnings: base.warnings,
        metadata: merged,
      ),
    };
  }

  static String _normalize(String raw) => raw
      .toLowerCase()
      .replaceAll(_punctuationRegex, ' ')
      .replaceAll(_whitespaceRegex, ' ')
      .trim();

  static List<Map<String, dynamic>> _extractList(Object? raw) {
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
