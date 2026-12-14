import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/config/gemini_config.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/gemini_discovery_service.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';
import 'package:skystream/core/services/tmdb_service.dart';

class _FakeTmdb implements TmdbService {
  _FakeTmdb(this.byQuery);

  final Map<String, List<MultimediaItem>> byQuery;
  final calls = <String>[];

  @override
  Future<List<MultimediaItem>> multiSearch({
    required String query,
    String language = 'en-US',
    int page = 1,
  }) async {
    calls.add('$query|$language');
    return byQuery[query] ?? const [];
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeCollectionsService extends HdrezkaCollectionsService {
  _FakeCollectionsService(this._items);

  final List<HdrezkaCollection> _items;

  @override
  Future<List<HdrezkaCollection>> getAllCollections({
    CancelToken? cancelToken,
  }) async => _items;
}

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => handler(options);

  @override
  void close({bool force = false}) {}
}

ResponseBody _geminiJsonResponse(Map<String, dynamic> structured) {
  return ResponseBody.fromString(
    jsonEncode({
      'candidates': [
        {
          'content': {
            'parts': [
              {'text': jsonEncode(structured)},
            ],
          },
        },
      ],
    }),
    200,
    headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
    },
  );
}

void main() {
  tearDown(() => GeminiConfig.setUserApiKey(''));

  group('GeminiDiscoveryService explicit prefix helpers', () {
    test('detects and strips ?, ai:, and gemini: prefixes', () {
      expect(GeminiDiscoveryService.hasExplicitPrefix('? Die Hard'), isTrue);
      expect(
        GeminiDiscoveryService.stripExplicitPrefix('? Die Hard'),
        'Die Hard',
      );
      expect(
        GeminiDiscoveryService.hasExplicitPrefix('ai: cozy winter comedy'),
        isTrue,
      );
      expect(
        GeminiDiscoveryService.stripExplicitPrefix('ai: cozy winter comedy'),
        'cozy winter comedy',
      );
      expect(
        GeminiDiscoveryService.hasExplicitPrefix('GEMINI: sci-fi'),
        isTrue,
      );
      expect(GeminiDiscoveryService.hasExplicitPrefix('Die Hard'), isFalse);
    });
  });

  group('GeminiDiscoveryService multi-turn discovery', () {
    test(
      'falls back on 404, keeps in-memory history across follow-ups, skips plain titles, and resets on new topic',
      () async {
        GeminiConfig.setUserApiKey('test-key');

        final requestedPaths = <String>[];
        final receivedContents = <List<dynamic>>[];
        var callIndex = 0;

        final dio = Dio()
          ..httpClientAdapter = _FakeAdapter((options) {
            requestedPaths.add(options.path);
            if (callIndex == 0 &&
                options.path.contains(GeminiConfig.defaultModel)) {
              return ResponseBody.fromString(
                jsonEncode({
                  'error': {'code': 404, 'message': 'not found'},
                }),
                404,
                headers: {
                  Headers.contentTypeHeader: [Headers.jsonContentType],
                },
              );
            }

            final data = options.data as Map<String, dynamic>;
            receivedContents.add(List<dynamic>.from(data['contents'] as List));
            final currentCall = callIndex++;

            if (currentCall == 0) {
              // Turn 1: initial Christmas discovery query
              final sysText =
                  ((((data['systemInstruction'] as Map)['parts'] as List).first
                      as Map)['text']) as String;
              expect(sysText, contains('137: Фильмы про Новый год и Рождество (1170)'));
              return _geminiJsonResponse({
                'is_discovery': true,
                'is_follow_up': false,
                'summary': 'Подборка рождественских фильмов',
                'collection_ids': ['137', '999999'],
                'recommendations': [
                  {
                    'title': 'Один дома',
                    'original_title': 'Home Alone',
                    'year': 1990,
                    'media_type': 'movie',
                    'reason': 'Классическая семейная комедия.',
                  },
                ],
              });
            }
            if (currentCall == 1) {
              // Turn 2: follow-up refinement ("already seen, last couple years")
              return _geminiJsonResponse({
                'is_discovery': true,
                'is_follow_up': true,
                'summary': 'Свежие рождественские фильмы последних лет',
                'recommendations': [
                  {
                    'title': 'Оставленные',
                    'original_title': 'The Holdovers',
                    'year': 2023,
                    'media_type': 'movie',
                    'reason': 'Тёплая рождественская драмеди.',
                  },
                ],
              });
            }
            if (currentCall == 2) {
              // Turn 3: plain title lookup ("Die Hard") -> is_discovery: false
              return _geminiJsonResponse({
                'is_discovery': false,
                'is_follow_up': false,
                'summary': '',
                'recommendations': <Map<String, dynamic>>[],
              });
            }
            // Turn 4: unrelated new topic -> is_follow_up: false resets history
            return _geminiJsonResponse({
              'is_discovery': true,
              'is_follow_up': false,
              'summary': 'Фильмы про космос',
              'recommendations': [
                {
                  'title': 'Интерстеллар',
                  'original_title': 'Interstellar',
                  'year': 2014,
                  'media_type': 'movie',
                  'reason': 'Эпическая научная фантастика.',
                },
              ],
            });
          });

        final tmdb = _FakeTmdb({
          'Home Alone': [
            MultimediaItem(
              title: 'Один дома (remake)',
              url: 'tmdb://999',
              posterUrl: 'https://img/999.jpg',
              contentType: MultimediaContentType.movie,
              tmdbId: 999,
              year: 2021,
            ),
            MultimediaItem(
              title: 'Один дома',
              url: 'tmdb://771',
              posterUrl: 'https://img/771.jpg',
              description: 'TMDB overview',
              contentType: MultimediaContentType.movie,
              tmdbId: 771,
              year: 1990,
              score: 7.4,
            ),
          ],
          'The Holdovers': [
            MultimediaItem(
              title: 'Оставленные',
              url: 'tmdb://840430',
              posterUrl: 'https://img/840430.jpg',
              contentType: MultimediaContentType.movie,
              tmdbId: 840430,
              year: 2023,
              score: 7.9,
            ),
          ],
          'Interstellar': [
            MultimediaItem(
              title: 'Интерстеллар',
              url: 'tmdb://157336',
              posterUrl: 'https://img/157336.jpg',
              contentType: MultimediaContentType.movie,
              tmdbId: 157336,
              year: 2014,
              score: 8.4,
            ),
          ],
        });

        final collections = _FakeCollectionsService([
          const HdrezkaCollection(
            id: '137',
            title: 'Фильмы про Новый год и Рождество',
            url: 'https://hdrzk.org/collections/137-filmy-pro-novyy-god-i-rozhdestvo/',
            coverUrl: 'https://static.hdrezka.ac/i/137.jpg',
            count: 1170,
          ),
        ]);
        final service = GeminiDiscoveryService(
          tmdb: tmdb,
          collectionsService: collections,
          dio: dio,
        );

        // Turn 1
        final r1 = await service.discover(
          'какие рождественские фильмы посоветуешь?',
        );
        expect(requestedPaths[0], contains(GeminiConfig.defaultModel));
        expect(requestedPaths[1], contains(GeminiConfig.fallbackModel));
        expect(receivedContents[0].length, 1);
        expect(r1.isDiscovery, isTrue);
        expect(r1.isFollowUp, isFalse);
        expect(r1.items.single.tmdbId, 771);
        expect(r1.collections.length, 1);
        expect(r1.collections.single.id, '137');
        expect(service.turnCount, 1);

        // Turn 2 (follow-up sends user1 + model1 + user2 = 3 entries)
        final r2 = await service.discover(
          'нет, это я уже видел, за последние пару лет',
        );
        expect(receivedContents[1].length, 3);
        expect(
          ((receivedContents[1][1] as Map)['parts'] as List).first['text'],
          contains('Home Alone'),
        );
        expect(r2.isDiscovery, isTrue);
        expect(r2.isFollowUp, isTrue);
        expect(r2.items.single.tmdbId, 840430);
        expect(service.turnCount, 2);

        // Turn 3 (plain title -> is_discovery: false, preserves history)
        final r3 = await service.discover('Die Hard');
        expect(receivedContents[2].length, 5);
        expect(r3.isDiscovery, isFalse);
        expect(r3.items, isEmpty);
        expect(service.turnCount, 2);

        // Turn 4 (new unrelated topic -> resets old history to 1 turn)
        final r4 = await service.discover('лучшие фильмы про космос');
        expect(r4.isDiscovery, isTrue);
        expect(r4.isFollowUp, isFalse);
        expect(r4.items.single.tmdbId, 157336);
        expect(service.turnCount, 1);
        expect(service.history.single.query, 'лучшие фильмы про космос');

        // Explicit manual reset
        service.clearHistory();
        expect(service.hasHistory, isFalse);
        expect(service.turnCount, 0);
      },
    );
  });
}