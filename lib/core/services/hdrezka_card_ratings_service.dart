import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/entity/multimedia_item.dart';
import '../storage/extension_repository.dart';
import 'hdrezka_collections_service.dart';

class HdrezkaCardRatingsTarget {
  final String origin;
  final String filmId;

  const HdrezkaCardRatingsTarget({required this.origin, required this.filmId});

  String get cacheKey => '$origin#$filmId';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HdrezkaCardRatingsTarget &&
          runtimeType == other.runtimeType &&
          origin == other.origin &&
          filmId == other.filmId;

  @override
  int get hashCode => Object.hash(origin, filmId);
}

typedef QuickContentFetcher = Future<String?> Function(
  HdrezkaCardRatingsTarget target,
);

/// Politely fetches IMDb / Kinopoisk / HDRezka ratings for visible HDRezka
/// poster cards using the official lightweight `/engine/ajax/quick_content.php`
/// endpoint (anonymous POST, bounded concurrency, paced, in-memory cached).
class HdrezkaCardRatingsService {
  static const int _maxCacheEntries = 500;
  static const int _maxConcurrent = 2;
  static const Duration _requestPacing = Duration(milliseconds: 120);
  static const Duration _requestTimeout = Duration(seconds: 6);

  static const String _mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 6) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static final RegExp _urlPattern = RegExp(
    r'^(https?://[^/]+)/(?:films|series|cartoons|animation|show)/[^?#]*/(\d+)-[^/?#]+\.html(?:[?#].*)?$',
    caseSensitive: false,
  );

  static final RegExp _imdbPattern = RegExp(
    r'<span[^>]*class="[^"]*\bimdb\b[^"]*"[^>]*>[\s\S]*?<b[^>]*>\s*([0-9]+(?:[.,][0-9]+)?)\s*</b>',
    caseSensitive: false,
  );

  static final RegExp _kpPattern = RegExp(
    r'<span[^>]*class="[^"]*\bkp\b[^"]*"[^>]*>[\s\S]*?<b[^>]*>\s*([0-9]+(?:[.,][0-9]+)?)\s*</b>',
    caseSensitive: false,
  );

  static final RegExp _hdrezkaPattern = RegExp(
    r'<div[^>]*class="[^"]*\bb-content__bubble_rating\b[^"]*"[^>]*>[\s\S]*?<b[^>]*>\s*([0-9]+(?:[.,][0-9]+)?)\s*</b>',
    caseSensitive: false,
  );

  final Dio _dio;
  final QuickContentFetcher? _fetcher;
  final Duration _pacing;
  final String Function() _cookieResolver;

  final LinkedHashMap<String, CardRatings> _cache =
      LinkedHashMap<String, CardRatings>();
  final Map<String, Future<CardRatings>> _inFlight =
      <String, Future<CardRatings>>{};
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();
  int _activeRequests = 0;

  static String _emptyCookie() => '';

  HdrezkaCardRatingsService({
    Dio? dio,
    QuickContentFetcher? fetcher,
    Duration? pacing,
    String Function()? cookieResolver,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: _requestTimeout,
               receiveTimeout: _requestTimeout,
               responseType: ResponseType.plain,
               validateStatus: (status) => status != null && status < 500,
             ),
           ),
       _fetcher = fetcher,
       _pacing = pacing ?? _requestPacing,
       _cookieResolver = cookieResolver ?? _emptyCookie;

  /// Extracts mirror origin and numeric film ID from an HDRezka item URL,
  /// or returns `null` if [url] is not an HDRezka title URL.
  static HdrezkaCardRatingsTarget? extractTarget(String? url) {
    if (url == null || url.isEmpty) return null;
    final match = _urlPattern.firstMatch(url.trim());
    if (match == null) return null;
    final origin = match.group(1);
    final filmId = match.group(2);
    if (origin == null || filmId == null) return null;
    return HdrezkaCardRatingsTarget(origin: origin, filmId: filmId);
  }

  /// Parses IMDb, Kinopoisk, and HDRezka ratings from the HTML fragment
  /// returned by `/engine/ajax/quick_content.php`.
  @visibleForTesting
  static CardRatings parseQuickContentHtml(String html) {
    if (html.isEmpty) return CardRatings.empty;
    return CardRatings(
      imdb: _parseRatingMatch(_imdbPattern.firstMatch(html)),
      kinopoisk: _parseRatingMatch(_kpPattern.firstMatch(html)),
      hdrezka: _parseRatingMatch(_hdrezkaPattern.firstMatch(html)),
    );
  }

  static double? _parseRatingMatch(RegExpMatch? match) {
    final raw = match?.group(1)?.replaceAll(',', '.').trim();
    if (raw == null || raw.isEmpty) return null;
    final value = double.tryParse(raw);
    if (value == null || !value.isFinite || value <= 0 || value > 10) {
      return null;
    }
    return value;
  }

  CardRatings? getCached(String? url) {
    final target = extractTarget(url);
    if (target == null) return null;
    return _cache[target.cacheKey];
  }

  Future<CardRatings> fetchForUrl(String url) {
    final target = extractTarget(url);
    if (target == null) return Future<CardRatings>.value(CardRatings.empty);

    final cached = _cache[target.cacheKey];
    if (cached != null) {
      return Future<CardRatings>.value(cached);
    }

    final existing = _inFlight[target.cacheKey];
    if (existing != null) return existing;

    final future = _fetchQueued(target);
    _inFlight[target.cacheKey] = future;
    future.whenComplete(() => _inFlight.remove(target.cacheKey));
    return future;
  }

  Future<CardRatings> _fetchQueued(HdrezkaCardRatingsTarget target) async {
    await _acquireSlot();
    try {
      final html = _fetcher != null
          ? await _fetcher(target)
          : await _fetchViaDio(target);
      final parsed = html != null
          ? parseQuickContentHtml(html)
          : CardRatings.empty;
      _putCache(target.cacheKey, parsed);
      return parsed;
    } catch (_) {
      _putCache(target.cacheKey, CardRatings.empty);
      return CardRatings.empty;
    } finally {
      if (_pacing > Duration.zero) {
        await Future<void>.delayed(_pacing);
      }
      _releaseSlot();
    }
  }

  Map<String, String> _buildHeaders(
    HdrezkaCardRatingsTarget target, {
    required bool useAppHeaders,
  }) {
    final headers = <String, String>{
      'User-Agent': _mobileUserAgent,
      'X-Requested-With': 'XMLHttpRequest',
      'Origin': target.origin,
      'Referer': '${target.origin}/',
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

  Future<String?> _fetchViaDio(HdrezkaCardRatingsTarget target) async {
    final url = '${target.origin}/engine/ajax/quick_content.php';
    final data = 'id=${Uri.encodeQueryComponent(target.filmId)}&is_touch=1';
    final useApp = HdrezkaCollectionsService.shouldUseAppHeaders(target.origin);
    var response = await _dio.post<String>(
      url,
      data: data,
      options: Options(
        contentType: 'application/x-www-form-urlencoded; charset=UTF-8',
        headers: _buildHeaders(target, useAppHeaders: useApp),
      ),
    );
    if (response.statusCode == 403) {
      final retry = await _dio.post<String>(
        url,
        data: data,
        options: Options(
          contentType: 'application/x-www-form-urlencoded; charset=UTF-8',
          headers: _buildHeaders(target, useAppHeaders: !useApp),
        ),
      );
      if (retry.statusCode != 403) {
        HdrezkaCollectionsService.rememberAppHeaderMode(target.origin, !useApp);
        response = retry;
      }
    }
    if (response.statusCode != 200) return null;
    return response.data;
  }

  Future<void> _acquireSlot() {
    if (_activeRequests < _maxConcurrent) {
      _activeRequests++;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.add(completer);
    return completer.future;
  }

  void _releaseSlot() {
    if (_waiters.isNotEmpty) {
      final next = _waiters.removeFirst();
      next.complete();
    } else if (_activeRequests > 0) {
      _activeRequests--;
    }
  }

  void _putCache(String key, CardRatings value) {
    _cache.remove(key);
    _cache[key] = value;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}

final hdrezkaCardRatingsServiceProvider = Provider<HdrezkaCardRatingsService>((
  ref,
) {
  return HdrezkaCardRatingsService(
    cookieResolver: () {
      try {
        final extRepo = ref.read(extensionRepositoryProvider);
        return HdrezkaCollectionsService.resolveCookieFromStorage(
          extRepo.getExtensionData(
            '${HdrezkaCollectionsService.hdrezkaProviderId}:cookie',
          ),
          extRepo.getExtensionData(
            '${HdrezkaCollectionsService.hdrezkaProviderId}:session_cache',
          ),
        );
      } catch (_) {
        return '';
      }
    },
  );
});

final hdrezkaCardRatingsProvider =
    FutureProvider.family<CardRatings?, String>((ref, url) async {
      if (HdrezkaCardRatingsService.extractTarget(url) == null) {
        return null;
      }
      final service = ref.watch(hdrezkaCardRatingsServiceProvider);
      return service.fetchForUrl(url);
    });
