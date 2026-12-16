import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';

class _FakeHtmlAdapter implements HttpClientAdapter {
  _FakeHtmlAdapter(this.handler);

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

void main() {
  group('HdrezkaCollectionsService HTML parsing', () {
    test('parses collections catalog page, maxPage, and rebases URLs to active mirror', () {
      const sampleHtml = '''
      <div class="b-content__collections_list">
        <div class="b-content__collections_item" data-url="https://other-mirror.tv/collections/137-filmy-pro-novyy-god-i-rozhdestvo/">
          <img class="cover" src="https://static.hdrezka.ac/i/2026/12/christmas.jpg" />
          <div class="num hd-tooltip">1170</div>
          <div class="title-layer">
            <a href="https://other-mirror.tv/collections/137-filmy-pro-novyy-god-i-rozhdestvo/" class="title">Фильмы про Новый год и Рождество</a>
          </div>
        </div>
        <div class="b-content__collections_item" data-url="/collections/138-novogodnie-multfilmy/">
          <img class="cover" src="/i/cartoons.jpg" />
          <div class="num">187</div>
          <div class="title-layer">
            <a href="/collections/138-novogodnie-multfilmy/" class="title">Новогодние мультфильмы</a>
          </div>
        </div>
      </div>
      <div class="b-navigation">
        <span>1</span>
        <a href="https://other-mirror.tv/collections/page/2/">2</a>
        <a href="https://other-mirror.tv/collections/page/5/">5</a>
      </div>
      ''';

      final parsed = HdrezkaCollectionsService.parseCollectionsCatalogPage(
        sampleHtml,
        'https://my-mirror.example',
      );

      expect(parsed.maxPage, 5);
      expect(parsed.collections.length, 2);
      expect(parsed.collections[0].id, '137');
      expect(parsed.collections[0].title, 'Фильмы про Новый год и Рождество');
      expect(parsed.collections[0].count, 1170);
      expect(
        parsed.collections[0].url,
        'https://my-mirror.example/collections/137-filmy-pro-novyy-god-i-rozhdestvo/',
      );
      expect(
        parsed.collections[0].coverUrl,
        'https://static.hdrezka.ac/i/2026/12/christmas.jpg',
      );
      expect(parsed.collections[1].id, '138');
      expect(parsed.collections[1].coverUrl, 'https://my-mirror.example/i/cartoons.jpg');
    });

    test('parses collection items HTML with year, type, provider, and pagination', () {
      const samplePage = '''
      <div class="b-content__inline_items">
        <div class="b-content__inline_item" data-id="562" data-url="https://hdrzk.org/films/action/562-die-hard-1988.html">
          <div class="b-content__inline_item-cover">
            <a href="https://hdrzk.org/films/action/562-die-hard-1988.html">
              <img src="https://static.hdrezka.ac/i/diehard.jpg" />
              <span class="cat films"><i class="entity">Фильм</i></span>
            </a>
          </div>
          <div class="b-content__inline_item-link">
            <a href="https://hdrzk.org/films/action/562-die-hard-1988.html">Крепкий орешек</a>
            <div>1988, США, Боевики</div>
          </div>
        </div>
        <div class="b-content__inline_item" data-id="999" data-url="/series/drama/999-fargo.html">
          <div class="b-content__inline_item-cover">
            <img src="https://static.hdrezka.ac/i/fargo.jpg" />
            <span class="cat series"><i class="entity">Сериал</i></span>
          </div>
          <div class="b-content__inline_item-link">
            <a href="/series/drama/999-fargo.html">Фарго</a>
            <div>2014 - ..., США, Драмы</div>
          </div>
        </div>
      </div>
      <div class="b-navigation">
        <span>1</span>
        <a href="https://hdrzk.org/collections/137-christmas/page/2/"><span class="b-navigation__next"></span></a>
      </div>
      ''';

      final result = HdrezkaCollectionsService.parseCollectionItemsHtml(
        samplePage,
        'https://my-mirror.example',
        page: 1,
      );

      expect(result.page, 1);
      expect(result.hasMore, isTrue);
      expect(result.items.length, 2);

      expect(result.items[0].title, 'Крепкий орешек');
      expect(result.items[0].year, 1988);
      expect(result.items[0].contentType, MultimediaContentType.movie);
      expect(result.items[0].provider, HdrezkaCollectionsService.hdrezkaProviderId);
      expect(
        result.items[0].url,
        'https://my-mirror.example/films/action/562-die-hard-1988.html',
      );

      expect(result.items[1].title, 'Фарго');
      expect(result.items[1].year, 2014);
      expect(result.items[1].contentType, MultimediaContentType.series);
    });
  });

  group('HdrezkaCollectionsService caching and mirror switching', () {
    test('caches catalog per mirror and refreshes when mirror changes', () async {
      var activeMirror = 'https://mirror-a.test';
      final requestedUrls = <String>[];

      final dio = Dio(
        BaseOptions(responseType: ResponseType.plain),
      )..httpClientAdapter = _FakeHtmlAdapter((options) {
        requestedUrls.add(options.uri.toString());
        expect(options.headers['X-Hdrezka-Android-App'], '1');
        return ResponseBody.fromString(
          '''
          <div class="b-content__collections_item" data-url="/collections/137-christmas/">
            <img class="cover" src="https://img/137.jpg" />
            <div class="num">1170</div>
            <div class="title-layer"><a class="title" href="/collections/137-christmas/">Рождество</a></div>
          </div>
          ''',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });

      final service = HdrezkaCollectionsService(
        baseUrlResolver: () => activeMirror,
        dio: dio,
      );

      final first = await service.getAllCollections();
      final second = await service.getAllCollections();
      expect(first.single.id, '137');
      expect(second.single.id, '137');
      expect(requestedUrls.length, 1);
      expect(requestedUrls.single, 'https://mirror-a.test/collections/');

      // Switching user mirror invalidates cache automatically.
      activeMirror = 'https://mirror-b.test/';
      final third = await service.getAllCollections();
      expect(third.single.url, 'https://mirror-b.test/collections/137-christmas/');
      expect(requestedUrls.length, 2);
      expect(requestedUrls.last, 'https://mirror-b.test/collections/');
    });

    test('defaults to rezka.si, omits app headers on personal mirrors, and falls back on 403', () async {
      HdrezkaCollectionsService.clearAppHeaderModeCache();
      expect(HdrezkaCollectionsService.defaultBaseUrl, 'https://rezka.si');
      expect(HdrezkaCollectionsService.shouldUseAppHeaders('https://rezka.si'), isFalse);
      expect(HdrezkaCollectionsService.shouldUseAppHeaders('https://rezka.fi'), isFalse);
      expect(HdrezkaCollectionsService.shouldUseAppHeaders('https://hdrzk.org'), isTrue);

      final seenAppHeaders = <Object?>[];
      final dio = Dio(
        BaseOptions(
          responseType: ResponseType.plain,
          validateStatus: (s) => s != null && s < 500,
        ),
      )..httpClientAdapter = _FakeHtmlAdapter((options) {
        seenAppHeaders.add(options.headers['X-Hdrezka-Android-App']);
        if (options.headers['X-Hdrezka-Android-App'] != null) {
          return ResponseBody.fromString('', 403);
        }
        return ResponseBody.fromString(
          '''
          <div class="b-content__collections_item" data-url="/collections/137-christmas/">
            <img class="cover" src="https://img/137.jpg" />
            <div class="num">1170</div>
            <div class="title-layer"><a class="title" href="/collections/137-christmas/">Рождество</a></div>
          </div>
          ''',
          200,
          headers: {
            Headers.contentTypeHeader: ['text/html; charset=utf-8'],
          },
        );
      });

      final service = HdrezkaCollectionsService(
        baseUrlResolver: () => 'https://unknown-personal.test',
        cookieResolver: () => HdrezkaCollectionsService.resolveCookieFromStorage(
          '',
          '{"cookie":"dle_user_id=1; dle_password=abc"}',
        ),
        dio: dio,
      );

      final items = await service.getAllCollections();
      expect(items.single.id, '137');
      expect(seenAppHeaders, ['1', null]);
      expect(
        HdrezkaCollectionsService.shouldUseAppHeaders('https://unknown-personal.test'),
        isFalse,
      );
      expect(
        HdrezkaCollectionsService.resolveCookieFromStorage(
          'manual=1',
          '{"cookie":"cached=2"}',
        ),
        'manual=1',
      );
      HdrezkaCollectionsService.clearAppHeaderModeCache();
    });
  });
}