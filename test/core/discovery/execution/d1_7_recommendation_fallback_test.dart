import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_discover_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_recommendation_executor.dart';

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this._handler);

  final ResponseBody Function(RequestOptions options) _handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return _handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(Object body, {int statusCode = 200}) {
  final bytes = Uint8List.fromList(utf8.encode(jsonEncode(body)));
  return ResponseBody.fromBytes(
    bytes,
    statusCode,
    headers: {
      Headers.contentTypeHeader: ['application/json; charset=utf-8'],
    },
  );
}

void main() {
  const ruLocale = DiscoveryLocale(
    uiLocale: 'ru-RU',
    queryLanguage: 'ru',
    metadataLanguage: 'ru-RU',
  );

  TmdbHttpRecommendationExecutor buildExecutor(_FakeHttpAdapter adapter) {
    final dio = Dio()..httpClientAdapter = adapter;
    final discover = TmdbHttpDiscoverExecutor(
      dio: dio,
      apiKeyProvider: () => 'test-key',
    );
    return TmdbHttpRecommendationExecutor(
      dio: dio,
      apiKeyProvider: () => 'test-key',
      discoverFallback: discover,
    );
  }

  group('D1.7 TmdbHttpRecommendationExecutor Discover fallback', () {
    test('D1.7a: resolved seed with all recommendations filtered out (cross-language Yolki -> PL) falls back to Discover and records provenance', () async {
      final adapter = _FakeHttpAdapter((options) {
        switch (options.path) {
          case '/search/movie':
            return _json({
              'results': [
                {
                  'id': 57809,
                  'title': 'Ёлки',
                  'original_title': 'Elki',
                  'release_date': '2010-12-16',
                  'popularity': 42.0,
                },
              ],
            });
          case '/movie/57809/recommendations':
            return _json({
              'results': [
                {
                  'id': 90001,
                  'title': 'Ёлки 2',
                  'original_language': 'ru',
                  'genre_ids': [35],
                  'release_date': '2011-12-15',
                  'popularity': 35.0,
                  'vote_average': 6.4,
                },
              ],
            });
          case '/movie/57809/similar':
            return _json({
              'results': [
                {
                  'id': 90002,
                  'title': 'Ирония судьбы',
                  'original_language': 'ru',
                  'genre_ids': [35, 10749],
                  'release_date': '1975-12-31',
                  'popularity': 30.0,
                  'vote_average': 8.2,
                },
              ],
            });
          case '/search/keyword':
            return _json({
              'results': [
                {'id': 207317, 'name': 'christmas'},
              ],
            });
          case '/discover/movie':
            return _json({
              'results': [
                // Resolved seed itself must be excluded even if Discover returns it.
                {
                  'id': 57809,
                  'title': 'Ёлки',
                  'original_language': 'pl',
                  'genre_ids': [35],
                  'release_date': '2010-12-16',
                  'popularity': 99.0,
                  'vote_average': 6.5,
                },
                {
                  'id': 79221,
                  'title': 'Письма к М.',
                  'original_language': 'pl',
                  'genre_ids': [35, 10749],
                  'release_date': '2011-11-10',
                  'popularity': 55.0,
                  'vote_average': 7.1,
                },
              ],
            });
          default:
            return _json({'results': <Object>[]});
        }
      });

      final exec = buildExecutor(adapter);
      final res = await exec.execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(
            genreConcepts: ['comedy', 'romance'],
            genreMode: FilterCombination.any,
            originalLanguage: 'pl',
          ),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(
                title: 'Ёлки',
                originalTitle: 'Elki',
                year: 2010,
                target: MediaTarget.movie,
              ),
            ],
            keywordConcepts: ['christmas'],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.success);
      expect(res.items.map((e) => e.tmdbId).toList(), [79221]);
      expect(res.items.single.title, 'Письма к М.');
      expect(res.metadata['seed_tmdb_ids'], [57809]);
      expect(
        res.metadata['fallback_reason'],
        'seed_recommendations_filtered_empty',
      );
      expect(
        res.metadata['recommendation_sources'],
        containsAll(['recommendations', 'similar', 'discover_fallback']),
      );
      expect((res.metadata['item_provenance'] as Map)['movie:79221'], [
        'discover_fallback',
      ]);
      expect(
        res.warnings,
        contains('seed_recommendations_filtered_empty_used_discover_fallback'),
      );
    });

    test('D1.7a: resolved seed with empty /recommendations and /similar falls back to Discover', () async {
      final adapter = _FakeHttpAdapter((options) {
        switch (options.path) {
          case '/search/movie':
            return _json({
              'results': [
                {
                  'id': 1001,
                  'title': 'Rare Film',
                  'original_title': 'Rare Film',
                  'release_date': '2019-01-01',
                },
              ],
            });
          case '/movie/1001/recommendations':
          case '/movie/1001/similar':
            return _json({'results': <Object>[]});
          case '/discover/movie':
            return _json({
              'results': [
                {
                  'id': 2002,
                  'title': 'Matched Comedy',
                  'genre_ids': [35],
                  'release_date': '2021-05-01',
                  'popularity': 20.0,
                  'vote_average': 7.5,
                },
              ],
            });
          default:
            return _json({'results': <Object>[]});
        }
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(genreConcepts: ['comedy']),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Rare Film', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.success);
      expect(res.items.single.tmdbId, 2002);
      expect(
        res.metadata['fallback_reason'],
        'seed_recommendations_filtered_empty',
      );
    });

    test('D1.7b: unresolved seed + keywordConcepts falls back to Discover with partial status', () async {
      final adapter = _FakeHttpAdapter((options) {
        switch (options.path) {
          case '/search/movie':
            return _json({'results': <Object>[]});
          case '/search/keyword':
            return _json({
              'results': [
                {'id': 9882, 'name': 'space'},
              ],
            });
          case '/discover/movie':
            return _json({
              'results': [
                {
                  'id': 157336,
                  'title': 'Интерстеллар',
                  'genre_ids': [878],
                  'release_date': '2014-11-05',
                  'popularity': 90.0,
                  'vote_average': 8.4,
                },
              ],
            });
          default:
            return _json({'results': <Object>[]});
        }
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Nonexistent Seed', target: MediaTarget.movie),
            ],
            keywordConcepts: ['space'],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(res.items.single.tmdbId, 157336);
      expect(res.metadata['unresolved_seeds'], ['Nonexistent Seed']);
      expect(res.metadata['fallback_reason'], 'unresolved_seeds');
      expect(res.metadata['recommendation_sources'], ['discover_fallback']);
    });

    test('D1.7b: unresolved seed + catalog filters falls back to Discover with partial status', () async {
      final adapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/movie') {
          return _json({'results': <Object>[]});
        }
        if (options.path == '/discover/movie') {
          return _json({
            'results': [
              {
                'id': 3003,
                'title': 'Polish Drama',
                'original_language': 'pl',
                'genre_ids': [18],
                'release_date': '2022-02-02',
              },
            ],
          });
        }
        return _json({'results': <Object>[]});
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(
            genreConcepts: ['drama'],
            originalLanguage: 'pl',
          ),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(
                title: 'Unknown Polish Title',
                target: MediaTarget.movie,
              ),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(res.items.single.tmdbId, 3003);
      expect(res.metadata['unresolved_seeds'], ['Unknown Polish Title']);
    });

    test('D1.7: mixed resolved + unresolved seeds with empty filtered recs produces partial fallback preserving both', () async {
      final adapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/movie') {
          final q = options.queryParameters['query'];
          if (q == 'Known Seed') {
            return _json({
              'results': [
                {
                  'id': 4001,
                  'title': 'Known Seed',
                  'original_title': 'Known Seed',
                  'release_date': '2018-01-01',
                },
              ],
            });
          }
          return _json({'results': <Object>[]});
        }
        if (options.path == '/movie/4001/recommendations' ||
            options.path == '/movie/4001/similar') {
          return _json({'results': <Object>[]});
        }
        if (options.path == '/discover/movie') {
          return _json({
            'results': [
              {
                'id': 4002,
                'title': 'Discover Match',
                'genre_ids': [35],
                'release_date': '2020-01-01',
              },
            ],
          });
        }
        return _json({'results': <Object>[]});
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(genreConcepts: ['comedy']),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Known Seed', target: MediaTarget.movie),
              SeedEntity(title: 'Missing Seed', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(res.items.single.tmdbId, 4002);
      expect(res.metadata['seed_tmdb_ids'], [4001]);
      expect(res.metadata['unresolved_seeds'], ['Missing Seed']);
      expect(
        res.metadata['fallback_reason'],
        'seed_recommendations_filtered_empty',
      );
    });

    test(
      'guardrail: ambiguous seed NEVER bypasses to Discover fallback',
      () async {
        final adapter = _FakeHttpAdapter((options) {
          if (options.path == '/search/movie') {
            return _json({
              'results': [
                {
                  'id': 1,
                  'title': 'Solaris',
                  'original_title': 'Solaris',
                  'release_date': '1972-01-01',
                },
                {
                  'id': 2,
                  'title': 'Solaris',
                  'original_title': 'Solaris',
                  'release_date': '2002-01-01',
                },
              ],
            });
          }
          return _json({'results': <Object>[]});
        });

        final res = await buildExecutor(adapter).execute(
          plan: const MediaSearchPlan(
            intent: SearchIntent.recommendation,
            target: MediaTarget.movie,
            filters: PlanFilters(genreConcepts: ['sci_fi']),
            recommendation: PlanRecommendation(
              seedEntities: [
                SeedEntity(title: 'Solaris', target: MediaTarget.movie),
              ],
            ),
          ),
          locale: ruLocale,
        );

        expect(res.status, DiscoveryExecutionStatus.ambiguous);
        expect(
          adapter.requests.any((r) => r.path.contains('/discover/')),
          isFalse,
        );
      },
    );

    test(
      'guardrail: seed lookup HTTP 503 fails without Discover fallback',
      () async {
        final adapter = _FakeHttpAdapter((options) {
          return _json({
            'status_message': 'Service Unavailable',
          }, statusCode: 503);
        });

        final res = await buildExecutor(adapter).execute(
          plan: const MediaSearchPlan(
            intent: SearchIntent.recommendation,
            target: MediaTarget.movie,
            filters: PlanFilters(genreConcepts: ['comedy']),
            recommendation: PlanRecommendation(
              seedEntities: [
                SeedEntity(title: 'Ёлки', target: MediaTarget.movie),
              ],
            ),
          ),
          locale: ruLocale,
        );

        expect(res.status, DiscoveryExecutionStatus.failed);
        expect(res.errorCode, 'http_503');
        expect(
          adapter.requests.any((r) => r.path.contains('/discover/')),
          isFalse,
        );
      },
    );

    test('guardrail: HTTP 429 on recommendations fails without any Discover fallback request', () async {
      final adapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/movie') {
          return _json({
            'results': [
              {
                'id': 57809,
                'title': 'Ёлки',
                'original_title': 'Ёлки',
                'release_date': '2010-12-16',
              },
            ],
          });
        }
        if (options.path == '/movie/57809/recommendations') {
          return _json({'status_message': 'Rate limit'}, statusCode: 429);
        }
        return _json({'results': <Object>[]});
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(
            genreConcepts: ['comedy'],
            originalLanguage: 'pl',
          ),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Ёлки', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.failed);
      expect(res.errorCode, 'http_429');
      expect(
        adapter.requests.any((r) => r.path.contains('/discover/')),
        isFalse,
      );
      expect(adapter.requests.any((r) => r.path.contains('/similar')), isFalse);
    });

    test('guardrail: unsupported genre in ALL mode does NOT weaken filter or fallback', () async {
      final adapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/movie') {
          return _json({
            'results': [
              {
                'id': 57809,
                'title': 'Ёлки',
                'original_title': 'Ёлки',
                'release_date': '2010-12-16',
              },
            ],
          });
        }
        return _json({'results': <Object>[]});
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(
            genreConcepts: ['comedy', 'soap'], // soap unsupported for movies
            genreMode: FilterCombination.all,
          ),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Ёлки', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.unresolved);
      expect(
        adapter.requests.any((r) => r.path.contains('/discover/')),
        isFalse,
      );
    });

    test(
      'guardrail: no seeds, no filters, no keywords returns unresolved',
      () async {
        final adapter = _FakeHttpAdapter((_) => _json({'results': <Object>[]}));
        final res = await buildExecutor(adapter).execute(
          plan: const MediaSearchPlan(
            intent: SearchIntent.recommendation,
            target: MediaTarget.movie,
            recommendation: PlanRecommendation(moodConcepts: ['cozy']),
          ),
          locale: ruLocale,
        );

        expect(res.status, DiscoveryExecutionStatus.unresolved);
        expect(adapter.requests, isEmpty);
      },
    );

    test('D1.7: when Discover fallback itself returns empty, returns empty cleanly with metadata', () async {
      final adapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/movie') {
          return _json({
            'results': [
              {
                'id': 57809,
                'title': 'Ёлки',
                'original_title': 'Ёлки',
                'release_date': '2010-12-16',
              },
            ],
          });
        }
        return _json({'results': <Object>[]});
      });

      final res = await buildExecutor(adapter).execute(
        plan: const MediaSearchPlan(
          intent: SearchIntent.recommendation,
          target: MediaTarget.movie,
          filters: PlanFilters(
            genreConcepts: ['comedy'],
            originalLanguage: 'is',
          ),
          recommendation: PlanRecommendation(
            seedEntities: [
              SeedEntity(title: 'Ёлки', target: MediaTarget.movie),
            ],
          ),
        ),
        locale: ruLocale,
      );

      expect(res.status, DiscoveryExecutionStatus.empty);
      expect(res.items, isEmpty);
      expect(
        res.metadata['fallback_reason'],
        'seed_recommendations_filtered_empty',
      );
      expect(
        res.metadata['recommendation_sources'],
        contains('discover_fallback'),
      );
    });
  });
}
