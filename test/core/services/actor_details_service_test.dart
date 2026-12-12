import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/actor_details_service.dart';
import 'package:skystream/core/services/hdrezka_card_ratings_service.dart';
import 'package:skystream/features/details/presentation/actor_details_screen.dart';
import 'package:skystream/features/details/presentation/widgets/premium_details_widgets.dart';
import 'package:skystream/features/settings/presentation/general_settings_provider.dart';
import 'package:skystream/l10n/generated/app_localizations.dart';

class _StubAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  int callCount = 0;

  _StubAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    callCount++;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _FixedGeneralSettings extends GeneralSettingsNotifier {
  @override
  GeneralSettings build() => const GeneralSettings(titlePosition: 'below');
}

const String _samplePersonHtml = '''
<div class="b-post b-person">
  <div class="b-post__title">
    <h1>
      <span class="t1" itemprop="name">Мэттью МакКонахи</span>
      <span class="t2" itemprop="alternativeHeadline">Matthew McConaughey</span>
    </h1>
  </div>
  <div class="b-post__infotable">
    <div class="b-sidecover">
      <a href="https://static.hdrezka.ac/i/full.jpg">
        <img src="https://static.hdrezka.ac/i/thumb.jpg" />
      </a>
    </div>
    <table class="b-post__info">
      <tr><td class="l"><h2>Карьера</h2>:</td><td>актер, продюсер</td></tr>
      <tr><td class="l"><h2>Дата рождения</h2>:</td><td><time datetime="1969-11-04">4 ноября, 1969</time> (57 лет)</td></tr>
      <tr><td class="l"><h2>Место рождения</h2>:</td><td>Увалд, Техас, США</td></tr>
      <tr><td class="l"><h2>Рост</h2>:</td><td>1.82 м</td></tr>
    </table>
  </div>
  <div class="b-person__career">
    <h2>Актер</h2>
    <div class="b-content__inline_item" data-url="https://hdrzk.org/films/action/33026-dzhentlmeny-2020.html">
      <div class="b-content__inline_item-cover">
        <img src="https://static.hdrezka.ac/i/gent.jpg" />
        <i class="b-category-bestrating">(8.69)</i>
      </div>
      <div class="b-content__inline_item-link">
        <a href="https://hdrzk.org/films/action/33026-dzhentlmeny-2020.html">Джентльмены</a>
        <div class="misc">2019, Великобритания, Боевики</div>
      </div>
    </div>
    <div class="b-content__inline_item is_hidden" data-url="https://hdrzk.org/series/detective/1711-nastoyaschiy-detektiv.html">
      <div class="b-content__inline_item-cover">
        <img src="https://static.hdrezka.ac/i/td.jpg" />
        <i class="b-category-bestrating">(9.12)</i>
      </div>
      <div class="b-content__inline_item-link">
        <a href="https://hdrzk.org/series/detective/1711-nastoyaschiy-detektiv.html">Настоящий детектив</a>
        <div class="misc">2014 - ..., США, Детективы</div>
      </div>
    </div>
  </div>
  <div class="b-person__career">
    <h2>Продюсер</h2>
    <div class="b-content__inline_item" data-url="https://hdrzk.org/films/drama/999-test.html">
      <div class="b-content__inline_item-cover">
        <img src="https://static.hdrezka.ac/i/prod.jpg" />
      </div>
      <div class="b-content__inline_item-link">
        <a href="https://hdrzk.org/films/drama/999-test.html">Продюсерский проект</a>
        <div class="misc">2022, США, Драмы</div>
      </div>
    </div>
  </div>
</div>
''';

void main() {
  group('ActorDetailsService', () {
    test('parseHdrezkaPersonHtml extracts bio facts and all career films including is_hidden', () {
      final profile = ActorDetailsService.parseHdrezkaPersonHtml(
        _samplePersonHtml,
        origin: 'https://hdrzk.org',
        fallbackName: 'Fallback',
        providerId: 'hdrezka',
      );

      expect(profile.name, 'Мэттью МакКонахи');
      expect(profile.originalName, 'Matthew McConaughey');
      expect(profile.photoUrl, 'https://static.hdrezka.ac/i/full.jpg');
      expect(profile.career, 'актер, продюсер');
      expect(profile.birthDate, '4 ноября, 1969 (57 лет)');
      expect(profile.birthPlace, 'Увалд, Техас, США');
      expect(profile.height, '1.82 м');
      expect(profile.careers.length, 2);
      expect(profile.careers[0].title, 'Актер');
      expect(profile.careers[0].items.length, 2);

      final gent = profile.careers[0].items[0];
      expect(gent.title, 'Джентльмены');
      expect(gent.year, 2019);
      expect(gent.rezkaRating, closeTo(8.69, 0.001));
      expect(gent.contentType, MultimediaContentType.movie);
      expect(gent.provider, 'hdrezka');

      final td = profile.careers[0].items[1];
      expect(td.title, 'Настоящий детектив');
      expect(td.year, 2014);
      expect(td.contentType, MultimediaContentType.series);

      expect(profile.careers[1].title, 'Продюсер');
      expect(profile.careers[1].items.single.title, 'Продюсерский проект');
      expect(profile.totalCredits, 3);
    });

    test('fetchProfile caches results and deduplicates concurrent requests', () async {
      final dio = Dio();
      final adapter = _StubAdapter((options) async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return ResponseBody.fromString(
          _samplePersonHtml,
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });
      dio.httpClientAdapter = adapter;

      final service = ActorDetailsService(dio);
      const req = ActorDetailsRequest(
        name: 'Мэттью МакКонахи',
        actorUrl: 'https://hdrzk.org/person/5119-mettyu-makkonahi/',
        providerId: 'hdrezka',
      );

      final results = await Future.wait([
        service.fetchProfile(req),
        service.fetchProfile(req),
      ]);
      expect(results[0].name, 'Мэттью МакКонахи');
      expect(results[1].totalCredits, 3);
      expect(adapter.callCount, 1);

      final cached = await service.fetchProfile(req);
      expect(cached.name, 'Мэттью МакКонахи');
      expect(adapter.callCount, 1);
    });
  });

  group('ActorDetailsScreen & CastCarousel', () {
    testWidgets('renders actor bio, career filter chips, and filters filmography', (
      tester,
    ) async {
      final profile = ActorProfile(
        name: 'Мэттью МакКонахи',
        originalName: 'Matthew McConaughey',
        career: 'актер, продюсер',
        birthDate: '4 ноября, 1969 (57 лет)',
        birthPlace: 'Увалд, Техас, США',
        height: '1.82 м',
        biography: 'Американский актёр и продюсер, лауреат премии «Оскар».',
        careers: [
          ActorCareerSection(
            title: 'Актер',
            items: [
              MultimediaItem(
                title: 'Джентльмены',
                url: 'https://hdrzk.org/films/action/33026-dzhentlmeny.html',
                posterUrl: '',
                year: 2019,
                rezkaRating: 8.7,
              ),
              MultimediaItem(
                title: 'Интерстеллар',
                url: 'https://hdrzk.org/films/fiction/2259-interstellar.html',
                posterUrl: '',
                year: 2014,
                rezkaRating: 9.1,
              ),
            ],
          ),
          ActorCareerSection(
            title: 'Продюсер',
            items: [
              MultimediaItem(
                title: 'Продюсерский проект',
                url: 'https://hdrzk.org/films/drama/999-test.html',
                posterUrl: '',
                year: 2022,
              ),
            ],
          ),
        ],
      );

      const req = ActorDetailsRequest(
        name: 'Мэттью МакКонахи',
        actorUrl: 'https://hdrzk.org/person/5119-mettyu-makkonahi/',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            generalSettingsProvider.overrideWith(_FixedGeneralSettings.new),
            actorDetailsProvider(req).overrideWith((ref) async => profile),
            hdrezkaCardRatingsProvider.overrideWith((ref, url) async => null),
          ],
          child: const MaterialApp(
            home: ActorDetailsScreen(request: req),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Мэттью МакКонахи'), findsWidgets);
      expect(find.text('Matthew McConaughey'), findsOneWidget);
      expect(
        find.text('Американский актёр и продюсер, лауреат премии «Оскар».'),
        findsOneWidget,
      );
      expect(find.text('Все (3)'), findsOneWidget);
      expect(find.text('Актер (2)'), findsOneWidget);
      expect(find.text('Продюсер (1)'), findsOneWidget);
      expect(find.text('Джентльмены'), findsOneWidget);

      // Tap "Продюсер (1)" chip -> filters filmography to producer credit only.
      await tester.tap(find.text('Продюсер (1)'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Фильмография (1)'), findsOneWidget);
      expect(find.text('Продюсерский проект'), findsOneWidget);
      expect(find.text('Джентльмены'), findsNothing);
    });

    testWidgets('CastCarousel triggers onActorTap when an actor card is tapped', (
      tester,
    ) async {
      Actor? tapped;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: CastCarousel(
              cast: [
                Actor(
                  name: 'Мэттью МакКонахи',
                  role: 'актер',
                  url: 'https://hdrzk.org/person/5119-mettyu-makkonahi/',
                ),
              ],
              onActorTap: (a) => tapped = a,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Мэттью МакКонахи'), findsOneWidget);
      await tester.tap(find.text('Мэттью МакКонахи'));
      await tester.pump();
      expect(tapped?.name, 'Мэттью МакКонахи');
      expect(tapped?.url, 'https://hdrzk.org/person/5119-mettyu-makkonahi/');
    });
  });
}
