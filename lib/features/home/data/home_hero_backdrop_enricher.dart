import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/tmdb_config.dart';
import '../../../core/domain/entity/multimedia_item.dart';
import '../../../core/network/dio_client_provider.dart';
import '../../../core/services/tmdb_service.dart';
import '../../explore/data/explore_tmdb_provider.dart';

/// Resolved widescreen hero artwork for a provider item that only supplied
/// a vertical poster thumbnail.
class ResolvedHeroArtwork {
  final String? bannerUrl;
  final String? logoUrl;

  const ResolvedHeroArtwork({this.bannerUrl, this.logoUrl});

  bool get isEmpty =>
      (bannerUrl == null || bannerUrl!.isEmpty) &&
      (logoUrl == null || logoUrl!.isEmpty);
}

final homeHeroBackdropEnricherProvider = Provider<HomeHeroBackdropEnricher>((
  ref,
) {
  return HomeHeroBackdropEnricher(
    dio: ref.watch(dioClientProvider),
    tmdbService: ref.watch(tmdbServiceProvider),
  );
});

/// Enriches Home hero carousel items that lack a dedicated widescreen
/// [MultimediaItem.bannerUrl] (or where `bannerUrl == posterUrl`) using:
/// 1. TMDB (`TmdbService.multiSearch` + `getDetailsForCarousel`) when a TMDB
///    API key is configured,
/// 2. Zero-key Cinemeta catalog search -> MetaHub 16:9 HD backdrop/logo,
/// 3. Zero-key IMDb suggestion API -> MetaHub 16:9 HD backdrop/logo.
///
/// Makes zero requests to the active content provider (e.g. HDRezka) and
/// caches results in memory per `(contentType, title, year)` so returning to
/// Home is instant.
class HomeHeroBackdropEnricher {
  static const Duration _lookupTimeout = Duration(seconds: 4);
  static const Duration _headTimeout = Duration(seconds: 3);
  static const int _maxCacheEntries = 200;

  static final RegExp _trailingParenRe = RegExp(r'\s*\([^)]*\)\s*$');
  static final RegExp _yearRe = RegExp(r'\b(19|20)\d{2}\b');
  static final RegExp _imdbIdRe = RegExp(r'^tt\d+$');

  final Dio _dio;
  final TmdbService? _tmdbService;
  final Map<String, ResolvedHeroArtwork> _cache = {};

  HomeHeroBackdropEnricher({required Dio dio, TmdbService? tmdbService})
    : _dio = dio,
      _tmdbService = tmdbService;

  /// Returns true when [item] has no dedicated widescreen backdrop.
  static bool needsBackdrop(MultimediaItem item) {
    final banner = item.bannerUrl?.trim();
    if (banner == null || banner.isEmpty) return true;
    return banner == item.posterUrl.trim();
  }

  /// Extracts clean lookup queries from a provider title, splitting
  /// slash-separated aliases (e.g. `"Гангстерленд / МобЛенд"` ->
  /// `["Гангстерленд", "МобЛенд"]`) and stripping trailing parenthetical tags.
  @visibleForTesting
  static List<String> candidateQueriesForTitle(String rawTitle) {
    final trimmed = rawTitle.trim();
    if (trimmed.isEmpty) return const [];

    final results = <String>[];
    final seen = <String>{};

    void addCandidate(String value) {
      var cleaned = value.trim();
      while (_trailingParenRe.hasMatch(cleaned)) {
        cleaned = cleaned.replaceFirst(_trailingParenRe, '').trim();
      }
      if (cleaned.length < 2) return;
      final key = cleaned.toLowerCase();
      if (seen.add(key)) {
        results.add(cleaned);
      }
    }

    final parts = trimmed.split(RegExp(r'\s*/\s*'));
    if (parts.length > 1) {
      for (final part in parts) {
        addCandidate(part);
      }
    }
    addCandidate(trimmed);
    return results;
  }

  /// Enriches up to [maxItems] items in [items] using a bounded worker pool
  /// ([maxConcurrency]), processing from index `0` upwards.
  ///
  /// When [onItemResolved] is provided, it is invoked immediately as each item's
  /// artwork resolves. When [isCancelled] returns `true`, remaining items are
  /// skipped and `null` is returned.
  Future<List<MultimediaItem>?> enrichHeroItems(
    List<MultimediaItem> items, {
    int maxItems = 7,
    int maxConcurrency = 2,
    void Function(int index, ResolvedHeroArtwork artwork)? onItemResolved,
    bool Function()? isCancelled,
  }) async {
    if (items.isEmpty || maxItems <= 0) return null;
    final limit = items.length < maxItems ? items.length : maxItems;
    final updated = List<MultimediaItem>.from(items);
    var changed = false;
    var nextIndex = 0;
    final workerCount = maxConcurrency < 1
        ? 1
        : (maxConcurrency < limit ? maxConcurrency : limit);

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) return;
        final index = nextIndex;
        if (index >= limit) return;
        nextIndex++;

        final item = items[index];
        if (!needsBackdrop(item)) continue;

        final artwork = await resolveArtwork(item);
        if (isCancelled?.call() == true) return;
        if (artwork.isEmpty) continue;

        final nextBanner =
            (artwork.bannerUrl != null && artwork.bannerUrl!.isNotEmpty)
            ? artwork.bannerUrl
            : item.bannerUrl;
        final nextLogo =
            (item.logoUrl == null || item.logoUrl!.isEmpty) &&
                artwork.logoUrl != null &&
                artwork.logoUrl!.isNotEmpty
            ? artwork.logoUrl
            : item.logoUrl;

        if (nextBanner != item.bannerUrl || nextLogo != item.logoUrl) {
          updated[index] = item.copyWith(
            bannerUrl: nextBanner,
            logoUrl: nextLogo,
          );
          changed = true;
          onItemResolved?.call(index, artwork);
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    if (isCancelled?.call() == true) return null;
    return changed ? updated : null;
  }

  /// Resolves widescreen backdrop (and optional logo) for a single [item].
  Future<ResolvedHeroArtwork> resolveArtwork(MultimediaItem item) async {
    final queries = candidateQueriesForTitle(item.title);
    if (queries.isEmpty) return const ResolvedHeroArtwork();

    final cacheKey =
        '${item.contentType.name}|${item.title.trim().toLowerCase()}|${item.year ?? ''}';
    final cached = _cache[cacheKey];
    if (cached != null) return cached;

    ResolvedHeroArtwork resolved = const ResolvedHeroArtwork();

    // 1. TMDB (when an API key is configured)
    if (_tmdbService != null && TmdbConfig.apiKey.isNotEmpty) {
      resolved = await _resolveViaTmdb(item, queries);
    }

    // 2. Zero-key Cinemeta / IMDb Suggestion -> MetaHub 16:9 HD
    if (resolved.bannerUrl == null) {
      final ttId =
          await _resolveImdbIdViaCinemeta(item, queries) ??
          await _resolveImdbIdViaImdbSuggest(item, queries);
      if (ttId != null) {
        final metahub = await _verifyMetahubArtwork(ttId);
        if (!metahub.isEmpty) {
          resolved = ResolvedHeroArtwork(
            bannerUrl: resolved.bannerUrl ?? metahub.bannerUrl,
            logoUrl: resolved.logoUrl,
          );
        }
      }
    }

    if (_cache.length >= _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[cacheKey] = resolved;
    return resolved;
  }

  Future<ResolvedHeroArtwork> _resolveViaTmdb(
    MultimediaItem item,
    List<String> queries,
  ) async {
    final tmdb = _tmdbService;
    if (tmdb == null) return const ResolvedHeroArtwork();

    final wantSeries = _isSeriesType(item.contentType);
    for (final query in queries) {
      try {
        final results = await tmdb
            .multiSearch(query: query, language: 'ru-RU')
            .timeout(_lookupTimeout);
        final match = _pickBestTmdbMatch(
          results,
          wantSeries: wantSeries,
          year: item.year,
        );
        if (match == null) continue;

        final banner = match.bannerUrl;
        String? logo = match.logoUrl;
        if ((logo == null || logo.isEmpty) && match.id > 0) {
          final mediaType = match.contentType == MultimediaContentType.series
              ? 'tv'
              : 'movie';
          final details = await tmdb
              .getDetailsForCarousel(match.id, mediaType, language: 'ru-RU')
              .timeout(_lookupTimeout, onTimeout: () => null);
          final images = details?['images'] as Map<String, dynamic>?;
          final rawLogos = images?['logos'] as List<dynamic>?;
          if (rawLogos != null && rawLogos.isNotEmpty) {
            final logos = rawLogos.whereType<Map<String, dynamic>>().toList();
            if (logos.isNotEmpty) {
              logo = TmdbService.pickBestLogo(logos, 'ru-RU');
            }
          }
        }
        return ResolvedHeroArtwork(bannerUrl: banner, logoUrl: logo);
      } catch (_) {
        // Fall through to next query / zero-key resolvers.
      }
    }
    return const ResolvedHeroArtwork();
  }

  static MultimediaItem? _pickBestTmdbMatch(
    List<MultimediaItem> candidates, {
    required bool wantSeries,
    int? year,
  }) {
    MultimediaItem? best;
    var bestScore = -1;

    for (final c in candidates) {
      final banner = c.bannerUrl?.trim();
      if (banner == null || banner.isEmpty || banner == c.posterUrl.trim()) {
        continue;
      }
      if (year != null) {
        if (c.year == null || (c.year! - year).abs() > 1) {
          continue;
        }
      }
      final isSeries = _isSeriesType(c.contentType);
      var score = 0;
      if (isSeries == wantSeries) score += 10;
      if (year != null && c.year != null) {
        score += (c.year! == year) ? 20 : 12;
      }
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    return bestScore >= 0 ? best : null;
  }

  Future<String?> _resolveImdbIdViaCinemeta(
    MultimediaItem item,
    List<String> queries,
  ) async {
    final cinemetaType = _isSeriesType(item.contentType) ? 'series' : 'movie';
    for (final query in queries) {
      try {
        final encoded = Uri.encodeComponent(query);
        final response = await _dio
            .get<Map<String, dynamic>>(
              'https://v3-cinemeta.strem.io/catalog/$cinemetaType/top/search=$encoded.json',
              options: Options(
                receiveTimeout: _lookupTimeout,
                sendTimeout: _lookupTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_lookupTimeout);

        if (response.statusCode != 200 || response.data == null) continue;
        final metas = response.data!['metas'] as List<dynamic>?;
        if (metas == null || metas.isEmpty) continue;

        final ttId = pickBestCinemetaImdbId(metas, year: item.year);
        if (ttId != null) return ttId;
      } catch (_) {
        // Ignore and try next query or IMDb suggestion fallback.
      }
    }
    return null;
  }

  @visibleForTesting
  static String? pickBestCinemetaImdbId(List<dynamic> metas, {int? year}) {
    String? bestId;
    var bestScore = -100;

    for (var i = 0; i < metas.length && i < 8; i++) {
      final raw = metas[i];
      if (raw is! Map) continue;
      final id = (raw['imdb_id'] ?? raw['id'])?.toString().trim();
      if (id == null || !_imdbIdRe.hasMatch(id)) continue;

      final releaseInfo = (raw['releaseInfo'] ?? raw['year'])?.toString() ?? '';
      final parsedYear = _parseFirstYear(releaseInfo);
      if (year != null) {
        if (parsedYear == null || (parsedYear - year).abs() > 1) {
          continue;
        }
      }
      var score = 10 - i; // Slight preference for higher-ranked hit
      if (year != null && parsedYear != null) {
        score += (parsedYear == year) ? 25 : 15;
      }

      if (score > bestScore) {
        bestScore = score;
        bestId = id;
      }
    }
    return bestId;
  }

  Future<String?> _resolveImdbIdViaImdbSuggest(
    MultimediaItem item,
    List<String> queries,
  ) async {
    final wantSeries = _isSeriesType(item.contentType);
    for (final query in queries) {
      try {
        final encoded = Uri.encodeComponent(query.toLowerCase());
        final response = await _dio
            .get<Map<String, dynamic>>(
              'https://v3.sg.media-imdb.com/suggestion/x/$encoded.json',
              options: Options(
                receiveTimeout: _lookupTimeout,
                sendTimeout: _lookupTimeout,
                validateStatus: (s) => s != null && s < 500,
              ),
            )
            .timeout(_lookupTimeout);

        if (response.statusCode != 200 || response.data == null) continue;
        final list = response.data!['d'] as List<dynamic>?;
        if (list == null || list.isEmpty) continue;

        final ttId = pickBestImdbSuggestId(
          list,
          wantSeries: wantSeries,
          year: item.year,
        );
        if (ttId != null) return ttId;
      } catch (_) {
        // Ignore and try next query.
      }
    }
    return null;
  }

  @visibleForTesting
  static String? pickBestImdbSuggestId(
    List<dynamic> items, {
    required bool wantSeries,
    int? year,
  }) {
    String? bestId;
    var bestScore = -100;

    for (var i = 0; i < items.length && i < 8; i++) {
      final raw = items[i];
      if (raw is! Map) continue;
      final id = raw['id']?.toString().trim();
      if (id == null || !_imdbIdRe.hasMatch(id)) continue;

      final qid = (raw['qid'] ?? raw['q'])?.toString().toLowerCase() ?? '';
      // Skip non-title results like video games or podcasts if clearly marked.
      if (qid.contains('game') || qid.contains('podcast')) continue;

      final isSeriesHit =
          qid.contains('tvseries') ||
          qid.contains('tvminiseries') ||
          qid.contains('tv series') ||
          qid.contains('tv mini');
      final isMovieHit =
          qid == 'movie' ||
          qid == 'feature' ||
          qid == 'short' ||
          qid == 'tvshort' ||
          qid.contains('tvmovie') ||
          qid.contains('tv movie') ||
          qid.contains('tv short');

      final hitYear = raw['y'] is int
          ? raw['y'] as int
          : int.tryParse(raw['y']?.toString() ?? '');
      if (year != null) {
        if (hitYear == null || (hitYear - year).abs() > 1) {
          continue;
        }
      }

      var score = 10 - i;
      if (wantSeries && isSeriesHit) {
        score += 12;
      } else if (!wantSeries && isMovieHit) {
        score += 12;
      } else if (wantSeries && isMovieHit) {
        score -= 6;
      } else if (!wantSeries && isSeriesHit) {
        score -= 6;
      }

      if (year != null && hitYear != null) {
        score += (hitYear == year) ? 25 : 15;
      }

      if (score > bestScore) {
        bestScore = score;
        bestId = id;
      }
    }

    return bestId;
  }

  Future<ResolvedHeroArtwork> _verifyMetahubArtwork(String ttId) async {
    final largeUrl = 'https://images.metahub.space/background/large/$ttId/img';
    final mediumUrl =
        'https://images.metahub.space/background/medium/$ttId/img';

    String? banner;
    if (await _isReachableImage(largeUrl)) {
      banner = largeUrl;
    } else if (await _isReachableImage(mediumUrl)) {
      banner = mediumUrl;
    }

    return ResolvedHeroArtwork(bannerUrl: banner);
  }

  Future<bool> _isReachableImage(String url) async {
    try {
      final response = await _dio
          .head<void>(
            url,
            options: Options(
              receiveTimeout: _headTimeout,
              sendTimeout: _headTimeout,
              validateStatus: (s) => s != null && s < 500,
            ),
          )
          .timeout(_headTimeout);
      if (response.statusCode != 200) return false;
      final contentType =
          response.headers.value(Headers.contentTypeHeader)?.toLowerCase() ??
          '';
      return contentType.isEmpty || contentType.startsWith('image/');
    } catch (_) {
      return false;
    }
  }

  static bool _isSeriesType(MultimediaContentType type) =>
      type == MultimediaContentType.series ||
      type == MultimediaContentType.anime;

  static int? _parseFirstYear(String text) {
    final match = _yearRe.firstMatch(text);
    return match != null ? int.tryParse(match.group(0)!) : null;
  }
}
