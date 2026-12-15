import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/ai/gemini_plan_service.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/collection_executor.dart';
import 'package:skystream/core/discovery/execution/discovery_orchestrator.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_discover_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_franchise_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_keyword_resolver.dart';
import 'package:skystream/core/discovery/execution/tmdb_person_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_recommendation_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_title_search_executor.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this.handler);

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

ResponseBody _json(Map<String, Object?> data, {int statusCode = 200}) =>
    ResponseBody.fromString(
      jsonEncode(data),
      statusCode,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

class _MemorySnapshotStore implements CollectionCatalogSnapshotStore {
  CollectionCatalogSnapshot? stored;
  int loadCalls = 0;
  int saveCalls = 0;

  @override
  Future<CollectionCatalogSnapshot?> load() async {
    loadCalls++;
    return stored;
  }

  @override
  Future<void> save(CollectionCatalogSnapshot snapshot) async {
    saveCalls++;
    stored = snapshot;
  }
}

class _CapturingPlanService implements GeminiPlanService {
  _CapturingPlanService(this.handler);

  final PlanInterpretationResult Function(
    String query,
    List<HdrezkaCollection> availableCollections,
  )
  handler;

  List<HdrezkaCollection> lastCatalog = const [];

  @override
  Future<PlanInterpretationResult> interpret({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    List<HdrezkaCollection> availableCollections = const [],
    CancelToken? cancelToken,
  }) async {
    lastCatalog = availableCollections;
    return handler(query, availableCollections);
  }
}

void main() {
  const ruLocale = DiscoveryLocale(
    uiLocale: 'en-US',
    queryLanguage: 'ru',
    metadataLanguage: 'ru-RU',
  );

  const catalog = [
    HdrezkaCollection(
      id: '137',
      title: 'Фильмы про Новый год и Рождество',
      url: 'https://hdrzk.org/collections/137-christmas/',
      coverUrl: 'https://img/137.jpg',
      count: 1173,
    ),
    HdrezkaCollection(
      id: '138',
      title: 'Новогодние мультфильмы',
      url: 'https://hdrzk.org/collections/138-cartoons/',
      coverUrl: 'https://img/138.jpg',
      count: 187,
    ),
    HdrezkaCollection(
      id: '215',
      title: 'Фильмы про вампиров',
      url: 'https://hdrzk.org/collections/215-vampires/',
      coverUrl: 'https://img/215.jpg',
      count: 358,
    ),
    HdrezkaCollection(
      id: '301',
      title: 'Фильмы про космос',
      url: 'https://hdrzk.org/collections/301-space/',
      coverUrl: 'https://img/301.jpg',
      count: 420,
    ),
  ];

  group('D1.1 TmdbHttpKeywordResolver', () {
    test('resolves exact & singular/plural matches, filters spam tags, marks multi-sense ambiguous, and caches via LRU + TTL', () async {
      var now = DateTime(2026, 12, 15, 10, 0);
      var httpCalls = 0;

      final dio = Dio()
        ..httpClientAdapter = _FakeHttpAdapter((options) {
          httpCalls++;
          expect(options.path, '/search/keyword');
          final q = (options.queryParameters['query'] as String).toLowerCase();
          if (q == 'new year') {
            return _json({
              'results': [
                {'id': 252123, 'name': 'new year'},
                {'id': 250496, 'name': 'chinese new year'},
              ],
            });
          }
          if (q == 'christmas') {
            return _json({
              'results': [
                {'id': 207317, 'name': 'christmas'},
                {'id': 5570, 'name': 'christmas tree'},
              ],
            });
          }
          if (q == 'vampires') {
            return _json({
              'results': [
                {'id': 3133, 'name': 'vampire'},
              ],
            });
          }
          if (q == 'dragon') {
            return _json({
              'results': [
                {'id': 1, 'name': 'ice dragon'},
                {'id': 2, 'name': 'fire dragon'},
              ],
            });
          }
          if (q == 'time travel') {
            return _json({
              'results': [
                {
                  'id': 999999,
                  'name': 'time travel,sci-fi,future,ai movie,spam tag',
                },
                {'id': 4379, 'name': 'time travel'},
              ],
            });
          }
          return _json({'results': <Object>[]});
        });

      final resolver = TmdbHttpKeywordResolver(
        dio: dio,
        apiKeyProvider: () => 'test-key',
        clock: () => now,
        maxQueriesPerPlan: 5,
        maxCacheEntries: 4,
        cacheTtl: const Duration(hours: 24),
      );

      final first = await resolver.resolve(
        queries: const [
          'New Year',
          'new year', // duplicate -> 0 extra HTTP calls
          'christmas',
          'vampires',
          'dragon',
          'time travel',
          'overflow ignored', // beyond maxQueriesPerPlan=5
        ],
      );

      expect(httpCalls, 5);
      expect(first.ids, [252123, 207317, 3133, 4379]);
      expect(first.ambiguousQueries, ['dragon']);
      expect(first.unresolvedQueries, isEmpty);
      expect(resolver.cacheSize, 4); // bounded LRU evicted oldest entry

      // Cached hit (0 new HTTP calls) for recently-used entries
      final cached = await resolver.resolve(
        queries: const ['christmas', 'time travel'],
      );
      expect(httpCalls, 5);
      expect(cached.ids, [207317, 4379]);

      // After TTL expiry -> re-fetches
      now = now.add(const Duration(hours: 25));
      await resolver.resolve(queries: const ['christmas']);
      expect(httpCalls, 6);
    });
  });

  group('D1.2 & D1.3 Seedless thematic recommendations + keyword Discover', () {
    test('delegates seedless recommendation with keywordConcepts to Discover with_keywords while keeping moodConcepts strictly separate', () async {
      final requestedPaths = <String>[];
      Map<String, dynamic>? discoverParams;

      final dio = Dio()
        ..httpClientAdapter = _FakeHttpAdapter((options) {
          requestedPaths.add(options.path);
          if (options.path == '/search/keyword') {
            final q = (options.queryParameters['query'] as String)
                .toLowerCase();
            if (q == 'new year') {
              return _json({
                'results': [
                  {'id': 252123, 'name': 'new year'},
                ],
              });
            }
            if (q == 'christmas') {
              return _json({
                'results': [
                  {'id': 207317, 'name': 'christmas'},
                ],
              });
            }
            return _json({'results': <Object>[]});
          }
          if (options.path == '/discover/movie') {
            discoverParams = Map<String, dynamic>.from(options.queryParameters);
            return _json({
              'results': [
                {
                  'id': 771,
                  'title': 'Один дома',
                  'release_date': '1990-11-16',
                  'popularity': 95.0,
                  'vote_average': 7.4,
                },
              ],
            });
          }
          return _json({'results': <Object>[]});
        });

      final discover = TmdbHttpDiscoverExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );
      final rec = TmdbHttpRecommendationExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
        discoverFallback: discover,
      );

      // 1. Query with keywordConcepts + moodConcepts -> ONLY keywordConcepts hit /search/keyword!
      const plan = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.movie,
        recommendation: PlanRecommendation(
          keywordConcepts: ['new year', 'christmas'],
          moodConcepts: ['cozy', 'festive'],
        ),
      );

      final res = await rec.execute(plan: plan, locale: ruLocale);
      expect(res.status, DiscoveryExecutionStatus.success);
      expect(res.items.single.tmdbId, 771);
      expect(discoverParams?['with_keywords'], '252123|207317');
      // Only 2 /search/keyword calls (not 4 — moods never sent to TMDB keyword search!)
      expect(requestedPaths.where((p) => p == '/search/keyword').length, 2);

      // 2. Query with ONLY moodConcepts (no keywords, no filters, no seeds) -> unresolved (no guessing!)
      const moodOnlyPlan = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.movie,
        recommendation: PlanRecommendation(moodConcepts: ['cozy']),
      );
      final moodOnlyRes = await rec.execute(
        plan: moodOnlyPlan,
        locale: ruLocale,
      );
      expect(moodOnlyRes.status, DiscoveryExecutionStatus.unresolved);
    });
  });

  group(
    'D1.4 & D1.6 Persistent HDRezka snapshot + browseRelated / resolveByIds',
    () {
      test('hydrates cold cache from persistent snapshot with zero network calls and preserves last good snapshot on failure', () async {
        final store = _MemorySnapshotStore();
        var fetchCount = 0;
        var failNext = false;

        final cache1 = CollectionCatalogCache();
        final refresher1 = CollectionCatalogRefreshService(
          cache: cache1,
          snapshotStore: store,
          fetcher: ({CancelToken? cancelToken}) async {
            fetchCount++;
            if (failNext) throw Exception('mirror down');
            return catalog;
          },
        );

        final warm1 = await refresher1.warmIfNeeded();
        expect(warm1?.succeeded, isTrue);
        expect(fetchCount, 1);
        expect(store.saveCalls, 1);

        // Simulate cold app restart with brand-new cache & refresher
        final cache2 = CollectionCatalogCache();
        final refresher2 = CollectionCatalogRefreshService(
          cache: cache2,
          snapshotStore: store,
          fetcher: ({CancelToken? cancelToken}) async {
            fetchCount++;
            return catalog;
          },
        );

        final warm2 = await refresher2.warmIfNeeded();
        expect(warm2?.succeeded, isTrue);
        expect(
          fetchCount,
          1,
        ); // 0 network calls — hydrated from persistent store!
        expect(cache2.snapshot?.collections.length, catalog.length);

        // Failed explicit refresh preserves previous snapshot
        failNext = true;
        final failedRefresh = await refresher1.refresh();
        expect(failedRefresh.succeeded, isFalse);
        expect(failedRefresh.preservedPreviousSnapshot, isTrue);
        expect(cache1.snapshot?.collections.length, catalog.length);
      });

      test('browseRelated returns 1..3 matched collections directly in items and resolveByIds rejects unknown IDs', () async {
        final cache = CollectionCatalogCache()..put(catalog);
        final executor = CacheOnlyCollectionExecutor(cache: cache);

        // Inflected Russian query ("новогодних мультфильмов") in browseRelated returns real collection
        final inflected = await executor.execute(
          query: 'новогодних мультфильмов',
          locale: ruLocale,
          mode: CollectionSearchMode.browseRelated,
        );
        expect(inflected.status, DiscoveryExecutionStatus.success);
        expect(inflected.items.map((c) => c.id), contains('138'));

        // Multiple matches in browseRelated return success with items (not empty ambiguous!)
        final multiBrowse = await executor.execute(
          query: 'Фильмы про',
          locale: ruLocale,
          mode: CollectionSearchMode.browseRelated,
        );
        expect(multiBrowse.status, DiscoveryExecutionStatus.success);
        expect(multiBrowse.items.length, 3);

        // Strict ID allowlist validation rejects hallucinated IDs
        final byIds = executor.resolveByIds(const ['137', '999999', '138']);
        expect(byIds.status, DiscoveryExecutionStatus.success);
        expect(byIds.items.map((c) => c.id).toList(), ['137', '138']);
        expect(byIds.warnings, contains('unknown_collection_id:999999'));
      });
    },
  );

  group('D1.7 & D1.8 Hybrid DiscoveryOrchestrator regression matrix', () {
    DefaultDiscoveryOrchestrator buildOrchestrator({
      required Dio tmdbDio,
      required CollectionCatalogCache cache,
      required _CapturingPlanService planService,
    }) {
      final discover = TmdbHttpDiscoverExecutor(
        dio: tmdbDio,
        apiKeyProvider: () => 'test-key',
      );
      return DefaultDiscoveryOrchestrator(
        planService: planService,
        titleExecutor: TmdbHttpTitleSearchExecutor(
          dio: tmdbDio,
          apiKeyProvider: () => 'test-key',
        ),
        personExecutor: TmdbHttpPersonExecutor(
          dio: tmdbDio,
          apiKeyProvider: () => 'test-key',
        ),
        franchiseExecutor: TmdbHttpFranchiseExecutor(
          dio: tmdbDio,
          apiKeyProvider: () => 'test-key',
        ),
        discoverExecutor: discover,
        recommendationExecutor: TmdbHttpRecommendationExecutor(
          dio: tmdbDio,
          apiKeyProvider: () => 'test-key',
          discoverFallback: discover,
        ),
        collectionExecutor: CacheOnlyCollectionExecutor(cache: cache),
        collectionCatalogProvider: () =>
            cache.snapshot?.collections ?? const <HdrezkaCollection>[],
      );
    }

    Dio buildTmdbDio() => Dio()
      ..httpClientAdapter = _FakeHttpAdapter((options) {
        if (options.path == '/search/keyword') {
          final q = (options.queryParameters['query'] as String).toLowerCase();
          final map = <String, int>{
            'new year': 252123,
            'christmas': 207317,
            'space': 9882,
            'heist': 10051,
          };
          final id = map[q];
          return _json({
            'results': id == null
                ? <Object>[]
                : [
                    {'id': id, 'name': q},
                  ],
          });
        }
        if (options.path == '/discover/movie') {
          final kw = options.queryParameters['with_keywords'] as String?;
          final gte = options.queryParameters['primary_release_date.gte'];
          return _json({
            'results': [
              {
                'id': kw == '9882' ? 157336 : (kw == '10051' ? 161 : 771),
                'title': kw == '9882'
                    ? (gte == '2024-01-01' ? 'Дюна 2' : 'Интерстеллар')
                    : (kw == '10051'
                          ? 'Одиннадцать друзей Оушена'
                          : 'Один дома'),
                'release_date': gte == '2024-01-01'
                    ? '2024-03-01'
                    : '2014-11-05',
                'popularity': 90.0,
              },
            ],
          });
        }
        if (options.path == '/discover/tv') {
          return _json({
            'results': [
              {
                'id': 9001,
                'name': 'Рождественский сериал',
                'first_air_date': '2023-12-01',
                'popularity': 80.0,
              },
            ],
          });
        }
        return _json({'results': <Object>[]});
      });

    test('returns BOTH TMDB keyword cards and verified HDRezka collections across RU, EN, ES, TV, and genre+year+keyword queries', () async {
      final cache = CollectionCatalogCache()..put(catalog);
      final tmdbDio = buildTmdbDio();

      final planService = _CapturingPlanService((query, available) {
        if (query == 'Фильмы про Новый год' ||
            query == 'Christmas movies' ||
            query == 'Películas de Navidad') {
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(
                keywordConcepts: ['new year', 'christmas'],
              ),
            ),
            summary: 'Новогодние фильмы',
            matchedCollectionIds: const ['137', '138'],
          );
        }
        if (query == 'покажи коллекцию новогодних фильмов') {
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.collectionSearch,
              target: MediaTarget.movie,
              entity: PlanEntity(collectionQuery: 'новогодние фильмы'),
              recommendation: PlanRecommendation(
                keywordConcepts: ['new year', 'christmas'],
              ),
            ),
            summary: 'Новогодние подборки HDRezka и фильмы',
            matchedCollectionIds: const ['137', '138'],
          );
        }
        if (query == 'Фильмы про космос') {
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(keywordConcepts: ['space']),
            ),
            matchedCollectionIds: const ['301'],
          );
        }
        if (query == 'Фильмы про ограбления') {
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(keywordConcepts: ['heist']),
            ),
          );
        }
        if (query == 'Космическая фантастика 2024') {
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.movie,
              filters: PlanFilters(
                genreConcepts: ['science_fiction'],
                yearFrom: 2024,
                yearTo: 2024,
              ),
              recommendation: PlanRecommendation(keywordConcepts: ['space']),
            ),
            matchedCollectionIds: const ['301'],
          );
        }
        // Christmas, только сериалы
        return PlanInterpretationResult.plan(
          const MediaSearchPlan(
            intent: SearchIntent.filterSearch,
            target: MediaTarget.tv,
            recommendation: PlanRecommendation(keywordConcepts: ['christmas']),
          ),
        );
      });

      final orchestrator = buildOrchestrator(
        tmdbDio: tmdbDio,
        cache: cache,
        planService: planService,
      );

      // 1. RU / EN / ES New Year queries -> both TMDB cards + HDRezka collections
      for (final q in [
        'Фильмы про Новый год',
        'Christmas movies',
        'Películas de Navidad',
      ]) {
        final r = await orchestrator.execute(
          query: q,
          session: DiscoverySessionState.empty,
          locale: ruLocale,
        );
        expect(r.status, DiscoveryExecutionStatus.success, reason: q);
        expect(r.items.map((i) => i.tmdbId), [771], reason: q);
        expect(r.collections.map((c) => c.id), ['137', '138'], reason: q);
        expect(planService.lastCatalog.length, catalog.length);
      }

      // 2. Direct collection_search -> returns BOTH HDRezka shelf AND companion TMDB titles
      final directCol = await orchestrator.execute(
        query: 'покажи коллекцию новогодних фильмов',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(directCol.status, DiscoveryExecutionStatus.success);
      expect(directCol.collections.map((c) => c.id), ['137', '138']);
      expect(directCol.items.map((i) => i.tmdbId), [771]);

      // 3. Space & Heist thematic queries
      final space = await orchestrator.execute(
        query: 'Фильмы про космос',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(space.items.single.tmdbId, 157336);
      expect(space.collections.single.id, '301');

      final heist = await orchestrator.execute(
        query: 'Фильмы про ограбления',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(heist.items.single.tmdbId, 161);
      expect(heist.collections, isEmpty);

      // 4. Genre + keyword + year (2024)
      final scifi2024 = await orchestrator.execute(
        query: 'Космическая фантастика 2024',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(scifi2024.status, DiscoveryExecutionStatus.success);
      expect(scifi2024.items.single.title, 'Дюна 2');
      expect(scifi2024.collections.single.id, '301');

      // 5. TV-only keyword query
      final tvXmas = await orchestrator.execute(
        query: 'Christmas, только сериалы',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(tvXmas.status, DiscoveryExecutionStatus.success);
      expect(tvXmas.items.single.tmdbId, 9001);
      expect(tvXmas.items.single.contentType, MultimediaContentType.series);
    });

    test(
      'never drops verified HDRezka collections when TMDB returns empty',
      () async {
        final cache = CollectionCatalogCache()..put(catalog);
        final emptyTmdbDio = Dio()
          ..httpClientAdapter = _FakeHttpAdapter(
            (_) => _json({'results': <Object>[]}),
          );
        final planService = _CapturingPlanService(
          (_, _) => PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(
                keywordConcepts: ['unusual-nonexistent-keyword'],
              ),
            ),
            matchedCollectionIds: const ['137'],
          ),
        );
        final orchestrator = buildOrchestrator(
          tmdbDio: emptyTmdbDio,
          cache: cache,
          planService: planService,
        );

        final res = await orchestrator.execute(
          query: 'новогоднее кино',
          session: DiscoverySessionState.empty,
          locale: ruLocale,
        );
        expect(res.status, DiscoveryExecutionStatus.success);
        expect(res.items, isEmpty);
        expect(res.collections.single.id, '137');
      },
    );

    test('D1-01: preserves verified HDRezka collections as partial even when TMDB returns HTTP 503', () async {
      final cache = CollectionCatalogCache()..put(catalog);
      final failingTmdbDio = Dio()
        ..httpClientAdapter = _FakeHttpAdapter((options) {
          if (options.path == '/search/keyword') {
            return _json({
              'results': [
                {'id': 252123, 'name': 'new year'},
              ],
            });
          }
          return _json({
            'status_message': 'Service Unavailable',
          }, statusCode: 503);
        });

      final planService = _CapturingPlanService(
        (_, _) => PlanInterpretationResult.plan(
          const MediaSearchPlan(
            intent: SearchIntent.recommendation,
            target: MediaTarget.movie,
            recommendation: PlanRecommendation(keywordConcepts: ['new year']),
          ),
          summary: 'Новогодние фильмы',
          matchedCollectionIds: const ['137', '138'],
        ),
      );
      final orchestrator = buildOrchestrator(
        tmdbDio: failingTmdbDio,
        cache: cache,
        planService: planService,
      );

      final res = await orchestrator.execute(
        query: 'Фильмы про Новый год',
        session: DiscoverySessionState.empty,
        locale: ruLocale,
      );
      expect(res.status, DiscoveryExecutionStatus.partial);
      expect(res.items, isEmpty);
      expect(res.collections.map((c) => c.id).toList(), ['137', '138']);
      expect(res.errorCode, 'http_503');
    });
  });
}
