import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/hdrezka_card_ratings_service.dart';
import 'package:skystream/features/settings/presentation/general_settings_provider.dart';
import 'package:skystream/shared/widgets/multimedia_card.dart';

class _FixedGeneralSettings extends GeneralSettingsNotifier {
  final String _position;
  _FixedGeneralSettings(this._position);

  @override
  GeneralSettings build() => GeneralSettings(
    titlePosition: _position,
  );
}

void main() {
  group('HdrezkaCardRatingsService', () {
    test('extractTarget parses HDRezka film/series/cartoon URLs on any mirror', () {
      expect(
        HdrezkaCardRatingsService.extractTarget(
          'https://hdrzk.org/films/fiction/2259-interstellar-2014.html',
        ),
        const HdrezkaCardRatingsTarget(origin: 'https://hdrzk.org', filmId: '2259'),
      );
      expect(
        HdrezkaCardRatingsService.extractTarget(
          'https://my.mirror.example/series/drama/646-vo-vse-tyazhkie-2008.html#t:111-s:1-e:1',
        ),
        const HdrezkaCardRatingsTarget(
          origin: 'https://my.mirror.example',
          filmId: '646',
        ),
      );
      expect(
        HdrezkaCardRatingsService.extractTarget('https://tmdb.org/movie/123'),
        isNull,
      );
      expect(HdrezkaCardRatingsService.extractTarget(''), isNull);
    });

    test('parseQuickContentHtml extracts IMDb, Kinopoisk, and HDRezka ratings', () {
      const html = '''
        <div class="b-content__bubble_rating">
          <span class="label">Рейтинг фильма:</span> <b>9.49</b> (33 821)
        </div>
        <div class="b-content__bubble_rates">
          <span class="imdb">IMDb: <b>8.7</b> <i>(2 644 716)</i></span>
          <span class="kp">Кинопоиск: <b>8,68</b> <i>(1 187 615)</i></span>
        </div>
      ''';

      final ratings = HdrezkaCardRatingsService.parseQuickContentHtml(html);
      expect(ratings.imdb, 8.7);
      expect(ratings.kinopoisk, 8.68);
      expect(ratings.hdrezka, 9.49);
      expect(ratings.hasSourceRatings, isTrue);
    });

    test('parseQuickContentHtml handles partial ratings (HDRezka only)', () {
      const html = '''
        <div class="b-content__bubble_rating">
          <span class="label">Рейтинг фильма:</span> <b>7</b> (671)
        </div>
      ''';

      final ratings = HdrezkaCardRatingsService.parseQuickContentHtml(html);
      expect(ratings.imdb, isNull);
      expect(ratings.kinopoisk, isNull);
      expect(ratings.hdrezka, 7.0);
      expect(ratings.hasAny, isTrue);
    });

    test('fetchForUrl caches results and deduplicates concurrent requests', () async {
      var calls = 0;
      final service = HdrezkaCardRatingsService(
        pacing: Duration.zero,
        fetcher: (target) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return '''
            <div class="b-content__bubble_rating"><b>9.1</b></div>
            <div class="b-content__bubble_rates">
              <span class="imdb">IMDb: <b>8.2</b></span>
              <span class="kp">Кинопоиск: <b>8.0</b></span>
            </div>
          ''';
        },
      );

      const url = 'https://hdrzk.org/films/action/2259-interstellar-2014.html';
      final results = await Future.wait([
        service.fetchForUrl(url),
        service.fetchForUrl(url),
      ]);
      final third = await service.fetchForUrl(url);

      expect(calls, 1);
      expect(results[0].imdb, 8.2);
      expect(results[1].kinopoisk, 8.0);
      expect(third.hdrezka, 9.1);
    });
  });

  group('MultimediaCard poster overlay', () {
    testWidgets('renders year bottom-left and IMDb/КП/HR ratings bottom-right', (
      tester,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            generalSettingsProvider.overrideWith(
              () => _FixedGeneralSettings('below'),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 200,
                height: 330,
                child: MultimediaCard(
                  imageUrl: '',
                  title: 'Интерстеллар',
                  heroTag: 'test_card_1',
                  year: 2014,
                  ratings: const CardRatings(
                    imdb: 8.7,
                    kinopoisk: 8.68,
                    hdrezka: 9.49,
                  ),
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('2014'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'IMDb 8.7',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'КП 8.7',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is RichText && w.text.toPlainText() == 'HR 9.5',
        ),
        findsOneWidget,
      );
    });

    testWidgets('scrolls long title smoothly when focused and stops on blur', (
      tester,
    ) async {
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            generalSettingsProvider.overrideWith(
              () => _FixedGeneralSettings('below'),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 140,
                height: 240,
                child: MultimediaCard(
                  imageUrl: '',
                  title: 'Очень длинное название фильма которое точно не влезает в карточку',
                  heroTag: 'test_marquee_card',
                  focusNode: focusNode,
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Unfocused: static Text, no SingleChildScrollView.
      expect(find.byType(SingleChildScrollView), findsNothing);

      // Focus the card -> marquee scroll view mounts and starts scrolling.
      focusNode.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(SingleChildScrollView), findsOneWidget);

      // Wait past initial pause (600ms) so the timer starts animateTo, then
      // advance frames so the scroll animation progresses.
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump(const Duration(milliseconds: 500));
      final scrollView = tester.widget<SingleChildScrollView>(
        find.byType(SingleChildScrollView),
      );
      expect(scrollView.controller!.offset, greaterThan(0));

      // Blur -> returns to static ellipsis and cancels timers cleanly.
      focusNode.unfocus();
      await tester.pump();
      expect(find.byType(SingleChildScrollView), findsNothing);
    });
  });
}
