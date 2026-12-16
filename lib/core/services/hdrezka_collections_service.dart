import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:html/parser.dart' as html_parser;

import '../domain/entity/multimedia_item.dart';
import '../logger/app_logger.dart';

/// A single curated movie/TV collection from HDRezka (`/collections/`).
class HdrezkaCollection {
  final String id;
  final String title;
  final String url;
  final String coverUrl;
  final int count;

  const HdrezkaCollection({
    required this.id,
    required this.title,
    required this.url,
    required this.coverUrl,
    required this.count,
  });

  /// Compact line used in Gemini's system instruction catalog.
  String toCatalogLine() => count > 0 ? '$id: $title ($count)' : '$id: $title';
}

/// One paginated page of titles inside an [HdrezkaCollection].
class HdrezkaCollectionPage {
  final List<MultimediaItem> items;
  final int page;
  final bool hasMore;

  const HdrezkaCollectionPage({
    required this.items,
    required this.page,
    required this.hasMore,
  });
}

/// Fetches and caches the curated HDRezka collections catalog (`/collections/`)
/// and loads paginated title lists for any selected collection using whichever
/// HDRezka mirror the user configured in the HDRezka extension settings.
class HdrezkaCollectionsService {
  static const String defaultBaseUrl = 'https://rezka.si';
  static const String hdrezkaProviderId = 'com.hdrezka.skystream';
  static const Duration _cacheTtl = Duration(hours: 6);
  static const int _maxCatalogPages = 15;

  static const String _mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 6) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static final RegExp _collectionIdPattern = RegExp(r'/collections/(\d+)-');
  static final RegExp _pageNumberPattern = RegExp(r'/page/(\d+)/?');
  static final RegExp _yearPattern = RegExp(r'\b(19\d{2}|20\d{2})\b');
  static final RegExp _seriesHintPattern = RegExp(
    r'(сезон|сери|episode|season)',
    caseSensitive: false,
  );

  HdrezkaCollectionsService({
    String Function()? baseUrlResolver,
    String Function()? cookieResolver,
    Dio? dio,
  }) : _baseUrlResolver = baseUrlResolver ?? _defaultBaseUrl,
       _cookieResolver = cookieResolver ?? _emptyCookie,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: const Duration(seconds: 12),
               responseType: ResponseType.plain,
               validateStatus: (status) => status != null && status < 500,
             ),
           );

  static String _defaultBaseUrl() => defaultBaseUrl;
  static String _emptyCookie() => '';

  final String Function() _baseUrlResolver;
  final String Function() _cookieResolver;
  final Dio _dio;

  String? _cachedBaseUrl;
  DateTime? _cachedAt;
  List<HdrezkaCollection> _cachedCollections = const [];
  Future<List<HdrezkaCollection>>? _inFlightCatalog;

  /// Resolves and normalizes the active HDRezka mirror origin.
  String resolveBaseUrl() => normalizeBaseUrl(_baseUrlResolver());

  /// Normalizes a user-supplied mirror URL to `scheme://host[:port]`.
  static String normalizeBaseUrl(String raw) {
    final trimmed = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) return defaultBaseUrl;
    final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) return defaultBaseUrl;
    final portPart = uri.hasPort ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$portPart';
  }

  static final RegExp _personalMirrorPattern = RegExp(
    r'^https?://([^/]+\.)?rezka\.(si|fi)(?:[:/]|$)',
    caseSensitive: false,
  );
  static final Map<String, bool> _mirrorAppHeaderMode = <String, bool>{};

  /// Returns whether requests to [baseUrl] should include the legacy
  /// `X-Hdrezka-Android-App` headers. Personal pre-auth mirrors (`rezka.si`,
  /// `rezka.fi`) reject those headers with HTTP 403, whereas legacy mirrors
  /// (`hdrzk.org`) require them.
  static bool shouldUseAppHeaders(String baseUrl) {
    final normalized = normalizeBaseUrl(baseUrl);
    final cached = _mirrorAppHeaderMode[normalized];
    if (cached != null) return cached;
    return !_personalMirrorPattern.hasMatch(normalized);
  }

  /// Caches the verified app-header mode for [baseUrl] after a 403 fallback.
  static void rememberAppHeaderMode(String baseUrl, bool useAppHeaders) {
    _mirrorAppHeaderMode[normalizeBaseUrl(baseUrl)] = useAppHeaders;
  }

  @visibleForTesting
  static void clearAppHeaderModeCache() {
    _mirrorAppHeaderMode.clear();
  }

  /// Resolves an HDRezka Cookie header from either the manual `:cookie` pref
  /// or the plugin's `:session_cache` JSON blob.
  static String resolveCookieFromStorage(
    String? manualCookie,
    String? sessionCacheRaw,
  ) {
    final manual = (manualCookie ?? '').trim();
    if (manual.isNotEmpty) return manual;
    final raw = (sessionCacheRaw ?? '').trim();
    if (raw.isEmpty) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['cookie'] is String) {
        return (decoded['cookie'] as String).trim();
      }
    } catch (_) {}
    return '';
  }

  Map<String, String> _buildHeaders(
    String baseUrl, {
    required bool useAppHeaders,
  }) {
    final headers = <String, String>{
      'User-Agent': _mobileUserAgent,
      'Referer': '$baseUrl/',
      'Accept-Language': 'ru-RU,ru;q=0.9,en;q=0.8',
    };
    if (useAppHeaders) {
      headers['X-Hdrezka-Android-App'] = '1';
      headers['X-Hdrezka-Android-App-Version'] = '2.2.5';
    }
    final cookie = _cookieResolver().trim();
    if (cookie.isNotEmpty) {
      headers['Cookie'] = cookie;
    }
    return headers;
  }

  /// Clears the in-memory collections catalog cache.
  void clearCache() {
    _cachedBaseUrl = null;
    _cachedAt = null;
    _cachedCollections = const [];
  }

  /// Returns the full catalog of HDRezka collections, cached in memory for
  /// [_cacheTtl] per active mirror origin. Fails gracefully to an empty list
  /// if the mirror is unreachable so Gemini search never breaks.
  Future<List<HdrezkaCollection>> getAllCollections({
    CancelToken? cancelToken,
  }) async {
    final baseUrl = resolveBaseUrl();
    final now = DateTime.now();
    if (_cachedBaseUrl == baseUrl &&
        _cachedAt != null &&
        _cachedCollections.isNotEmpty &&
        now.difference(_cachedAt!) < _cacheTtl) {
      return _cachedCollections;
    }

    final existing = _inFlightCatalog;
    if (existing != null && _cachedBaseUrl == baseUrl) {
      return existing;
    }

    _cachedBaseUrl = baseUrl;
    final future = _fetchAllCollections(baseUrl, cancelToken: cancelToken);
    _inFlightCatalog = future;
    try {
      final result = await future;
      if (result.isNotEmpty) {
        _cachedCollections = List.unmodifiable(result);
        _cachedAt = DateTime.now();
      }
      return result;
    } finally {
      if (identical(_inFlightCatalog, future)) {
        _inFlightCatalog = null;
      }
    }
  }

  Future<List<HdrezkaCollection>> _fetchAllCollections(
    String baseUrl, {
    CancelToken? cancelToken,
  }) async {
    try {
      final firstHtml = await _fetchHtml(
        '$baseUrl/collections/',
        baseUrl: baseUrl,
        cancelToken: cancelToken,
      );
      if (firstHtml == null || firstHtml.isEmpty) return const [];

      final parsedFirst = parseCollectionsCatalogPage(firstHtml, baseUrl);
      final all = <HdrezkaCollection>[...parsedFirst.collections];
      final maxPage = parsedFirst.maxPage.clamp(1, _maxCatalogPages);

      if (maxPage > 1) {
        // Bounded concurrency (max 2 in-flight page fetches) to avoid burst
        // pressure against HDRezka mirrors.
        const maxConcurrency = 2;
        for (var start = 2; start <= maxPage; start += maxConcurrency) {
          final end = (start + maxConcurrency - 1).clamp(start, maxPage);
          final batchHtmls = await Future.wait([
            for (var p = start; p <= end; p++)
              _fetchHtml(
                '$baseUrl/collections/page/$p/',
                baseUrl: baseUrl,
                cancelToken: cancelToken,
              ),
          ]);
          for (final html in batchHtmls) {
            if (html == null || html.isEmpty) continue;
            all.addAll(parseCollectionsCatalogPage(html, baseUrl).collections);
          }
        }
      }

      // Deduplicate by collection ID preserving order.
      final seen = <String>{};
      final deduped = <HdrezkaCollection>[];
      for (final c in all) {
        if (seen.add(c.id)) {
          deduped.add(c);
        }
      }
      return deduped;
    } on DioException catch (e) {
      if (CancelToken.isCancel(e)) rethrow;
      talker.warning('HdrezkaCollections: catalog fetch failed: ${e.message}');
      return const [];
    } catch (e) {
      talker.warning('HdrezkaCollections: unexpected catalog error: $e');
      return const [];
    }
  }

  /// Fetches one page of movie/series cards from [collection].
  Future<HdrezkaCollectionPage> fetchCollectionItems(
    HdrezkaCollection collection, {
    int page = 1,
    CancelToken? cancelToken,
  }) async {
    final baseUrl = resolveBaseUrl();
    final collectionUrl = _rebaseUrl(collection.url, baseUrl);
    final normalizedDir = collectionUrl.endsWith('/')
        ? collectionUrl
        : '$collectionUrl/';
    final targetUrl = page <= 1 ? normalizedDir : '${normalizedDir}page/$page/';

    final html = await _fetchHtml(
      targetUrl,
      baseUrl: baseUrl,
      cancelToken: cancelToken,
    );
    if (html == null || html.isEmpty) {
      return HdrezkaCollectionPage(items: const [], page: page, hasMore: false);
    }

    return parseCollectionItemsHtml(html, baseUrl, page: page);
  }

  Future<String?> _fetchHtml(
    String url, {
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    final useApp = shouldUseAppHeaders(baseUrl);
    var response = await _dio.get<String>(
      url,
      options: Options(headers: _buildHeaders(baseUrl, useAppHeaders: useApp)),
      cancelToken: cancelToken,
    );
    if (response.statusCode == 403) {
      final retry = await _dio.get<String>(
        url,
        options: Options(
          headers: _buildHeaders(baseUrl, useAppHeaders: !useApp),
        ),
        cancelToken: cancelToken,
      );
      if (retry.statusCode != 403) {
        rememberAppHeaderMode(baseUrl, !useApp);
        response = retry;
      }
    }
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      talker.warning('HdrezkaCollections: HTTP $status for $url');
      return null;
    }
    return response.data;
  }

  /// Parses one `/collections/` or `/collections/page/N/` HTML document.
  @visibleForTesting
  static ({List<HdrezkaCollection> collections, int maxPage})
  parseCollectionsCatalogPage(String html, String baseUrl) {
    final doc = html_parser.parse(html);
    final collections = <HdrezkaCollection>[];

    for (final el in doc.querySelectorAll('div.b-content__collections_item')) {
      final link = el.querySelector('a.title');
      final rawUrl =
          (el.attributes['data-url'] ?? link?.attributes['href'] ?? '').trim();
      final title = (link?.text ?? '').trim();
      if (rawUrl.isEmpty || title.isEmpty) continue;

      final url = _rebaseUrl(rawUrl, baseUrl);
      final idMatch = _collectionIdPattern.firstMatch(url);
      final id = idMatch?.group(1) ?? url;

      final img = el.querySelector('img.cover');
      final rawCover =
          (img?.attributes['src'] ?? img?.attributes['data-src'] ?? '').trim();
      final coverUrl = _resolveAssetUrl(rawCover, baseUrl);

      final numText = (el.querySelector('div.num')?.text ?? '').trim();
      final count =
          int.tryParse(numText.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;

      collections.add(
        HdrezkaCollection(
          id: id,
          title: title,
          url: url,
          coverUrl: coverUrl,
          count: count,
        ),
      );
    }

    var maxPage = 1;
    for (final a in doc.querySelectorAll('div.b-navigation a')) {
      final href = a.attributes['href'] ?? '';
      final match = _pageNumberPattern.firstMatch(href);
      final pageNum = int.tryParse(match?.group(1) ?? '');
      if (pageNum != null && pageNum > maxPage) {
        maxPage = pageNum;
      }
    }

    return (collections: collections, maxPage: maxPage);
  }

  /// Parses a single collection page's `div.b-content__inline_item` movie/TV
  /// cards and pagination state.
  @visibleForTesting
  static HdrezkaCollectionPage parseCollectionItemsHtml(
    String html,
    String baseUrl, {
    required int page,
  }) {
    final doc = html_parser.parse(html);
    final items = <MultimediaItem>[];

    for (final card in doc.querySelectorAll('div.b-content__inline_item')) {
      final link = card.querySelector('div.b-content__inline_item-link a');
      final rawUrl =
          (card.attributes['data-url'] ?? link?.attributes['href'] ?? '')
              .trim();
      final title = (link?.text ?? '').trim();
      if (rawUrl.isEmpty || title.isEmpty) continue;

      final itemUrl = _rebaseUrl(rawUrl, baseUrl);
      final img = card.querySelector('div.b-content__inline_item-cover img');
      final rawPoster =
          (img?.attributes['src'] ?? img?.attributes['data-src'] ?? '').trim();
      final posterUrl = _resolveAssetUrl(rawPoster, baseUrl);

      final subInfo =
          (card.querySelector('div.b-content__inline_item-link div')?.text ??
                  '')
              .trim();
      final yearMatch = _yearPattern.firstMatch(subInfo);
      final year = yearMatch != null ? int.tryParse(yearMatch.group(1)!) : null;

      final catEl = card.querySelector('span.cat');
      final catClass = catEl?.attributes['class'] ?? '';
      final contentType = _detectContentType(catClass, subInfo, itemUrl);

      items.add(
        MultimediaItem(
          title: title,
          url: itemUrl,
          posterUrl: posterUrl,
          description: subInfo.isNotEmpty ? subInfo : null,
          contentType: contentType,
          provider: hdrezkaProviderId,
          year: year,
        ),
      );
    }

    final nextPage = page + 1;
    var hasMore = false;
    for (final a in doc.querySelectorAll('div.b-navigation a')) {
      final href = a.attributes['href'] ?? '';
      if (a.querySelector('span.b-navigation__next') != null ||
          href.contains('/page/$nextPage/')) {
        hasMore = true;
        break;
      }
    }

    return HdrezkaCollectionPage(items: items, page: page, hasMore: hasMore);
  }

  static MultimediaContentType _detectContentType(
    String catClass,
    String subInfo,
    String itemUrl,
  ) {
    final cls = ' ${catClass.toLowerCase()} ';
    if (cls.contains(' series ')) return MultimediaContentType.series;
    if (cls.contains(' animation ')) return MultimediaContentType.anime;
    if (cls.contains(' films ') ||
        cls.contains(' cartoons ') ||
        cls.contains(' show ')) {
      if (_seriesHintPattern.hasMatch(subInfo)) {
        return MultimediaContentType.series;
      }
      return MultimediaContentType.movie;
    }
    final lowerUrl = itemUrl.toLowerCase();
    if (lowerUrl.contains('/series/')) return MultimediaContentType.series;
    if (lowerUrl.contains('/animation/')) return MultimediaContentType.anime;
    return MultimediaContentType.movie;
  }

  /// Ensures any HDRezka page URL uses the user's active [baseUrl] origin.
  static String _rebaseUrl(String rawUrl, String baseUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return baseUrl;
    if (trimmed.startsWith('/')) return '$baseUrl$trimmed';
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme) return '$baseUrl/$trimmed';
    final queryPart = uri.hasQuery ? '?${uri.query}' : '';
    return '$baseUrl${uri.path}$queryPart';
  }

  static String _resolveAssetUrl(String rawUrl, String baseUrl) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('//')) return 'https:$trimmed';
    if (trimmed.startsWith('/')) return '$baseUrl$trimmed';
    return trimmed;
  }
}
