import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_franchise_executor.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';

class _FakeTmdbAdapter implements HttpClientAdapter {
  _FakeTmdbAdapter(this.handler);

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

ResponseBody _jsonResponse(Map<String, dynamic> data, {int statusCode = 200}) {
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

  group('Execution contracts invariants', () {
    test('EntityResolution enforces resolved, ambiguous (>=2), and unresolved invariants', () {
      final resolved = EntityResolution.resolved(42);
      expect(resolved.isResolved, isTrue);
      expect(resolved.resolved, 42);
      expect(resolved.candidates, isEmpty);

      const c1 = EntityCandidate(id: 1, entityType: 'collection', name: 'A');
      const c2 = EntityCandidate(id: 2, entityType: 'collection', name: 'B');
      final amb = EntityResolution<int>.ambiguous(const [c1, c2]);
      expect(amb.isAmbiguous, isTrue);
      expect(amb.resolved, isNull);
      expect(amb.candidates, [c1, c2]);

      expect(
        () => EntityResolution<int>.ambiguous(const [c1]),
        throwsArgumentError,
      );

      final unres = EntityResolution<int>.unresolved();
      expect(unres.isUnresolved, isTrue);
      expect(unres.resolved, isNull);
      expect(unres.candidates, isEmpty);
    });

    test(
      'DiscoveryExecutionResult.ambiguous requires at least 2 candidates',
      () {
        const c1 = EntityCandidate(
          id: 1,
          entityType: 'collection',
          name: 'Only',
        );
        expect(
          () => DiscoveryExecutionResult<MultimediaItem>.ambiguous(const [c1]),
          throwsArgumentError,
        );
      },
    );
  });

  group('TmdbHttpFranchiseExecutor', () {
    test('resolves official TMDB collection, deduplicates, sorts by release date, preserves missing dates', () async {
      final requestedPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          requestedPaths.add(options.path);
          expect(options.queryParameters['language'], 'es-ES');
          expect(options.queryParameters['api_key'], 'test-key');

          if (options.path == '/search/collection') {
            return _jsonResponse({
              'results': [
                {
                  'id': 1570,
                  'name': 'Jungla de cristal - Colección',
                  'original_name': 'Die Hard Collection',
                  'poster_path': '/diehard_col.jpg',
                },
              ],
            });
          }
          if (options.path == '/collection/1570') {
            return _jsonResponse({
              'id': 1570,
              'name': 'Jungla de cristal - Colección',
              'parts': [
                {
                  'id': 1573,
                  'title': 'La jungla 2: Alerta roja',
                  'release_date': '1990-07-02',
                  'vote_average': 7.0,
                  'poster_path': '/dh2.jpg',
                },
                {
                  'id': 999999,
                  'title': 'Die Hard Untitled',
                  'release_date': '',
                  'vote_average': 0.0,
                },
                {
                  'id': 562,
                  'title': 'La jungla de cristal',
                  'release_date': '1988-07-15',
                  'vote_average': 7.8,
                  'poster_path': '/dh1.jpg',
                },
                {
                  'id': 562,
                  'title': 'La jungla de cristal (dup)',
                  'release_date': '1988-07-15',
                  'vote_average': 7.8,
                },
                {
                  'id': 0,
                  'title': 'Invalid Entry',
                  'release_date': '1987-01-01',
                },
              ],
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final executor = TmdbHttpFranchiseExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );

      final result = await executor.execute(
        franchiseName: 'Die Hard',
        locale: esLocale,
      );

      expect(result.status, DiscoveryExecutionStatus.success);
      expect(result.isInferred, isFalse);
      expect(requestedPaths, ['/search/collection', '/collection/1570']);
      expect(result.items.map((i) => i.tmdbId).toList(), [562, 1573, 999999]);
      expect(result.items[0].year, 1988);
      expect(result.items[1].year, 1990);
      expect(result.items[2].year, isNull);
      expect(result.items[0].url, 'tmdb://movie/562');
    });

    test('disambiguates exact collection title match and returns ambiguous when multiple match indistinctly', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            final q = options.queryParameters['query'] as String;
            if (q == 'Matrix') {
              return _jsonResponse({
                'results': [
                  {'id': 2344, 'name': 'The Matrix Collection'},
                  {'id': 9001, 'name': 'Matrix Animated Shorts Collection'},
                ],
              });
            }
            return _jsonResponse({
              'results': [
                {'id': 1570, 'name': 'Die Hard Collection'},
                {'id': 8888, 'name': 'Die Hard Parody Collection'},
              ],
            });
          }
          if (options.path == '/collection/1570') {
            return _jsonResponse({
              'parts': [
                {'id': 562, 'title': 'Die Hard', 'release_date': '1988-07-15'},
              ],
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final executor = TmdbHttpFranchiseExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );

      final exact = await executor.execute(
        franchiseName: 'Die Hard',
        locale: esLocale,
      );
      expect(exact.status, DiscoveryExecutionStatus.success);
      expect(exact.items.single.tmdbId, 562);

      final ambiguous = await executor.execute(
        franchiseName: 'Matrix',
        locale: esLocale,
      );
      expect(ambiguous.status, DiscoveryExecutionStatus.ambiguous);
      expect(ambiguous.candidates.length, 2);
      expect(ambiguous.items, isEmpty);
    });

    test(
      'does NOT auto-resolve a single non-exact collection result (C3.2-01)',
      () async {
        final requestedPaths = <String>[];
        final dio = Dio()
          ..httpClientAdapter = _FakeTmdbAdapter((options) {
            requestedPaths.add(options.path);
            if (options.path == '/search/collection') {
              // Single partial/unrelated collection — must NOT be blindly accepted
              return _jsonResponse({
                'results': [
                  {'id': 9001, 'name': 'Matrix Animated Shorts Collection'},
                ],
              });
            }
            if (options.path == '/search/movie') {
              return _jsonResponse({'results': <Object>[]});
            }
            return _jsonResponse({}, statusCode: 404);
          });

        final result = await TmdbHttpFranchiseExecutor(
          dio: dio,
          apiKeyProvider: () => 'test-key',
        ).execute(franchiseName: 'Matrix', locale: esLocale);

        expect(result.status, DiscoveryExecutionStatus.unresolved);
        expect(requestedPaths, ['/search/collection', '/search/movie']);
      },
    );

    test('rejects unrelated substring matches in inferred fallback (C3.2-02) and handles partial detail vs final collection errors (C3.2-03)', () async {
      // C3.2-02: "Star" must not match "Darkstar" or "Superstar"
      final subDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({'results': <Object>[]});
          }
          if (options.path == '/search/movie') {
            return _jsonResponse({
              'results': [
                {'id': 401, 'title': 'Darkstar', 'release_date': '2020-01-01'},
                {'id': 402, 'title': 'Superstar', 'release_date': '2021-01-01'},
              ],
            });
          }
          return _jsonResponse({'belongs_to_collection': null});
        });
      final subRes = await TmdbHttpFranchiseExecutor(
        dio: subDio,
        apiKeyProvider: () => 'test-key',
      ).execute(franchiseName: 'Star', locale: esLocale);
      expect(subRes.status, DiscoveryExecutionStatus.unresolved);

      // C3.2-03a: one detail lookup fails (HTTP 500), second succeeds with official collection -> success + warning
      final partialErrDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({'results': <Object>[]});
          }
          if (options.path == '/search/movie') {
            return _jsonResponse({
              'results': [
                {'id': 501, 'title': 'Saga 1'},
                {'id': 502, 'title': 'Saga 2'},
              ],
            });
          }
          if (options.path == '/movie/501') {
            return _jsonResponse({}, statusCode: 500);
          }
          if (options.path == '/movie/502') {
            return _jsonResponse({
              'id': 502,
              'belongs_to_collection': {'id': 99, 'name': 'Saga Collection'},
            });
          }
          if (options.path == '/collection/99') {
            return _jsonResponse({
              'parts': [
                {'id': 501, 'title': 'Saga 1', 'release_date': '2018-01-01'},
              ],
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });
      final partialOk = await TmdbHttpFranchiseExecutor(
        dio: partialErrDio,
        apiKeyProvider: () => 'test-key',
      ).execute(franchiseName: 'Saga', locale: esLocale);
      expect(partialOk.status, DiscoveryExecutionStatus.success);
      expect(partialOk.warnings, contains('fallback_movie_detail_failed:501'));

      // C3.2-03b: final /collection/{id} returns HTTP 502 -> failed
      final colErrDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({
              'results': [
                {'id': 99, 'name': 'Saga Collection'},
              ],
            });
          }
          return _jsonResponse({}, statusCode: 502);
        });
      final colFail = await TmdbHttpFranchiseExecutor(
        dio: colErrDio,
        apiKeyProvider: () => 'test-key',
      ).execute(franchiseName: 'Saga', locale: esLocale);
      expect(colFail.status, DiscoveryExecutionStatus.failed);
      expect(colFail.errorCode, 'http_502');
    });

    test('executes bounded /search/movie -> /movie/{id} fallback when /search/collection is empty', () async {
      final detailCalls = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({'results': <Object>[]});
          }
          if (options.path == '/search/movie') {
            return _jsonResponse({
              'results': [
                for (var i = 1; i <= 6; i++)
                  {'id': 100 + i, 'title': 'Yolki $i'},
              ],
            });
          }
          if (options.path.startsWith('/movie/')) {
            detailCalls.add(options.path);
            return _jsonResponse({
              'id': int.parse(options.path.split('/').last),
              'belongs_to_collection': {
                'id': 333001,
                'name': 'Ёлки (Коллекция)',
                'poster_path': '/yolki.jpg',
              },
            });
          }
          if (options.path == '/collection/333001') {
            return _jsonResponse({
              'parts': [
                {'id': 102, 'title': 'Ёлки 2', 'release_date': '2011-12-15'},
                {'id': 101, 'title': 'Ёлки', 'release_date': '2010-12-16'},
              ],
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final executor = TmdbHttpFranchiseExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
        maxFallbackMovieDetails: 3,
      );

      final result = await executor.execute(
        franchiseName: 'Ёлки',
        locale: esLocale,
      );

      expect(detailCalls.length, 3);
      expect(result.status, DiscoveryExecutionStatus.success);
      expect(result.warnings, contains('resolved_via_movie_fallback'));
      expect(result.items.map((i) => i.tmdbId).toList(), [101, 102]);
    });

    test('returns ambiguous when bounded movie fallback finds multiple distinct collections', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({'results': <Object>[]});
          }
          if (options.path == '/search/movie') {
            return _jsonResponse({
              'results': [
                {'id': 201, 'title': 'Saga Alpha'},
                {'id': 202, 'title': 'Saga Beta'},
              ],
            });
          }
          if (options.path == '/movie/201') {
            return _jsonResponse({
              'id': 201,
              'belongs_to_collection': {'id': 11, 'name': 'Alpha Collection'},
            });
          }
          if (options.path == '/movie/202') {
            return _jsonResponse({
              'id': 202,
              'belongs_to_collection': {'id': 22, 'name': 'Beta Collection'},
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final executor = TmdbHttpFranchiseExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );

      final result = await executor.execute(
        franchiseName: 'Saga',
        locale: esLocale,
      );

      expect(result.status, DiscoveryExecutionStatus.ambiguous);
      expect(result.candidates.map((c) => c.id).toList(), [11, 22]);
    });

    test('marks movie-only fallback without official TMDB collection as partial + inferred', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({'results': <Object>[]});
          }
          if (options.path == '/search/movie') {
            return _jsonResponse({
              'results': [
                {
                  'id': 302,
                  'title': 'Neon Quest 2',
                  'release_date': '2024-05-01',
                },
                {
                  'id': 301,
                  'title': 'Neon Quest',
                  'release_date': '2021-03-10',
                },
              ],
            });
          }
          if (options.path.startsWith('/movie/')) {
            return _jsonResponse({
              'id': int.parse(options.path.split('/').last),
              'belongs_to_collection': null,
            });
          }
          return _jsonResponse({}, statusCode: 404);
        });

      final executor = TmdbHttpFranchiseExecutor(
        dio: dio,
        apiKeyProvider: () => 'test-key',
      );

      final result = await executor.execute(
        franchiseName: 'Neon Quest',
        locale: esLocale,
      );

      expect(result.status, DiscoveryExecutionStatus.partial);
      expect(result.isInferred, isTrue);
      expect(
        result.warnings,
        contains('inferred_franchise_without_tmdb_collection'),
      );
      expect(result.items.map((i) => i.tmdbId).toList(), [301, 302]);
    });

    test('distinguishes empty, unresolved, failed (HTTP 503 / missing key), and rethrows cancellation', () async {
      final noKeyExec = TmdbHttpFranchiseExecutor(
        dio: Dio(),
        apiKeyProvider: () => '',
      );
      final noKeyRes = await noKeyExec.execute(
        franchiseName: 'Dune',
        locale: esLocale,
      );
      expect(noKeyRes.status, DiscoveryExecutionStatus.failed);
      expect(noKeyRes.errorCode, 'tmdb_api_key_missing');

      final emptyColDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter((options) {
          if (options.path == '/search/collection') {
            return _jsonResponse({
              'results': [
                {'id': 77, 'name': 'Empty Collection'},
              ],
            });
          }
          return _jsonResponse({'id': 77, 'parts': <Object>[]});
        });
      final emptyRes = await TmdbHttpFranchiseExecutor(
        dio: emptyColDio,
        apiKeyProvider: () => 'k',
      ).execute(franchiseName: 'Empty', locale: esLocale);
      expect(emptyRes.status, DiscoveryExecutionStatus.empty);

      final noneDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter(
          (_) => _jsonResponse({'results': <Object>[]}),
        );
      final unres = await TmdbHttpFranchiseExecutor(
        dio: noneDio,
        apiKeyProvider: () => 'k',
      ).execute(franchiseName: 'Nonexistent Saga', locale: esLocale);
      expect(unres.status, DiscoveryExecutionStatus.unresolved);

      final errDio = Dio()
        ..httpClientAdapter = _FakeTmdbAdapter(
          (_) => _jsonResponse({'status_message': 'down'}, statusCode: 503),
        );
      final failed = await TmdbHttpFranchiseExecutor(
        dio: errDio,
        apiKeyProvider: () => 'k',
      ).execute(franchiseName: 'Die Hard', locale: esLocale);
      expect(failed.status, DiscoveryExecutionStatus.failed);
      expect(failed.errorCode, 'http_503');

      final token = CancelToken()..cancel('user aborted');
      await expectLater(
        () => TmdbHttpFranchiseExecutor(dio: noneDio, apiKeyProvider: () => 'k')
            .execute(
              franchiseName: 'Die Hard',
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
