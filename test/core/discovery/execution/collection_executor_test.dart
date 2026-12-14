import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/collection_executor.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';

void main() {
  const locale = DiscoveryLocale(
    uiLocale: 'en-US',
    queryLanguage: 'ru',
    metadataLanguage: 'ru-RU',
  );

  const sampleCollections = [
    HdrezkaCollection(
      id: '137',
      title: 'Фильмы про Новый год и Рождество',
      url: 'https://hdrzk.org/collections/137-christmas/',
      coverUrl: 'https://static.hdrezka.ac/i/137.jpg',
      count: 1173,
    ),
    HdrezkaCollection(
      id: '138',
      title: 'Новогодние мультфильмы',
      url: 'https://hdrzk.org/collections/138-cartoons/',
      coverUrl: 'https://static.hdrezka.ac/i/138.jpg',
      count: 187,
    ),
    HdrezkaCollection(
      id: '215',
      title: 'Фильмы про вампиров',
      url: 'https://hdrzk.org/collections/215-vampires/',
      coverUrl: 'https://static.hdrezka.ac/i/215.jpg',
      count: 358,
    ),
  ];

  group('CacheOnlyCollectionExecutor', () {
    test('returns unresolved with warning when cache is cold and performs zero network calls', () async {
      final cache = CollectionCatalogCache();
      final executor = CacheOnlyCollectionExecutor(cache: cache);

      final result = await executor.execute(query: 'Рождество', locale: locale);

      expect(result.status, DiscoveryExecutionStatus.unresolved);
      expect(
        result.warnings,
        contains(CacheOnlyCollectionExecutor.catalogUnavailableWarning),
      );
      expect(result.metadata['catalog_cache'], 'cold');
    });

    test('matches exact title, alias, and full-token queries, returning ambiguous on multiple matches', () async {
      var now = DateTime(2026, 12, 14, 12, 0);
      final cache = CollectionCatalogCache(
        maxAge: const Duration(hours: 6),
        clock: () => now,
      )..put(sampleCollections, version: 'v1');

      final executor = CacheOnlyCollectionExecutor(
        cache: cache,
        aliasesByCollectionId: const {
          '137': ['christmas movies', 'рождественские фильмы'],
          '215': ['vampire movies'],
        },
      );

      // Tier 1: exact normalized title
      final exact = await executor.execute(
        query: 'Фильмы про вампиров',
        locale: locale,
      );
      expect(exact.status, DiscoveryExecutionStatus.success);
      expect(exact.items.single.id, '215');
      expect(exact.metadata['catalog_cache'], 'warm');
      expect(exact.metadata['catalog_version'], 'v1');

      // Tier 2: registered alias (works across languages without LLM!)
      final alias = await executor.execute(
        query: 'Christmas Movies',
        locale: locale,
      );
      expect(alias.status, DiscoveryExecutionStatus.success);
      expect(alias.items.single.id, '137');

      // Tier 3 (C5-02): single generic token ("Фильмы") must NOT match the catalog
      final tooBroad = await executor.execute(query: 'Фильмы', locale: locale);
      expect(tooBroad.status, DiscoveryExecutionStatus.unresolved);

      // Tier 3: >=2 meaningful tokens hitting 2 collections -> ambiguous (never picks first!)
      final ambiguous = await executor.execute(
        query: 'Фильмы про',
        locale: locale,
      );
      expect(ambiguous.status, DiscoveryExecutionStatus.ambiguous);
      expect(ambiguous.candidates.map((c) => c.id).toList(), [137, 215]);
      expect(ambiguous.items, isEmpty);

      // Stale cache still returns success (NOT partial!) with stale warning & age metadata
      now = now.add(const Duration(hours: 24));
      final stale = await executor.execute(
        query: 'vampire movies',
        locale: locale,
      );
      expect(stale.status, DiscoveryExecutionStatus.success);
      expect(stale.items.single.id, '215');
      expect(
        stale.warnings,
        contains(CacheOnlyCollectionExecutor.catalogStaleWarning),
      );
      expect(stale.metadata['catalog_cache'], 'stale');
      expect(stale.metadata['catalog_age_seconds'], 86400);
    });

    test('propagates CancelToken cancellation', () async {
      final cache = CollectionCatalogCache()..put(sampleCollections);
      final executor = CacheOnlyCollectionExecutor(cache: cache);
      final token = CancelToken()..cancel('aborted');

      await expectLater(
        () => executor.execute(
          query: 'Фильмы про вампиров',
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

  group('CollectionCatalogRefreshService', () {
    test('populates cache on success and preserves last known good snapshot on failure', () async {
      var shouldFail = false;
      var fetchCalls = 0;
      final cache = CollectionCatalogCache();

      final refresher = CollectionCatalogRefreshService(
        cache: cache,
        fetcher: ({CancelToken? cancelToken}) async {
          fetchCalls++;
          if (shouldFail) {
            throw DioException(
              requestOptions: RequestOptions(path: '/collections/'),
              response: Response(
                requestOptions: RequestOptions(path: '/collections/'),
                statusCode: 503,
              ),
              type: DioExceptionType.badResponse,
            );
          }
          return sampleCollections;
        },
      );

      // Initial refresh populates cache
      final first = await refresher.refresh();
      expect(first.succeeded, isTrue);
      expect(first.collectionCount, 3);
      expect(cache.isCold, isFalse);

      // Subsequent failing refresh preserves previous snapshot untouched
      shouldFail = true;
      final second = await refresher.refresh();
      expect(second.succeeded, isFalse);
      expect(second.preservedPreviousSnapshot, isTrue);
      expect(second.errorCode, 'http_503');
      expect(second.collectionCount, 3);
      expect(cache.snapshot!.collections.length, 3);

      // Running CacheOnlyCollectionExecutor triggers ZERO additional fetches
      final executor = CacheOnlyCollectionExecutor(cache: cache);
      final match = await executor.execute(
        query: 'Новогодние мультфильмы',
        locale: locale,
      );
      expect(match.status, DiscoveryExecutionStatus.success);
      expect(match.items.single.id, '138');
      expect(fetchCalls, 2);
    });

    test(
      'coalesces concurrent refresh calls via single-flight guard (C5-03)',
      () async {
        var fetchCalls = 0;
        final cache = CollectionCatalogCache();
        final refresher = CollectionCatalogRefreshService(
          cache: cache,
          fetcher: ({CancelToken? cancelToken}) async {
            fetchCalls++;
            await Future<void>.delayed(const Duration(milliseconds: 25));
            return sampleCollections;
          },
        );

        final results = await Future.wait([
          refresher.refresh(),
          refresher.refresh(),
          refresher.refresh(),
        ]);

        expect(fetchCalls, 1);
        expect(
          results.every((r) => r.succeeded && r.collectionCount == 3),
          isTrue,
        );
      },
    );
  });
}
