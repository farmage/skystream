import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/features/home/data/home_hero_backdrop_enricher.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  int requestCount = 0;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requestCount++;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonBody(Map<String, dynamic> data, {int status = 200}) {
  return ResponseBody.fromString(
    jsonEncode(data),
    status,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );
}

ResponseBody _emptyBody({int status = 200, String contentType = 'image/jpeg'}) {
  return ResponseBody.fromBytes(
    const [],
    status,
    headers: {
      Headers.contentTypeHeader: [contentType],
    },
  );
}

void main() {
  group('HomeHeroBackdropEnricher helpers', () {
    test('candidateQueriesForTitle splits slash aliases and strips parens', () {
      expect(
        HomeHeroBackdropEnricher.candidateQueriesForTitle(
          'Гангстерленд / МобЛенд (2025)',
        ),
        ['Гангстерленд', 'МобЛенд', 'Гангстерленд / МобЛенд'],
      );
      expect(
        HomeHeroBackdropEnricher.candidateQueriesForTitle(
          'Интерстеллар (2014)',
        ),
        ['Интерстеллар'],
      );
    });

    test('needsBackdrop detects missing or poster-duplicate banners', () {
      final noBanner = MultimediaItem(
        title: 'Test',
        url: 'https://hdrzk.org/1',
        posterUrl: 'https://hdrzk.org/p.jpg',
      );
      final sameAsPoster = noBanner.copyWith(bannerUrl: noBanner.posterUrl);
      final dedicated = noBanner.copyWith(
        bannerUrl: 'https://images.metahub.space/background/large/tt0816692/img',
      );

      expect(HomeHeroBackdropEnricher.needsBackdrop(noBanner), isTrue);
      expect(HomeHeroBackdropEnricher.needsBackdrop(sameAsPoster), isTrue);
      expect(HomeHeroBackdropEnricher.needsBackdrop(dedicated), isFalse);
    });

    test('pickBestCinemetaImdbId prefers matching year', () {
      final metas = [
        {'id': 'tt0111301', 'name': 'Street Fighter', 'releaseInfo': '1994'},
        {'id': 'tt31956415', 'name': 'Street Fighter', 'releaseInfo': '2026'},
      ];
      expect(
        HomeHeroBackdropEnricher.pickBestCinemetaImdbId(metas, year: 2026),
        'tt31956415',
      );
      expect(
        HomeHeroBackdropEnricher.pickBestCinemetaImdbId(metas, year: 1994),
        'tt0111301',
      );
    });

    test('pickBestImdbSuggestId matches media type, year, and skips games', () {
      final items = [
        {'id': 'tt9999991', 'l': 'MobLand Game', 'qid': 'videoGame', 'y': 2025},
        {'id': 'tt1111111', 'l': 'MobLand', 'qid': 'movie', 'y': 2023},
        {'id': 'tt31510819', 'l': 'MobLand', 'qid': 'tvSeries', 'y': 2025},
      ];
      expect(
        HomeHeroBackdropEnricher.pickBestImdbSuggestId(
          items,
          wantSeries: true,
          year: 2025,
        ),
        'tt31510819',
      );
    });
  });

  group('HomeHeroBackdropEnricher.enrichHeroItems', () {
    test('resolves via Cinemeta -> MetaHub and caches result', () async {
      final adapter = _StubAdapter((req) async {
        final url = req.uri.toString();
        if (url.contains('v3-cinemeta.strem.io/catalog/movie/top/search=')) {
          return _jsonBody({
            'metas': [
              {
                'id': 'tt0816692',
                'name': 'Interstellar',
                'releaseInfo': '2014',
              },
            ],
          });
        }
        if (req.method == 'HEAD' &&
            url ==
                'https://images.metahub.space/background/large/tt0816692/img') {
          return _emptyBody(status: 200, contentType: 'image/jpeg');
        }
        if (req.method == 'HEAD' &&
            url == 'https://images.metahub.space/logo/medium/tt0816692/img') {
          return _emptyBody(status: 200, contentType: 'image/png');
        }
        return _emptyBody(status: 404);
      });

      final dio = Dio()..httpClientAdapter = adapter;
      final enricher = HomeHeroBackdropEnricher(dio: dio);

      final movie = MultimediaItem(
        title: 'Интерстеллар',
        url: 'https://hdrzk.org/films/interstellar.html',
        posterUrl: 'https://hdrzk.org/poster.jpg',
        contentType: MultimediaContentType.movie,
        year: 2014,
      );

      final enriched = await enricher.enrichHeroItems([movie]);
      expect(enriched, isNotNull);
      expect(
        enriched!.first.bannerUrl,
        'https://images.metahub.space/background/large/tt0816692/img',
      );
      expect(enriched.first.logoUrl, isNull);

      final callsAfterFirst = adapter.requestCount;
      final cachedEnriched = await enricher.enrichHeroItems([movie]);
      expect(cachedEnriched, isNotNull);
      expect(cachedEnriched!.first.bannerUrl, enriched.first.bannerUrl);
      expect(adapter.requestCount, callsAfterFirst);
    });

    test(
      'falls back to IMDb suggestion + MetaHub medium backdrop when large is 404',
      () async {
        final adapter = _StubAdapter((req) async {
          final url = req.uri.toString();
          if (url.contains('v3-cinemeta.strem.io')) {
            return _jsonBody({'metas': <Map<String, dynamic>>[]});
          }
          if (url.contains('v3.sg.media-imdb.com/suggestion/x/')) {
            return _jsonBody({
              'd': [
                {
                  'id': 'tt31510819',
                  'l': 'MobLand',
                  'qid': 'tvSeries',
                  'y': 2025,
                },
              ],
            });
          }
          if (req.method == 'HEAD' &&
              url ==
                  'https://images.metahub.space/background/medium/tt31510819/img') {
            return _emptyBody(status: 200, contentType: 'image/jpeg');
          }
          return _emptyBody(status: 404);
        });

        final dio = Dio()..httpClientAdapter = adapter;
        final enricher = HomeHeroBackdropEnricher(dio: dio);

        final series = MultimediaItem(
          title: 'Гангстерленд / МобЛенд',
          url: 'https://hdrzk.org/series/mobland.html',
          posterUrl: 'https://hdrzk.org/mobland.jpg',
          contentType: MultimediaContentType.series,
          year: 2025,
        );

        final enriched = await enricher.enrichHeroItems([series]);
        expect(enriched, isNotNull);
        expect(
          enriched!.first.bannerUrl,
          'https://images.metahub.space/background/medium/tt31510819/img',
        );
        expect(enriched.first.logoUrl, isNull);
      },
    );

    test(
      'strict year gate rejects wrong-year Cinemeta hits and matches IMDb short',
      () {
        final cinemetaWrongYear = [
          {
            'id': 'tt0387925',
            'name': 'Chestnut: Hero of Central Park',
            'releaseInfo': '2004',
          },
          {'id': 'tt2016894', 'name': 'Ek Tha Tiger', 'releaseInfo': '2012'},
        ];
        expect(
          HomeHeroBackdropEnricher.pickBestCinemetaImdbId(
            cinemetaWrongYear,
            year: 1982,
          ),
          isNull,
        );

        final imdbHits = [
          {
            'id': 'tt0387925',
            'l': 'Chestnut: Hero of Central Park',
            'qid': 'movie',
            'y': 2004,
          },
          {
            'id': 'tt0216434',
            'l': 'Once Upon a Time there Lived a Dog',
            'qid': 'short',
            'y': 1982,
          },
        ];
        expect(
          HomeHeroBackdropEnricher.pickBestImdbSuggestId(
            imdbHits,
            wantSeries: false,
            year: 1982,
          ),
          'tt0216434',
        );
      },
    );

    test('skips items that already have a dedicated bannerUrl', () async {
      final adapter = _StubAdapter((_) async => _emptyBody(status: 500));
      final dio = Dio()..httpClientAdapter = adapter;
      final enricher = HomeHeroBackdropEnricher(dio: dio);

      final alreadyHasBanner = MultimediaItem(
        title: 'Already Wide',
        url: 'https://example.com/1',
        posterUrl: 'https://example.com/p.jpg',
        bannerUrl: 'https://example.com/b.jpg',
      );

      final result = await enricher.enrichHeroItems([alreadyHasBanner]);
      expect(result, isNull);
      expect(adapter.requestCount, 0);
    });

    test(
      'enforces maxConcurrency, emits onItemResolved incrementally, and honors isCancelled',
      () async {
        var inFlight = 0;
        var peakInFlight = 0;
        final adapter = _StubAdapter((options) async {
          inFlight++;
          if (inFlight > peakInFlight) peakInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;

          final uri = options.uri.toString();
          if (uri.contains('v3-cinemeta.strem.io')) {
            final match = RegExp(r'Movie(\d+)').firstMatch(uri);
            final id = match?.group(1) ?? '0';
            return _jsonBody({
              'metas': [
                {'id': 'tt000000$id', 'name': 'Movie$id', 'releaseInfo': '2024'},
              ],
            });
          }
          if (uri.contains('images.metahub.space/background/large/')) {
            return _emptyBody(status: 200);
          }
          return _emptyBody(status: 404);
        });

        final dio = Dio()..httpClientAdapter = adapter;
        final enricher = HomeHeroBackdropEnricher(dio: dio);

        final items = List.generate(
          5,
          (i) => MultimediaItem(
            title: 'Movie$i',
            url: 'https://example.com/m$i',
            posterUrl: 'https://example.com/p$i.jpg',
            contentType: MultimediaContentType.movie,
            year: 2024,
          ),
        );

        final resolvedIndices = <int>[];
        var cancelled = false;
        final result = await enricher.enrichHeroItems(
          items,
          maxItems: 5,
          maxConcurrency: 2,
          isCancelled: () => cancelled,
          onItemResolved: (index, artwork) {
            resolvedIndices.add(index);
            if (resolvedIndices.length >= 2) {
              cancelled = true;
            }
          },
        );

        expect(peakInFlight, lessThanOrEqualTo(2));
        expect(resolvedIndices.length, greaterThanOrEqualTo(2));
        expect(resolvedIndices.length, lessThan(5));
        expect(resolvedIndices.first, anyOf(0, 1));
        expect(result, isNull);
      },
    );
  });
}
