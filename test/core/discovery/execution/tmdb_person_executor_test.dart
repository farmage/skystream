import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_person_executor.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';

class _FakePersonAdapter implements HttpClientAdapter {
  _FakePersonAdapter(this.handler);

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
    queryLanguage: 'de',
    metadataLanguage: 'de-DE',
  );

  Map<String, dynamic> sampleCreditsPayload() => {
    'cast': [
      {
        'id': 27205,
        'media_type': 'movie',
        'title': 'Inception',
        'release_date': '2010-07-16',
        'vote_average': 8.4,
        'vote_count': 35000,
        'popularity': 95.0,
        'poster_path': '/inception.jpg',
      },
      {
        // Same numeric ID 27205 as TV series -> MUST be kept alongside movie 27205!
        'id': 27205,
        'media_type': 'tv',
        'name': 'TV Show Sharing Numeric ID',
        'first_air_date': '',
        'vote_average': 7.5,
        'vote_count': 400,
        'popularity': 40.0,
      },
      {
        // Invalid entry with id=0 -> must be skipped
        'id': 0,
        'media_type': 'movie',
        'title': 'Bogus Zero ID',
        'release_date': '2020-01-01',
        'popularity': 999.0,
      },
      {
        // Missing ID -> must be skipped
        'media_type': 'movie',
        'title': 'Bogus Null ID',
      },
    ],
    'crew': [
      {
        // Same movie 27205 also in crew as Director -> must deduplicate for PersonRole.any!
        'id': 27205,
        'media_type': 'movie',
        'title': 'Inception',
        'release_date': '2010-07-16',
        'job': 'Director',
        'department': 'Directing',
        'vote_average': 8.4,
        'vote_count': 35000,
        'popularity': 95.0,
      },
      {
        'id': 157336,
        'media_type': 'movie',
        'title': 'Interstellar',
        'release_date': '2014-11-05',
        'job': 'Director',
        'department': 'Directing',
        'vote_average': 8.4,
        'vote_count': 34000,
        'popularity': 120.0,
      },
      {
        'id': 49026,
        'media_type': 'movie',
        'title': 'The Dark Knight Rises',
        'release_date': '2012-07-17',
        'job': 'Screenplay',
        'department': 'Writing',
        'vote_average': 7.8,
        'vote_count': 22000,
        'popularity': 80.0,
      },
      {
        'id': 1396,
        'media_type': 'tv',
        'name': 'Some Written Series',
        'first_air_date': '2018-03-01',
        'job': 'Writer',
        'department': 'Writing',
        'vote_average': 8.1,
        'vote_count': 1200,
        'popularity': 60.0,
      },
      {
        // Producer in Production department must NOT match director or writer
        'id': 999001,
        'media_type': 'movie',
        'title': 'Produced Only Film',
        'release_date': '2019-01-01',
        'job': 'Executive Producer',
        'department': 'Production',
        'popularity': 50.0,
      },
    ],
  };

  group('TmdbHttpPersonExecutor person resolution', () {
    test(
      'resolves a single exact person match via name or original_name',
      () async {
        final requestedPaths = <String>[];
        final dio = Dio()
          ..httpClientAdapter = _FakePersonAdapter((options) {
            requestedPaths.add(options.path);
            expect(options.queryParameters['language'], 'de-DE');
            if (options.path == '/search/person') {
              return _json({
                'results': [
                  {
                    'id': 525,
                    'name': 'Кристофер Нолан',
                    'original_name': 'Christopher Nolan',
                    'known_for_department': 'Directing',
                    'popularity': 42.5,
                    'profile_path': '/nolan.jpg',
                  },
                ],
              });
            }
            if (options.path == '/person/525/combined_credits') {
              return _json(sampleCreditsPayload());
            }
            return _json({}, statusCode: 404);
          });

        final executor = TmdbHttpPersonExecutor(
          dio: dio,
          apiKeyProvider: () => 'test-key',
        );

        final result = await executor.execute(
          personName: 'Christopher Nolan',
          role: PersonRole.director,
          target: MediaTarget.movie,
          locale: locale,
        );

        expect(result.status, DiscoveryExecutionStatus.success);
        expect(requestedPaths, [
          '/search/person',
          '/person/525/combined_credits',
        ]);
        expect(result.items.map((i) => i.tmdbId).toList(), [157336, 27205]);
        expect(result.items[0].year, 2014);
        expect(result.items[0].url, 'tmdb://movie/157336');
      },
    );

    test('does NOT auto-resolve a single irrelevant person result', () async {
      final requestedPaths = <String>[];
      final dio = Dio()
        ..httpClientAdapter = _FakePersonAdapter((options) {
          requestedPaths.add(options.path);
          return _json({
            'results': [
              {
                'id': 777,
                'name': 'Completely Different Person',
                'original_name': 'Completely Different Person',
              },
            ],
          });
        });

      final result =
          await TmdbHttpPersonExecutor(
            dio: dio,
            apiKeyProvider: () => 'test-key',
          ).execute(
            personName: 'Tom Hardy',
            role: PersonRole.actor,
            target: MediaTarget.both,
            locale: locale,
          );

      expect(result.status, DiscoveryExecutionStatus.unresolved);
      expect(requestedPaths, ['/search/person']);
    });

    test(
      'returns ambiguous when multiple persons share the same name',
      () async {
        final dio = Dio()
          ..httpClientAdapter = _FakePersonAdapter((options) {
            return _json({
              'results': [
                {
                  'id': 16828,
                  'name': 'Chris Evans',
                  'original_name': 'Chris Evans',
                  'popularity': 50.0,
                },
                {
                  'id': 98765,
                  'name': 'Chris Evans',
                  'original_name': 'Chris Evans',
                  'popularity': 12.0,
                },
              ],
            });
          });

        final result =
            await TmdbHttpPersonExecutor(
              dio: dio,
              apiKeyProvider: () => 'test-key',
            ).execute(
              personName: 'Chris Evans',
              role: PersonRole.actor,
              target: MediaTarget.movie,
              locale: locale,
            );

        expect(result.status, DiscoveryExecutionStatus.ambiguous);
        expect(result.candidates.map((c) => c.id).toList(), [16828, 98765]);
        expect(result.items, isEmpty);
      },
    );
  });

  group('TmdbHttpPersonExecutor role, media target, deduplication, and limits', () {
    TmdbHttpPersonExecutor makeExecutor({int maxResults = 40}) {
      final dio = Dio()
        ..httpClientAdapter = _FakePersonAdapter((options) {
          if (options.path == '/search/person') {
            return _json({
              'results': [
                {'id': 525, 'name': 'Christopher Nolan'},
              ],
            });
          }
          if (options.path == '/person/525/combined_credits') {
            return _json(sampleCreditsPayload());
          }
          return _json({}, statusCode: 404);
        });
      return TmdbHttpPersonExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
        maxResults: maxResults,
      );
    }

    test('filters actor (cast only), director (job==Director), writer (department==Writing), and creator warning', () async {
      final exec = makeExecutor();

      // Actor: cast only (movie 27205 + tv 27205; zero/null IDs skipped)
      final actorBoth = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.actor,
        target: MediaTarget.both,
        locale: locale,
      );
      expect(actorBoth.status, DiscoveryExecutionStatus.success);
      expect(actorBoth.items.length, 2);
      expect(actorBoth.items[0].contentType, MultimediaContentType.movie);
      expect(actorBoth.items[0].tmdbId, 27205);
      expect(actorBoth.items[1].contentType, MultimediaContentType.series);
      expect(actorBoth.items[1].tmdbId, 27205);
      expect(
        actorBoth.items[1].year,
        isNull,
      ); // missing first_air_date preserved

      // Director: crew job == Director only
      final director = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.director,
        target: MediaTarget.both,
        locale: locale,
      );
      expect(director.status, DiscoveryExecutionStatus.success);
      expect(director.items.map((i) => i.tmdbId).toList(), [157336, 27205]);

      // Writer: department == Writing (movie 49026 + tv 1396)
      final writerMovie = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.writer,
        target: MediaTarget.movie,
        locale: locale,
      );
      expect(writerMovie.items.map((i) => i.tmdbId).toList(), [49026]);

      final writerTv = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.writer,
        target: MediaTarget.tv,
        locale: locale,
      );
      expect(writerTv.items.map((i) => i.tmdbId).toList(), [1396]);

      // Creator: never equated to Director or full crew; emits explicit warning
      final creator = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.creator,
        target: MediaTarget.tv,
        locale: locale,
      );
      expect(creator.status, DiscoveryExecutionStatus.empty);
      expect(
        creator.warnings,
        contains(TmdbHttpPersonExecutor.creatorRoleUnsupportedWarning),
      );
    });

    test('deduplicates same (contentType, tmdbId) across cast and crew while keeping movie+tv with same ID and honors maxResults', () async {
      final exec = makeExecutor(maxResults: 3);

      final anyBoth = await exec.execute(
        personName: 'Christopher Nolan',
        role: PersonRole.any,
        target: MediaTarget.both,
        locale: locale,
      );
      expect(anyBoth.status, DiscoveryExecutionStatus.success);
      // Capped at maxResults = 3 (Interstellar 120, Inception 95 [deduped], Dark Knight Rises 80)
      expect(anyBoth.items.length, 3);
      expect(anyBoth.items.map((i) => i.tmdbId).toList(), [
        157336,
        27205,
        49026,
      ]);

      final uncapped = await makeExecutor().execute(
        personName: 'Christopher Nolan',
        role: PersonRole.any,
        target: MediaTarget.both,
        locale: locale,
      );
      // Movie 27205 appears once (deduped between cast & crew), TV 27205 kept separately
      final movie27205Count = uncapped.items
          .where(
            (i) =>
                i.tmdbId == 27205 &&
                i.contentType == MultimediaContentType.movie,
          )
          .length;
      final tv27205Count = uncapped.items
          .where(
            (i) =>
                i.tmdbId == 27205 &&
                i.contentType == MultimediaContentType.series,
          )
          .length;
      expect(movie27205Count, 1);
      expect(tv27205Count, 1);
    });
  });

  group(
    'TmdbHttpPersonExecutor error, empty, unresolved, and cancellation states',
    () {
      test('distinguishes missing key, empty credits, unresolved person, HTTP 503, and CancelToken', () async {
        // Missing API key -> failed
        final noKey =
            await TmdbHttpPersonExecutor(
              dio: Dio(),
              apiKeyProvider: () => '',
            ).execute(
              personName: 'Tom Hardy',
              role: PersonRole.actor,
              target: MediaTarget.movie,
              locale: locale,
            );
        expect(noKey.status, DiscoveryExecutionStatus.failed);
        expect(noKey.errorCode, 'tmdb_api_key_missing');

        // Person found, zero credits -> empty
        final emptyCreditsDio = Dio()
          ..httpClientAdapter = _FakePersonAdapter((options) {
            if (options.path == '/search/person') {
              return _json({
                'results': [
                  {'id': 50, 'name': 'Newcomer Actor'},
                ],
              });
            }
            return _json({'cast': <Object>[], 'crew': <Object>[]});
          });
        final emptyRes =
            await TmdbHttpPersonExecutor(
              dio: emptyCreditsDio,
              apiKeyProvider: () => 'k',
            ).execute(
              personName: 'Newcomer Actor',
              role: PersonRole.actor,
              target: MediaTarget.both,
              locale: locale,
            );
        expect(emptyRes.status, DiscoveryExecutionStatus.empty);

        // Person not found -> unresolved
        final noneDio = Dio()
          ..httpClientAdapter = _FakePersonAdapter(
            (_) => _json({'results': <Object>[]}),
          );
        final unres =
            await TmdbHttpPersonExecutor(
              dio: noneDio,
              apiKeyProvider: () => 'k',
            ).execute(
              personName: 'Nobody Here',
              role: PersonRole.actor,
              target: MediaTarget.both,
              locale: locale,
            );
        expect(unres.status, DiscoveryExecutionStatus.unresolved);

        // HTTP 503 -> failed
        final errDio = Dio()
          ..httpClientAdapter = _FakePersonAdapter(
            (_) => _json({'status_message': 'unavailable'}, statusCode: 503),
          );
        final failed =
            await TmdbHttpPersonExecutor(
              dio: errDio,
              apiKeyProvider: () => 'k',
            ).execute(
              personName: 'Tom Hardy',
              role: PersonRole.actor,
              target: MediaTarget.movie,
              locale: locale,
            );
        expect(failed.status, DiscoveryExecutionStatus.failed);
        expect(failed.errorCode, 'http_503');

        // CancelToken -> propagates DioException cancel
        final token = CancelToken()..cancel('aborted');
        await expectLater(
          () => TmdbHttpPersonExecutor(dio: noneDio, apiKeyProvider: () => 'k')
              .execute(
                personName: 'Tom Hardy',
                role: PersonRole.actor,
                target: MediaTarget.movie,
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
    },
  );
}
