import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/config/gemini_config.dart';
import 'package:skystream/core/config/tmdb_config.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/gemini_discovery_service.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';

class _FakeCollectionsService extends HdrezkaCollectionsService {
  _FakeCollectionsService(this._items);

  final List<HdrezkaCollection> _items;
  int fetchCalls = 0;

  @override
  Future<List<HdrezkaCollection>> getAllCollections({
    CancelToken? cancelToken,
    bool forceRefresh = false,
  }) async {
    fetchCalls++;
    return _items;
  }
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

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

ResponseBody _geminiPlan(Map<String, dynamic> plan) => _json({
  'candidates': [
    {
      'content': {
        'parts': [
          {'text': jsonEncode(plan)},
        ],
      },
    },
  ],
});

void main() {
  setUp(() {
    GeminiConfig.setUserApiKey('test-gemini-key');
    TmdbConfig.setUserApiKey('test-tmdb-key');
  });

  tearDown(() {
    GeminiConfig.setUserApiKey('');
    TmdbConfig.setUserApiKey('');
  });

  group('GeminiDiscoveryService prefix helpers', () {
    test('detects and strips explicit ?, ai:, and gemini: prefixes', () {
      expect(GeminiDiscoveryService.hasExplicitPrefix('? Dune'), isTrue);
      expect(GeminiDiscoveryService.hasExplicitPrefix('ai: sci-fi'), isTrue);
      expect(
        GeminiDiscoveryService.hasExplicitPrefix('GEMINI: comedies'),
        isTrue,
      );
      expect(GeminiDiscoveryService.hasExplicitPrefix('Dune'), isFalse);

      expect(GeminiDiscoveryService.stripExplicitPrefix('? Dune'), 'Dune');
      expect(
        GeminiDiscoveryService.stripExplicitPrefix('ai:  sci-fi'),
        'sci-fi',
      );
      expect(
        GeminiDiscoveryService.stripExplicitPrefix('gemini: comedies'),
        'comedies',
      );
    });
  });

  group('GeminiDiscoveryService C7 Facade integration', () {
    test('delegates bare titleSearch without calling TMDB or HDRezka, and executes explicit ? prefix', () async {
      final tmdbPaths = <String>[];
      final geminiDio = Dio()
        ..httpClientAdapter = _FakeAdapter(
          (_) => _geminiPlan({
            'schema_version': 1,
            'intent': 'title_search',
            'target': 'movie',
            'session_operation': 'new',
            'detected_query_language': 'en',
            'summary': 'Title lookup for Dune',
            'clear_fields': <String>[],
            'entity': {'title': 'Dune'},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          }),
        );
      final tmdbDio = Dio()
        ..httpClientAdapter = _FakeAdapter((options) {
          tmdbPaths.add(options.path);
          return _json({
            'results': [
              {
                'id': 438631,
                'title': 'Dune',
                'release_date': '2021-09-15',
                'vote_average': 7.8,
                'popularity': 100.0,
              },
            ],
          });
        });
      final collections = _FakeCollectionsService(const []);

      final service = GeminiDiscoveryService(
        dio: geminiDio,
        tmdbDio: tmdbDio,
        collectionsService: collections,
      );

      // 1. Bare title "Dune" -> delegated (isDiscovery=false, 0 TMDB calls, 0 HDRezka calls!)
      final bare = await service.discover('Dune');
      expect(bare.isDiscovery, isFalse);
      expect(bare.items, isEmpty);
      expect(tmdbPaths, isEmpty);
      expect(collections.fetchCalls, 0);
      expect(service.turnCount, 0);

      // 2. Explicit "? Dune" -> executed via TmdbTitleSearchExecutor!
      final explicit = await service.discover('? Dune');
      expect(explicit.isDiscovery, isTrue);
      expect(explicit.items.single.tmdbId, 438631);
      expect(explicit.items.single.provider, 'gemini_ai');
      expect(explicit.items.single.source, 'gemini_ai');
      expect(tmdbPaths, ['/search/movie']);
      expect(collections.fetchCalls, 0);
      expect(service.turnCount, 1);
    });

    test('supports multi-turn NEW -> PATCH follow-up with single scoped SessionManager and clearHistory()', () async {
      var geminiCall = 0;
      final tmdbCaptured = <Map<String, dynamic>>[];

      final geminiDio = Dio()
        ..httpClientAdapter = _FakeAdapter((options) {
          final current = geminiCall++;
          if (current == 0) {
            // Turn 1: Spanish filter search (2024 Sci-Fi movies)
            return _geminiPlan({
              'schema_version': 1,
              'intent': 'filter_search',
              'target': 'movie',
              'session_operation': 'new',
              'detected_query_language': 'es',
              'summary': 'Ciencia ficción de 2024',
              'clear_fields': <String>[],
              'entity': <String, Object?>{},
              'filters': {
                'genre_concepts': ['science_fiction'],
                'genre_mode': 'all',
                'year_from': 2024,
                'year_to': 2024,
              },
              'recommendation': <String, Object?>{},
              'needs_clarification': false,
            });
          }
          // Turn 2: Follow-up PATCH switching target to TV and raising min rating
          return _geminiPlan({
            'schema_version': 1,
            'intent': 'follow_up',
            'target': 'tv',
            'session_operation': 'patch',
            'detected_query_language': 'es',
            'summary': 'Solo series de ciencia ficción de 2024 con nota 8+',
            'clear_fields': <String>[],
            'entity': <String, Object?>{},
            'filters': {'minimum_rating': 8.0},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          });
        });

      final tmdbDio = Dio()
        ..httpClientAdapter = _FakeAdapter((options) {
          tmdbCaptured.add({'path': options.path, ...options.queryParameters});
          if (options.path == '/discover/movie') {
            return _json({
              'results': [
                {
                  'id': 693134,
                  'title': 'Dune: Parte Dos',
                  'release_date': '2024-02-27',
                  'vote_average': 8.2,
                  'popularity': 150.0,
                },
              ],
            });
          }
          return _json({
            'results': [
              {
                'id': 106379,
                'name': 'Fallout',
                'first_air_date': '2024-04-10',
                'vote_average': 8.3,
                'popularity': 160.0,
              },
            ],
          });
        });

      final service = GeminiDiscoveryService(dio: geminiDio, tmdbDio: tmdbDio);

      // Turn 1
      final r1 = await service.discover(
        'Películas de ciencia ficción de 2024',
        locale: const DiscoveryLocale(
          uiLocale: 'en-US',
          queryLanguage: 'en',
          metadataLanguage: 'en-US',
        ),
      );
      expect(r1.isDiscovery, isTrue);
      expect(r1.isFollowUp, isFalse);
      expect(r1.items.single.tmdbId, 693134);
      expect(service.turnCount, 1);
      expect(service.hasHistory, isTrue);
      // Detected Spanish query language automatically drove TMDB metadataLanguage -> 'es'
      expect(tmdbCaptured[0]['language'], 'es');
      expect(tmdbCaptured[0]['with_genres'], '878');

      // Turn 2 (PATCH preserves science_fiction -> TV 10765 and year 2024!)
      final r2 = await service.discover('Ahora solo series con nota mínima 8');
      expect(r2.isDiscovery, isTrue);
      expect(r2.isFollowUp, isTrue);
      expect(r2.items.single.contentType, MultimediaContentType.series);
      expect(r2.items.single.tmdbId, 106379);
      expect(service.turnCount, 2);
      expect(tmdbCaptured[1]['path'], '/discover/tv');
      expect(tmdbCaptured[1]['with_genres'], '10765');
      expect(tmdbCaptured[1]['first_air_date.gte'], '2024-01-01');
      expect(tmdbCaptured[1]['vote_average.gte'], 8.0);

      // clearHistory resets session cleanly
      service.clearHistory();
      expect(service.turnCount, 0);
      expect(service.hasHistory, isFalse);
      expect(service.lastSummary, isNull);
    });

    test('resolves franchiseSearch via TmdbFranchiseExecutor and lazily refreshes cold HDRezka cache only on collectionSearch', () async {
      var call = 0;
      final geminiDio = Dio()
        ..httpClientAdapter = _FakeAdapter((_) {
          if (call++ == 0) {
            return _geminiPlan({
              'schema_version': 1,
              'intent': 'franchise_search',
              'target': 'movie',
              'session_operation': 'new',
              'detected_query_language': 'ru',
              'summary': 'Вся серия фильмов «Ёлки»',
              'clear_fields': <String>[],
              'entity': {'franchise_name': 'Ёлки'},
              'filters': <String, Object?>{},
              'recommendation': <String, Object?>{},
              'needs_clarification': false,
            });
          }
          return _geminiPlan({
            'schema_version': 1,
            'intent': 'collection_search',
            'target': 'both',
            'session_operation': 'new',
            'detected_query_language': 'ru',
            'summary': 'Новогодняя коллекция HDRezka',
            'clear_fields': <String>[],
            'entity': {'collection_query': 'Фильмы про Новый год и Рождество'},
            'filters': <String, Object?>{},
            'recommendation': <String, Object?>{},
            'needs_clarification': false,
          });
        });

      final tmdbDio = Dio()
        ..httpClientAdapter = _FakeAdapter((options) {
          if (options.path == '/search/collection') {
            return _json({
              'results': [
                {'id': 333001, 'name': 'Ёлки (Коллекция)'},
              ],
            });
          }
          if (options.path == '/collection/333001') {
            return _json({
              'parts': [
                {'id': 102, 'title': 'Ёлки 2', 'release_date': '2011-12-15'},
                {'id': 101, 'title': 'Ёлки', 'release_date': '2010-12-16'},
              ],
            });
          }
          return _json({}, statusCode: 404);
        });

      final collections = _FakeCollectionsService(const [
        HdrezkaCollection(
          id: '137',
          title: 'Фильмы про Новый год и Рождество',
          url: 'https://hdrzk.org/collections/137/',
          coverUrl: 'https://img/137.jpg',
          count: 1173,
        ),
      ]);

      final service = GeminiDiscoveryService(
        dio: geminiDio,
        tmdbDio: tmdbDio,
        collectionsService: collections,
      );

      // Franchise search -> 0 HDRezka calls!
      final franchise = await service.discover('Покажи всю серию Ёлки');
      expect(franchise.isDiscovery, isTrue);
      expect(franchise.items.map((i) => i.tmdbId).toList(), [101, 102]);
      expect(collections.fetchCalls, 0);

      // Explicit background warmCollectionCache() populates cache once; search
      // itself never triggers HDRezka network I/O (D1 invariant).
      final warm = await service.warmCollectionCache();
      expect(warm?.succeeded, isTrue);
      expect(collections.fetchCalls, 1);

      final colRes = await service.discover('коллекция фильмов про Новый год');
      expect(colRes.isDiscovery, isTrue);
      expect(colRes.collections.single.id, '137');
      expect(collections.fetchCalls, 1);
    });

    test('handles Gemini outage gracefully without touching normal search or corrupting session', () async {
      final failingGeminiDio = Dio()
        ..httpClientAdapter = _FakeAdapter((_) => _json({}, statusCode: 503));
      final service = GeminiDiscoveryService(
        dio: failingGeminiDio,
        tmdbDio: Dio(),
      );

      final result = await service.discover('recommend comedies');
      expect(result.isDiscovery, isFalse);
      expect(result.items, isEmpty);
      expect(result.errorCode, 'http_503');
      expect(service.turnCount, 0);
    });
  });
}
