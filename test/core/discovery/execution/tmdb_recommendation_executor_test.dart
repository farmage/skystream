import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_recommendation_executor.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';

class _FakeRecAdapter implements HttpClientAdapter {
  _FakeRecAdapter(this.handler);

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
  const locale = DiscoveryLocale(
    uiLocale: 'en-US',
    queryLanguage: 'fr',
    metadataLanguage: 'fr-FR',
  );

  group('TmdbHttpRecommendationExecutor', () {
    test('resolves seed strictly, queries /recommendations then /similar when insufficient, filters, excludes shown, and records provenance', () async {
      final calledPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeRecAdapter((options) {
          calledPaths.add(options.path);
          if (options.path == '/search/movie') {
            return _json({
              'results': [
                {
                  'id': 157336,
                  'title': 'Interstellar',
                  'original_title': 'Interstellar',
                  'release_date': '2014-11-05',
                  'popularity': 100.0,
                },
              ],
            });
          }
          if (options.path == '/movie/157336/recommendations') {
            return _json({
              'results': [
                {
                  'id': 286217,
                  'media_type': 'movie',
                  'title': 'Seul sur Mars',
                  'release_date': '2015-09-30',
                  'genre_ids': [878, 12],
                  'vote_average': 7.7,
                  'vote_count': 19000,
                  'popularity': 80.0,
                },
                {
                  // Already shown in session -> must be excluded
                  'id': 329865,
                  'media_type': 'movie',
                  'title': 'Premier Contact',
                  'release_date': '2016-11-10',
                  'genre_ids': [878],
                  'vote_average': 7.6,
                  'vote_count': 17000,
                  'popularity': 90.0,
                },
                {
                  // Below minimumRating 7.5 -> must be filtered out
                  'id': 99911,
                  'media_type': 'movie',
                  'title': 'Low Rated Space',
                  'release_date': '2019-01-01',
                  'genre_ids': [878],
                  'vote_average': 5.2,
                  'vote_count': 500,
                  'popularity': 70.0,
                },
              ],
            });
          }
          if (options.path == '/movie/157336/similar') {
            return _json({
              'results': [
                {
                  'id': 49047,
                  'media_type': 'movie',
                  'title': 'Gravity',
                  'release_date': '2013-10-03',
                  'genre_ids': [878, 53],
                  'vote_average': 7.6,
                  'vote_count': 15000,
                  'popularity': 75.0,
                },
              ],
            });
          }
          return _json({}, statusCode: 404);
        });

      const plan = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.movie,
        filters: PlanFilters(
          genreConcepts: ['science_fiction'],
          minimumRating: 7.5,
        ),
        recommendation: PlanRecommendation(
          seedEntities: [
            SeedEntity(
              title: 'Interstellar',
              year: 2014,
              target: MediaTarget.movie,
            ),
          ],
        ),
      );

      final result =
          await TmdbHttpRecommendationExecutor(
            dio: dio,
            apiKeyProvider: () => 'k',
            minResultsPerSeed: 3,
          ).execute(
            plan: plan,
            locale: locale,
            sessionExcludedIds: {
              const MediaIdentity(
                contentType: MultimediaContentType.movie,
                tmdbId: 329865,
              ),
            },
          );

      expect(result.status, DiscoveryExecutionStatus.success);
      expect(calledPaths, [
        '/search/movie',
        '/movie/157336/recommendations',
        '/movie/157336/similar',
      ]);
      expect(result.items.map((i) => i.tmdbId).toList(), [286217, 49047]);
      expect(result.metadata['seed_tmdb_ids'], [157336]);
      expect(result.metadata['recommendation_sources'], [
        'recommendations',
        'similar',
      ]);
      final provenance =
          result.metadata['item_provenance'] as Map<String, List<String>>;
      expect(provenance['movie:286217'], ['movie:157336']);
      expect(provenance['movie:49047'], ['movie:157336']);
    });

    test('returns ambiguous when sole seed has multiple exact candidates, and partial when 1 of 2 seeds is ambiguous', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeRecAdapter((options) {
          if (options.path == '/search/movie') {
            final q = options.queryParameters['query'] as String;
            if (q == 'Dune') {
              return _json({
                'results': [
                  {'id': 841, 'title': 'Dune', 'release_date': '1984-12-14'},
                  {'id': 438631, 'title': 'Dune', 'release_date': '2021-09-15'},
                ],
              });
            }
            if (q == 'Arrival') {
              return _json({
                'results': [
                  {
                    'id': 329865,
                    'title': 'Arrival',
                    'release_date': '2016-11-10',
                  },
                ],
              });
            }
          }
          if (options.path == '/movie/329865/recommendations') {
            return _json({
              'results': [
                {
                  'id': 157336,
                  'title': 'Interstellar',
                  'release_date': '2014-11-05',
                  'vote_average': 8.4,
                  'popularity': 100.0,
                },
              ],
            });
          }
          if (options.path == '/movie/329865/similar') {
            return _json({'results': <Object>[]});
          }
          return _json({}, statusCode: 404);
        });

      final exec = TmdbHttpRecommendationExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      );

      // Sole ambiguous seed -> ambiguous with candidates
      final ambRes = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Dune', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: locale,
      );
      expect(ambRes.status, DiscoveryExecutionStatus.ambiguous);
      expect(ambRes.candidates.map((c) => c.id).toList(), [841, 438631]);

      // One ambiguous seed + one resolved seed -> partial with explicit warning
      final partialRes = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Dune', target: MediaTarget.movie),
              SeedEntity(title: 'Arrival', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: locale,
      );
      expect(partialRes.status, DiscoveryExecutionStatus.partial);
      expect(partialRes.items.single.tmdbId, 157336);
      expect(partialRes.warnings, contains('ambiguous_seed:Dune'));
      expect(partialRes.metadata['ambiguous_seeds'], ['Dune']);
      // C4.2-02: ambiguous candidates are preserved in partial result!
      expect(partialRes.candidates.map((c) => c.id).toList(), [841, 438631]);
    });

    test('falls back from originalTitle to localized title (C4.2-01), aligns genre warnings/degradation (C4.2-03), and falls back to /similar on HTTP 503 but NOT 429 (C4.2-04)', () async {
      final queries = <String>[];
      final paths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeRecAdapter((options) {
          paths.add(options.path);
          if (options.path == '/search/tv') {
            final q = options.queryParameters['query'] as String;
            queries.add(q);
            // Only localized title returns a match (simulates localized TMDB miss on originalTitle)
            if (q == 'Во все тяжкие') {
              return _json({
                'results': [
                  {
                    'id': 1396,
                    'name': 'Во все тяжкие',
                    'original_name': 'Breaking Bad',
                    'first_air_date': '2008-01-20',
                  },
                ],
              });
            }
            return _json({'results': <Object>[]});
          }
          if (options.path == '/tv/1396/recommendations') {
            return _json({}, statusCode: 503);
          }
          if (options.path == '/tv/1396/similar') {
            return _json({
              'results': [
                {
                  'id': 60059,
                  'name': 'Better Call Saul',
                  'first_air_date': '2015-02-08',
                  'genre_ids': [35, 18],
                  'vote_average': 8.7,
                  'popularity': 100.0,
                },
              ],
            });
          }
          return _json({}, statusCode: 404);
        });

      final res =
          await TmdbHttpRecommendationExecutor(
            dio: dio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.tv,
              filters: PlanFilters(
                // horror unsupported on TV + comedy supported -> ANY yields partial + warning
                genreConcepts: ['horror', 'comedy'],
                genreMode: FilterCombination.any,
              ),
              recommendation: PlanRecommendation(
                seedEntities: [
                  SeedEntity(
                    title: 'Во все тяжкие',
                    originalTitle: 'Breaking Bad',
                    target: MediaTarget.tv,
                  ),
                ],
              ),
            ),
            locale: locale,
          );

      // C4.2-01: Tried originalTitle first, then localized title
      expect(queries, ['Breaking Bad', 'Во все тяжкие']);
      // C4.2-04: /recommendations 503 fell back to /similar and recovered!
      expect(paths, [
        '/search/tv',
        '/search/tv',
        '/tv/1396/recommendations',
        '/tv/1396/similar',
      ]);
      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(res.items.single.tmdbId, 60059);
      // C4.2-03: Unresolved TV genre warning & degraded metadata recorded
      expect(res.warnings, contains('unresolved_genres_for_tv:horror'));
      expect(res.metadata['genre_semantics_degraded'], isTrue);

      // C4.2.2: When ALL resolved seeds are skipped due to unsupported ALL genres -> unresolved (NOT empty!)
      paths.clear();
      final skippedRes =
          await TmdbHttpRecommendationExecutor(
            dio: dio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.tv,
              filters: PlanFilters(
                genreConcepts: ['horror', 'comedy'],
                genreMode: FilterCombination.all,
              ),
              recommendation: PlanRecommendation(
                seedEntities: [
                  SeedEntity(
                    title: 'Во все тяжкие',
                    originalTitle: 'Breaking Bad',
                    target: MediaTarget.tv,
                  ),
                ],
              ),
            ),
            locale: locale,
          );
      expect(skippedRes.status, DiscoveryExecutionStatus.unresolved);
      expect(skippedRes.warnings, contains('unsupported_genres_for_tv:horror'));
      expect(paths.where((p) => p.contains('/recommendations')), isEmpty);
    });

    test('uses TV endpoints for TV seeds, delegates seedless filter plans to Discover, rejects non-recommendation intents, and handles CancelToken/HTTP 429', () async {
      final calledPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeRecAdapter((options) {
          calledPaths.add(options.path);
          if (options.path == '/search/tv') {
            return _json({
              'results': [
                {
                  'id': 1396,
                  'name': 'Breaking Bad',
                  'first_air_date': '2008-01-20',
                },
              ],
            });
          }
          if (options.path == '/tv/1396/recommendations') {
            return _json({
              'results': [
                {
                  'id': 60059,
                  'name': 'Better Call Saul',
                  'first_air_date': '2015-02-08',
                  'vote_average': 8.7,
                  'popularity': 110.0,
                },
              ],
            });
          }
          if (options.path == '/tv/1396/similar') {
            return _json({'results': <Object>[]});
          }
          if (options.path == '/discover/movie') {
            return _json({
              'results': [
                {
                  'id': 771,
                  'title': 'Home Alone',
                  'release_date': '1990-11-16',
                  'popularity': 90.0,
                },
              ],
            });
          }
          return _json({}, statusCode: 404);
        });

      final exec = TmdbHttpRecommendationExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
        minResultsPerSeed: 1,
      );

      // TV seed uses /search/tv + /tv/{id}/recommendations (no /similar needed since 1 >= minResultsPerSeed)
      final tvRes = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.tv,
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Breaking Bad', target: MediaTarget.tv),
            ],
          ),
        ),
        locale: locale,
      );
      expect(tvRes.status, DiscoveryExecutionStatus.success);
      expect(tvRes.items.single.contentType, MultimediaContentType.series);
      expect(calledPaths, ['/search/tv', '/tv/1396/recommendations']);

      // Seedless recommendation with filters delegates to Discover
      calledPaths.clear();
      final seedless = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(genreConcepts: ['comedy', 'family']),
          recommendation: PlanRecommendation(moodConcepts: ['warm']),
        ),
        locale: locale,
      );
      expect(seedless.status, DiscoveryExecutionStatus.success);
      expect(seedless.items.single.tmdbId, 771);
      expect(seedless.metadata['recommendation_sources'], ['discover']);
      expect(calledPaths, ['/discover/movie']);

      // Wrong intent rejected without HTTP call
      final wrongIntent = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.filterSearch,
          target: MediaTarget.movie,
          filters: PlanFilters(yearFrom: 2024),
        ),
        locale: locale,
      );
      expect(wrongIntent.status, DiscoveryExecutionStatus.failed);
      expect(wrongIntent.errorCode, 'unsupported_discovery_intent');

      // HTTP 429 failure
      final rateDio = Dio()
        ..httpClientAdapter = _FakeRecAdapter(
          (_) => _json({}, statusCode: 429),
        );
      final rateRes =
          await TmdbHttpRecommendationExecutor(
            dio: rateDio,
            apiKeyProvider: () => 'k',
          ).execute(
            plan: const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(
                seedEntities: [
                  SeedEntity(title: 'Interstellar', target: MediaTarget.movie),
                ],
              ),
            ),
            locale: locale,
          );
      expect(rateRes.status, DiscoveryExecutionStatus.failed);
      expect(rateRes.errorCode, 'http_429');

      // CancelToken propagation
      final token = CancelToken()..cancel('cancelled');
      await expectLater(
        () => exec.execute(
          plan: const MediaSearchPlan(
            intent: SearchIntent.recommendation,
            target: MediaTarget.movie,
            recommendation: PlanRecommendation(
              seedEntities: [
                SeedEntity(title: 'Interstellar', target: MediaTarget.movie),
              ],
            ),
          ),
          locale: locale,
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
