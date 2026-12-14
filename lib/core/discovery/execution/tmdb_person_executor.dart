import 'package:dio/dio.dart';

import '../../config/tmdb_config.dart';
import '../../domain/entity/multimedia_item.dart';
import '../domain/discovery_enums.dart';
import '../domain/discovery_locale.dart';
import 'execution_contracts.dart';

/// Resolves a person name and credit role into real TMDB filmography items.
///
/// Independent of Gemini, HDRezka, and UI layers — operates strictly against
/// TMDB `/search/person` and `/person/{id}/combined_credits`.
abstract interface class TmdbPersonExecutor {
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String personName,
    required PersonRole role,
    required MediaTarget target,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  });
}

/// Default HTTP implementation of [TmdbPersonExecutor] backed by TMDB v3.
class TmdbHttpPersonExecutor implements TmdbPersonExecutor {
  TmdbHttpPersonExecutor({
    required Dio dio,
    String Function()? apiKeyProvider,
    this.maxResults = 40,
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey) {
    if (maxResults < 1) {
      throw ArgumentError.value(maxResults, 'maxResults', 'must be >= 1');
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;

  /// Hard upper bound on normalized filmography items returned to callers.
  final int maxResults;

  static const String creatorRoleUnsupportedWarning =
      'creator_role_not_supported_by_combined_credits';

  /// Minimum TMDB popularity required for a leading exact-match person to
  /// disambiguate obscure namesakes (C7.5).
  static const double minDominantPopularity = 2.0;

  /// Minimum popularity ratio (P1 / P2) required over the runner-up exact match
  /// to auto-resolve a famous person over obscure namesakes (C7.5).
  static const double minDominanceRatio = 5.0;

  static final RegExp _punctuationRegex = RegExp(
    r'[^\p{L}\p{N}\s]+',
    unicode: true,
  );
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String personName,
    required PersonRole role,
    required MediaTarget target,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  }) async {
    final query = personName.trim();
    if (query.isEmpty) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const ['empty_person_name'],
      );
    }

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return DiscoveryExecutionResult.failed('tmdb_api_key_missing');
    }

    try {
      // Step 1: Search person candidates (single call).
      final searchResp = await _dio.get<Map<String, dynamic>>(
        '/search/person',
        queryParameters: {
          'api_key': apiKey,
          'query': query,
          'language': locale.metadataLanguage,
          'include_adult': false,
          'page': 1,
        },
        cancelToken: cancelToken,
      );

      final rawPersons = _extractList(searchResp.data?['results']);
      final outcome = _resolvePersonCandidates(query, rawPersons, role: role);
      final resolution = outcome.resolution;
      final resultMetadata = <String, Object?>{
        'person_resolution': outcome.metadata,
      };

      if (resolution.isAmbiguous) {
        return DiscoveryExecutionResult.ambiguous(
          resolution.candidates,
          metadata: resultMetadata,
        );
      }
      if (resolution.isUnresolved) {
        return DiscoveryExecutionResult.unresolved(metadata: resultMetadata);
      }

      // Step 2: Fetch combined credits (single endpoint covers movie, tv, both).
      final personId = resolution.resolved!.id;
      final creditsResp = await _dio.get<Map<String, dynamic>>(
        '/person/$personId/combined_credits',
        queryParameters: {
          'api_key': apiKey,
          'language': locale.metadataLanguage,
        },
        cancelToken: cancelToken,
      );

      final cast = _extractList(creditsResp.data?['cast']);
      final crew = _extractList(creditsResp.data?['crew']);

      final warnings = <String>[];
      final selectedRecords = _selectRoleCredits(
        role: role,
        cast: cast,
        crew: crew,
        warnings: warnings,
      );

      final items = _filterDeduplicateAndSort(
        records: selectedRecords,
        target: target,
      );

      if (items.isEmpty) {
        return DiscoveryExecutionResult.empty(
          warnings: warnings,
          metadata: resultMetadata,
        );
      }

      if (role == PersonRole.creator) {
        return DiscoveryExecutionResult.partial(
          items,
          warnings: warnings,
          metadata: resultMetadata,
        );
      }

      return DiscoveryExecutionResult.success(
        items,
        warnings: warnings,
        metadata: resultMetadata,
      );
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      return _mapDioFailure(e);
    } catch (_) {
      return DiscoveryExecutionResult.failed('unexpected_error');
    }
  }

  /// Resolves `/search/person` candidates strictly without blind single-result
  /// acceptance.
  ///
  /// - Exact normalized match on `name` or `original_name`:
  ///   - Exactly 1 match → `resolved`.
  ///   - ≥2 matches (e.g. multiple people sharing the same name) → `ambiguous`.
  /// - Zero exact matches:
  ///   - ≥2 token-relevant candidates (e.g. partial name `"Chris"`) →
  ///     `ambiguous`.
  ///   - Otherwise (including a single irrelevant result) → `unresolved`.
  ({
    EntityResolution<EntityCandidate> resolution,
    Map<String, Object?> metadata,
  })
  _resolvePersonCandidates(
    String query,
    List<Map<String, dynamic>> rawPersons, {
    required PersonRole role,
  }) {
    final candidates = <EntityCandidate>[];
    final seenIds = <int>{};

    for (final raw in rawPersons) {
      final id = raw['id'];
      final name = (raw['name'] as String?)?.trim() ?? '';
      if (id is! int || id <= 0 || name.isEmpty || !seenIds.add(id)) continue;

      final origName = (raw['original_name'] as String?)?.trim();
      final rawDept = (raw['known_for_department'] as String?)?.trim();
      final popularity = (raw['popularity'] as num?)?.toDouble();
      final validScore = popularity != null && popularity.isFinite
          ? popularity
          : null;

      candidates.add(
        EntityCandidate(
          id: id,
          entityType: 'person',
          name: name,
          originalName: origName != null && origName.isNotEmpty
              ? origName
              : null,
          imageUrl: _profileUrl(raw['profile_path'] as String?),
          department: rawDept != null && rawDept.isNotEmpty ? rawDept : null,
          rankScore: validScore,
        ),
      );
    }

    Map<String, Object?> buildMeta({
      required String method,
      required int exactCount,
      int? departmentCount,
      int? selectedPersonId,
      double? topPopularity,
      double? secondPopularity,
      double? dominanceRatio,
    }) => Map<String, Object?>.unmodifiable({
      'method': method,
      'query': query,
      'role': role.name,
      'exact_candidate_count': exactCount,
      'department_candidate_count': ?departmentCount,
      'selected_person_id': ?selectedPersonId,
      'top_popularity': ?topPopularity,
      'second_popularity': ?secondPopularity,
      'dominance_ratio': ?dominanceRatio,
    });

    if (candidates.isEmpty) {
      return (
        resolution: EntityResolution.unresolved(),
        metadata: buildMeta(method: 'unresolved', exactCount: 0),
      );
    }

    // Stage 1: Exact name matching (name / original_name after normalization).
    final normQuery = _normalizeName(query);
    final exactMatches = <EntityCandidate>[
      for (final c in candidates)
        if (_normalizeName(c.name) == normQuery ||
            (c.originalName != null &&
                _normalizeName(c.originalName!) == normQuery))
          c,
    ];

    if (exactMatches.length == 1) {
      final winner = exactMatches.single;
      return (
        resolution: EntityResolution.resolved(winner),
        metadata: buildMeta(
          method: 'exact_single',
          exactCount: 1,
          selectedPersonId: winner.id,
          topPopularity: winner.rankScore,
        ),
      );
    }

    if (exactMatches.length >= 2) {
      // Stage 2: Role / department tie-breaking (strictly for actor/director/writer).
      var pool = exactMatches;
      var narrowedByDepartment = false;
      int? deptMatchCount;

      final expectedDepartment = _expectedDepartmentForRole(role);
      if (expectedDepartment != null) {
        final roleMatches = [
          for (final c in exactMatches)
            if (c.department?.toLowerCase() == expectedDepartment) c,
        ];
        deptMatchCount = roleMatches.length;
        if (roleMatches.length == 1) {
          final winner = roleMatches.single;
          return (
            resolution: EntityResolution.resolved(winner),
            metadata: buildMeta(
              method: 'department_unique',
              exactCount: exactMatches.length,
              departmentCount: 1,
              selectedPersonId: winner.id,
              topPopularity: winner.rankScore,
            ),
          );
        }
        if (roleMatches.isNotEmpty &&
            roleMatches.length < exactMatches.length) {
          pool = roleMatches;
          narrowedByDepartment = true;
        }
      }

      // Stage 3: Conservative popularity dominance across exact-match pool.
      final dominance = _tryPopularityDominance(pool);
      if (dominance.winner != null) {
        return (
          resolution: EntityResolution.resolved(dominance.winner!),
          metadata: buildMeta(
            method: narrowedByDepartment
                ? 'department_and_popularity_dominance'
                : 'popularity_dominance',
            exactCount: exactMatches.length,
            departmentCount: deptMatchCount,
            selectedPersonId: dominance.winner!.id,
            topPopularity: dominance.topPopularity,
            secondPopularity: dominance.secondPopularity,
            dominanceRatio: dominance.ratio,
          ),
        );
      }

      return (
        resolution: EntityResolution.ambiguous(pool),
        metadata: buildMeta(
          method: 'ambiguous',
          exactCount: exactMatches.length,
          departmentCount: deptMatchCount,
          topPopularity: dominance.topPopularity,
          secondPopularity: dominance.secondPopularity,
          dominanceRatio: dominance.ratio,
        ),
      );
    }

    // Zero exact matches: never auto-resolve a single candidate or apply
    // popularity dominance to non-exact matches.
    if (candidates.length == 1) {
      return (
        resolution: EntityResolution.unresolved(),
        metadata: buildMeta(method: 'unresolved', exactCount: 0),
      );
    }

    final queryTokens = normQuery.split(' ').where((t) => t.isNotEmpty).toSet();
    final relevant = <EntityCandidate>[
      for (final c in candidates)
        if (_sharesAllQueryTokens(c, queryTokens)) c,
    ];
    if (relevant.length >= 2) {
      return (
        resolution: EntityResolution.ambiguous(relevant),
        metadata: buildMeta(method: 'ambiguous', exactCount: 0),
      );
    }

    return (
      resolution: EntityResolution.unresolved(),
      metadata: buildMeta(method: 'unresolved', exactCount: 0),
    );
  }

  static String? _expectedDepartmentForRole(PersonRole role) {
    return switch (role) {
      PersonRole.actor => 'acting',
      PersonRole.director => 'directing',
      PersonRole.writer => 'writing',
      PersonRole.creator || PersonRole.any => null,
    };
  }

  static ({
    EntityCandidate? winner,
    double? topPopularity,
    double? secondPopularity,
    double? ratio,
  })
  _tryPopularityDominance(List<EntityCandidate> pool) {
    if (pool.length < 2) {
      return (
        winner: null,
        topPopularity: null,
        secondPopularity: null,
        ratio: null,
      );
    }

    // All compared scores must be finite and non-negative; reject dominance if
    // any candidate carries a negative/corrupt popularity value.
    for (final c in pool) {
      final score = c.rankScore;
      if (score != null && (!score.isFinite || score < 0.0)) {
        return (
          winner: null,
          topPopularity: null,
          secondPopularity: null,
          ratio: null,
        );
      }
    }

    final sorted = List<EntityCandidate>.from(pool)
      ..sort((a, b) {
        final sa = a.rankScore ?? 0.0;
        final sb = b.rankScore ?? 0.0;
        return sb.compareTo(sa);
      });

    final top = sorted[0];
    final second = sorted[1];
    final p1 = top.rankScore;
    final p2 = second.rankScore ?? 0.0;

    if (p1 == null || p1 < minDominantPopularity) {
      return (
        winner: null,
        topPopularity: p1,
        secondPopularity: second.rankScore,
        ratio: (p1 != null && p2 > 0.0) ? p1 / p2 : null,
      );
    }

    if (p2 <= 0.0) {
      return (
        winner: top,
        topPopularity: p1,
        secondPopularity: second.rankScore,
        ratio: null,
      );
    }

    final ratio = p1 / p2;
    if (ratio >= minDominanceRatio) {
      return (
        winner: top,
        topPopularity: p1,
        secondPopularity: p2,
        ratio: ratio,
      );
    }

    return (
      winner: null,
      topPopularity: p1,
      secondPopularity: p2,
      ratio: ratio,
    );
  }

  List<Map<String, dynamic>> _selectRoleCredits({
    required PersonRole role,
    required List<Map<String, dynamic>> cast,
    required List<Map<String, dynamic>> crew,
    required List<String> warnings,
  }) {
    switch (role) {
      case PersonRole.actor:
        return cast;
      case PersonRole.director:
        return [
          for (final c in crew)
            if ((c['job'] as String?)?.trim().toLowerCase() == 'director') c,
        ];
      case PersonRole.writer:
        return [
          for (final c in crew)
            if ((c['department'] as String?)?.trim().toLowerCase() == 'writing')
              c,
        ];
      case PersonRole.creator:
        // TMDB combined_credits does not reliably expose TV `created_by`
        // metadata. Never equate `creator` to `Director` or full `crew`;
        // emit an explicit warning and only include explicit Creator credits.
        warnings.add(creatorRoleUnsupportedWarning);
        return [
          for (final c in crew)
            if ((c['job'] as String?)?.trim().toLowerCase() == 'creator' ||
                (c['department'] as String?)?.trim().toLowerCase() == 'creator')
              c,
        ];
      case PersonRole.any:
        return [...cast, ...crew];
    }
  }

  List<MultimediaItem> _filterDeduplicateAndSort({
    required List<Map<String, dynamic>> records,
    required MediaTarget target,
  }) {
    final entries =
        <
          ({
            MultimediaItem item,
            double popularity,
            int voteCount,
            double voteAverage,
          })
        >[];
    final seenKeys = <(MultimediaContentType, int)>{};

    for (final raw in records) {
      final id = raw['id'];
      if (id is! int || id <= 0) continue;

      final mediaType = (raw['media_type'] as String?)?.trim().toLowerCase();
      if (mediaType != 'movie' && mediaType != 'tv') continue;

      if (target == MediaTarget.movie && mediaType != 'movie') continue;
      if (target == MediaTarget.tv && mediaType != 'tv') continue;

      final contentType = mediaType == 'tv'
          ? MultimediaContentType.series
          : MultimediaContentType.movie;

      final dedupeKey = (contentType, id);
      if (!seenKeys.add(dedupeKey)) continue;

      final base = MultimediaItem.fromTmdbJson(raw);
      final rawDate =
          ((mediaType == 'tv' ? raw['first_air_date'] : raw['release_date'])
                  as String?)
              ?.trim() ??
          '';
      final parsedDate = rawDate.isEmpty ? null : DateTime.tryParse(rawDate);

      final item = MultimediaItem(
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

      final popularity = (raw['popularity'] as num?)?.toDouble() ?? 0.0;
      final voteCount = (raw['vote_count'] as num?)?.toInt() ?? 0;
      final voteAverage = (raw['vote_average'] as num?)?.toDouble() ?? 0.0;

      entries.add((
        item: item,
        popularity: popularity.isFinite ? popularity : 0.0,
        voteCount: voteCount,
        voteAverage: voteAverage.isFinite ? voteAverage : 0.0,
      ));
    }

    entries.sort((a, b) {
      final popCmp = b.popularity.compareTo(a.popularity);
      if (popCmp != 0) return popCmp;
      final voteCmp = b.voteCount.compareTo(a.voteCount);
      if (voteCmp != 0) return voteCmp;
      final avgCmp = b.voteAverage.compareTo(a.voteAverage);
      if (avgCmp != 0) return avgCmp;
      return (a.item.tmdbId ?? 0).compareTo(b.item.tmdbId ?? 0);
    });

    final capped = entries.length > maxResults
        ? entries.sublist(0, maxResults)
        : entries;

    return List.unmodifiable([for (final e in capped) e.item]);
  }

  static bool _sharesAllQueryTokens(
    EntityCandidate candidate,
    Set<String> queryTokens,
  ) {
    if (queryTokens.isEmpty) return false;
    final nameTokens = _normalizeName(candidate.name).split(' ').toSet();
    if (queryTokens.every(nameTokens.contains)) return true;
    if (candidate.originalName != null) {
      final origTokens = _normalizeName(candidate.originalName!)
          .split(' ')
          .toSet();
      if (queryTokens.every(origTokens.contains)) return true;
    }
    return false;
  }

  static String _normalizeName(String raw) => raw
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

  static String? _profileUrl(String? path) {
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
