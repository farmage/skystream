import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_discover_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_franchise_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_person_executor.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';

class _FakeDiscoverAdapter implements HttpClientAdapter {
  _FakeDiscoverAdapter(this.handler);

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

ResponseBody _json(Map<String, dynamic> data, {int statusCode = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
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

  group('Constructor bounds hardening (C3.3-01)', () {
    test('rejects non-positive bounds on Franchise, Person, and Discover executors', () {
      expect(
        () => TmdbHttpFranchiseExecutor(dio: Dio(), maxFallbackMovieDetails: 0),
        throwsArgumentError,
      );
      expect(
        () => TmdbHttpFranchiseExecutor(dio: Dio(), maxInferredItems: -1),
        throwsArgumentError,
      );
      expect(
        () => TmdbHttpPersonExecutor(dio: Dio(), maxResults: 0),
        throwsArgumentError,
      );
      expect(
        () => TmdbHttpDiscoverExecutor(dio: Dio(), maxResults: -5),
        throwsArgumentError,
      );
    });
  });

  group('TmdbHttpDiscoverExecutor query construction & semantics', () {
    test('serializes Movie Discover params: AND/OR genres, primary_release_date, rating without hidden vote_count, explicit original_language & region', () async {
      final capturedParams = <Map<String, dynamic>>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter((options) {
          expect(options.path, '/discover/movie');
          capturedParams.add(
            Map<String, dynamic>.from(options.queryParameters),
          );
          return _json({
            'results': [
              {
                'id': 693134,
                'title': 'Dune: Parte Dos',
                'release_date': '2024-02-27',
                'vote_average': 8.2,
                'popularity': 150.0,
              },
              {
                // Excluded via sessionExcludedIds
                'id': 438631,
                'title': 'Dune',
                'release_date': '2021-09-15',
                'vote_average': 7.8,
                'popularity': 120.0,
              },
            ],
          });
        });

      final exec = TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );

      // 1. genreMode = all (comma AND), no minimumVoteCount -> vote_count.gte omitted
      const planAll = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
        filters: PlanFilters(
          genreConcepts: ['science_fiction', 'adventure'],
          genreMode: FilterCombination.all,
          yearFrom: 2024,
          yearTo: 2024,
          minimumRating: 7.5,
          originalLanguage: 'ko',
          region: 'ES',
          sortPreference: 'vote_average.desc',
        ),
        excludedIds: [
          MediaIdentity(contentType: MultimediaContentType.movie, tmdbId: 999),
        ],
      );

      final resAll = await exec.execute(
        plan: planAll,
        locale: esLocale,
        sessionExcludedIds: {
          const MediaIdentity(
            contentType: MultimediaContentType.movie,
            tmdbId: 438631,
          ),
        },
      );

      expect(resAll.status, DiscoveryExecutionStatus.success);
      expect(resAll.items.map((i) => i.tmdbId).toList(), [693134]);
      expect(resAll.metadata['movie_pages'], 1);
      expect(resAll.metadata['tv_pages'], 0);

      final p0 = capturedParams[0];
      expect(p0['language'], 'es-ES');
      expect(p0['with_genres'], '878,12');
      expect(p0['primary_release_date.gte'], '2024-01-01');
      expect(p0['primary_release_date.lte'], '2024-12-31');
      expect(p0['vote_average.gte'], 7.5);
      expect(p0.containsKey('vote_count.gte'), isFalse);
      expect(p0['with_original_language'], 'ko');
      expect(p0['region'], 'ES');
      expect(p0['sort_by'], 'vote_average.desc');

      // 2. genreMode = any (pipe OR) + explicit vote_count + no originalLanguage (never inferred from queryLanguage!)
      const planAny = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
        filters: PlanFilters(
          genreConcepts: ['science_fiction', 'comedy'],
          genreMode: FilterCombination.any,
          minimumVoteCount: 200,
        ),
      );
      await exec.execute(plan: planAny, locale: esLocale);
      final p1 = capturedParams[1];
      expect(p1['with_genres'], '878|35');
      expect(p1['vote_count.gte'], 200);
      expect(p1.containsKey('with_original_language'), isFalse);
      expect(p1.containsKey('region'), isFalse);
    });

    test('uses first_air_date for TV and reports collapsed genre concepts in warnings and metadata (C2-01)', () async {
      Map<String, dynamic>? tvParams;
      final dio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter((options) {
          expect(options.path, '/discover/tv');
          tvParams = Map<String, dynamic>.from(options.queryParameters);
          return _json({
            'results': [
              {
                'id': 94997,
                'name': 'House of the Dragon',
                'first_air_date': '2022-08-21',
                'vote_average': 8.4,
                'popularity': 200.0,
              },
            ],
          });
        });

      const tvPlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.tv,
        filters: PlanFilters(
          genreConcepts: ['science_fiction', 'fantasy'],
          genreMode: FilterCombination.all,
          yearFrom: 2020,
          yearTo: 2024,
          sortPreference: 'first_air_date.desc',
        ),
      );

      final res = await TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      ).execute(plan: tvPlan, locale: esLocale);

      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(
        res.warnings,
        contains(TmdbHttpDiscoverExecutor.collapsedGenreWarning),
      );
      expect(res.metadata['collapsed_genre_groups'], [
        ['science_fiction', 'fantasy'],
      ]);
      expect(res.metadata['genre_semantics_degraded'], isTrue);
      expect(tvParams!['with_genres'], '10765');
      expect(tvParams!['first_air_date.gte'], '2020-01-01');
      expect(tvParams!['first_air_date.lte'], '2024-12-31');
      expect(tvParams!.containsKey('primary_release_date.gte'), isFalse);
      expect(tvParams!['sort_by'], 'first_air_date.desc');
      expect(res.items.single.contentType, MultimediaContentType.series);
      expect(res.items.single.url, 'tmdb://tv/94997');
    });

    test('never silently drops unsupported genre on TV: returns unresolved for TV-only and partial for MediaTarget.both', () async {
      final calledPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter((options) {
          calledPaths.add(options.path);
          return _json({
            'results': [
              {
                'id': 694,
                'title': 'The Shining',
                'release_date': '1980-05-23',
                'popularity': 90.0,
              },
            ],
          });
        });

      final exec = TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      );

      // horror is Movie-only -> TV target must NOT query /discover/tv unfiltered!
      const tvHorror = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.tv,
        filters: PlanFilters(genreConcepts: ['horror']),
      );
      final tvRes = await exec.execute(plan: tvHorror, locale: esLocale);
      expect(tvRes.status, DiscoveryExecutionStatus.unresolved);
      expect(calledPaths, isEmpty);
      expect(tvRes.warnings, contains('unsupported_genres_for_tv:horror'));
      expect(tvRes.metadata['unresolved_genres'], ['horror']);

      // MediaTarget.both with horror -> queries Movie only, skips TV with warning -> partial
      const bothHorror = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.both,
        filters: PlanFilters(genreConcepts: ['horror']),
      );
      final bothRes = await exec.execute(plan: bothHorror, locale: esLocale);
      expect(bothRes.status, DiscoveryExecutionStatus.partial);
      expect(calledPaths, ['/discover/movie']);
      expect(bothRes.items.single.tmdbId, 694);
      expect(bothRes.warnings, contains('unsupported_genres_for_tv:horror'));
    });

    test('never weakens AND when partially unsupported (C4.1-01) and rejects non-filterSearch intents (C4.1-02)', () async {
      final calledPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter((options) {
          calledPaths.add(options.path);
          return _json({
            'results': [
              {
                'id': 888,
                'title': 'Shaun of the Dead',
                'release_date': '2004-04-09',
                'popularity': 85.0,
              },
            ],
          });
        });

      final exec = TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      );

      // horror AND comedy on TV -> horror unsupported -> must NOT send with_genres=35!
      const tvAndPlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.tv,
        filters: PlanFilters(
          genreConcepts: ['horror', 'comedy'],
          genreMode: FilterCombination.all,
        ),
      );
      final tvAndRes = await exec.execute(plan: tvAndPlan, locale: esLocale);
      expect(tvAndRes.status, DiscoveryExecutionStatus.unresolved);
      expect(calledPaths, isEmpty);
      expect(tvAndRes.metadata['genre_semantics_degraded'], isTrue);

      // horror AND comedy on BOTH -> queries Movie (27,35) only, skips TV -> partial
      const bothAndPlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.both,
        filters: PlanFilters(
          genreConcepts: ['horror', 'comedy'],
          genreMode: FilterCombination.all,
        ),
      );
      final bothAndRes = await exec.execute(
        plan: bothAndPlan,
        locale: esLocale,
      );
      expect(bothAndRes.status, DiscoveryExecutionStatus.partial);
      expect(calledPaths, ['/discover/movie']);
      expect(bothAndRes.items.single.tmdbId, 888);

      // horror OR comedy on TV -> ANY mode may query comedy (35) and return partial
      calledPaths.clear();
      const tvOrPlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.tv,
        filters: PlanFilters(
          genreConcepts: ['horror', 'comedy'],
          genreMode: FilterCombination.any,
        ),
      );
      final tvOrRes = await exec.execute(plan: tvOrPlan, locale: esLocale);
      expect(tvOrRes.status, DiscoveryExecutionStatus.partial);
      expect(calledPaths, ['/discover/tv']);
      expect(tvOrRes.warnings, contains('unresolved_genres_for_tv:horror'));

      // Collapsed genres in ANY mode -> normal success with diagnostic metadata (C4.1-03)
      calledPaths.clear();
      const tvAnyCollapsed = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.tv,
        filters: PlanFilters(
          genreConcepts: ['science_fiction', 'fantasy'],
          genreMode: FilterCombination.any,
        ),
      );
      final anyCollapsedRes = await exec.execute(
        plan: tvAnyCollapsed,
        locale: esLocale,
      );
      expect(anyCollapsedRes.status, DiscoveryExecutionStatus.success);
      expect(
        anyCollapsedRes.metadata.containsKey('genre_semantics_degraded'),
        isFalse,
      );
      expect(anyCollapsedRes.metadata['collapsed_genre_groups'], [
        ['science_fiction', 'fantasy'],
      ]);

      // C4.1-02: Non-filterSearch intents must be rejected without hitting TMDB
      calledPaths.clear();
      const personPlan = MediaSearchPlan(
        intent: SearchIntent.personSearch,
        target: MediaTarget.movie,
        entity: PlanEntity(personName: 'Tom Hardy'),
      );
      final rejected = await exec.execute(plan: personPlan, locale: esLocale);
      expect(rejected.status, DiscoveryExecutionStatus.failed);
      expect(rejected.errorCode, 'unsupported_discovery_intent');
      expect(calledPaths, isEmpty);
    });

    test('enforces sort allowlist, merges MediaTarget.both keeping same numeric movie/tv IDs separate, handles HTTP 429 and CancelToken', () async {
      final capturedSorts = <String, String>{};
      final dio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter((options) {
          capturedSorts[options.path] =
              options.queryParameters['sort_by'] as String;
          if (options.path == '/discover/movie') {
            return _json({
              'results': [
                {
                  'id': 500,
                  'title': 'Movie 500',
                  'release_date': '2023-01-01',
                  'popularity': 70.0,
                },
              ],
            });
          }
          return _json({
            'results': [
              {
                // Same numeric ID 500 in TV -> must remain distinct from movie 500
                'id': 500,
                'name': 'Series 500',
                'first_air_date': '2023-05-01',
                'popularity': 95.0,
              },
            ],
          });
        });

      const badSortBoth = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.both,
        filters: PlanFilters(
          genreConcepts: ['comedy'],
          sortPreference: 'revenue.desc;DROP TABLE',
        ),
      );
      final res = await TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      ).execute(plan: badSortBoth, locale: esLocale);

      expect(res.status, DiscoveryExecutionStatus.success);
      expect(capturedSorts['/discover/movie'], 'popularity.desc');
      expect(capturedSorts['/discover/tv'], 'popularity.desc');
      expect(
        res.warnings,
        contains('unsupported_sort_preference:revenue.desc;drop table'),
      );
      expect(res.items.length, 2);
      expect(res.items[0].contentType, MultimediaContentType.series);
      expect(res.items[1].contentType, MultimediaContentType.movie);

      final typedExclRes =
          await TmdbHttpDiscoverExecutor(
            dio: dio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.both,
              filters: PlanFilters(genreConcepts: ['comedy']),
            ),
            locale: esLocale,
            sessionExcludedIds: {
              const MediaIdentity(
                contentType: MultimediaContentType.movie,
                tmdbId: 500,
              ),
            },
          );
      expect(typedExclRes.items.length, 1);
      expect(
        typedExclRes.items.single.contentType,
        MultimediaContentType.series,
      );
      expect(typedExclRes.items.single.tmdbId, 500);

      // HTTP 429 rate limit -> failed('http_429')
      final rateLimitedDio = Dio()
        ..httpClientAdapter = _FakeDiscoverAdapter(
          (_) => _json({'status_message': 'rate limited'}, statusCode: 429),
        );
      final rateRes =
          await TmdbHttpDiscoverExecutor(
            dio: rateLimitedDio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.movie,
              filters: PlanFilters(yearFrom: 2024),
            ),
            locale: esLocale,
          );
      expect(rateRes.status, DiscoveryExecutionStatus.failed);
      expect(rateRes.errorCode, 'http_429');

      // Clarification-gated plan -> failed('plan_requires_clarification') without HTTP call
      final clarRes =
          await TmdbHttpDiscoverExecutor(
            dio: rateLimitedDio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.movie,
              needsClarification: true,
              clarificationReason: 'Ambiguous genre',
            ),
            locale: esLocale,
          );
      expect(clarRes.status, DiscoveryExecutionStatus.failed);
      expect(clarRes.errorCode, 'plan_requires_clarification');

      // CancelToken -> propagates DioException cancel
      final token = CancelToken()..cancel('user changed query');
      await expectLater(
        () => TmdbHttpDiscoverExecutor(dio: dio, apiKeyProvider: () => 'k')
            .execute(
              plan: const MediaSearchPlan(
                intent: SearchIntent.filterSearch,
                target: MediaTarget.movie,
                filters: PlanFilters(yearFrom: 2024),
              ),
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
