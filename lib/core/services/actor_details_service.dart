import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:html/parser.dart' as html_parser;

import '../config/tmdb_config.dart';
import '../storage/extension_repository.dart';
import 'hdrezka_collections_service.dart';
import '../domain/entity/multimedia_item.dart';

class ActorCareerSection {
  final String title;
  final List<MultimediaItem> items;

  const ActorCareerSection({required this.title, required this.items});
}

class ActorProfile {
  final String name;
  final String? originalName;
  final String? photoUrl;
  final String? career;
  final String? birthDate;
  final String? birthPlace;
  final String? deathDate;
  final String? deathPlace;
  final String? height;
  final String? biography;
  final List<ActorCareerSection> careers;
  final bool isTmdbSource;

  const ActorProfile({
    required this.name,
    this.originalName,
    this.photoUrl,
    this.career,
    this.birthDate,
    this.birthPlace,
    this.deathDate,
    this.deathPlace,
    this.height,
    this.biography,
    this.careers = const [],
    this.isTmdbSource = false,
  });

  int get totalCredits {
    final seen = <String>{};
    for (final section in careers) {
      for (final item in section.items) {
        seen.add(item.url.isNotEmpty ? item.url : item.title);
      }
    }
    return seen.length;
  }

  List<MultimediaItem> get allUniqueItems {
    final seen = <String>{};
    final result = <MultimediaItem>[];
    for (final section in careers) {
      for (final item in section.items) {
        final key = item.url.isNotEmpty ? item.url : item.title;
        if (seen.add(key)) {
          result.add(item);
        }
      }
    }
    return result;
  }

  ActorProfile copyWith({
    String? name,
    String? originalName,
    String? photoUrl,
    String? career,
    String? birthDate,
    String? birthPlace,
    String? deathDate,
    String? deathPlace,
    String? height,
    String? biography,
    List<ActorCareerSection>? careers,
    bool? isTmdbSource,
  }) {
    return ActorProfile(
      name: name ?? this.name,
      originalName: originalName ?? this.originalName,
      photoUrl: photoUrl ?? this.photoUrl,
      career: career ?? this.career,
      birthDate: birthDate ?? this.birthDate,
      birthPlace: birthPlace ?? this.birthPlace,
      deathDate: deathDate ?? this.deathDate,
      deathPlace: deathPlace ?? this.deathPlace,
      height: height ?? this.height,
      biography: biography ?? this.biography,
      careers: careers ?? this.careers,
      isTmdbSource: isTmdbSource ?? this.isTmdbSource,
    );
  }
}

class ActorDetailsRequest {
  final String name;
  final String? photoUrl;
  final String? actorUrl;
  final int? tmdbPersonId;
  final String? providerId;

  const ActorDetailsRequest({
    required this.name,
    this.photoUrl,
    this.actorUrl,
    this.tmdbPersonId,
    this.providerId,
  });

  String get cacheKey {
    if (actorUrl != null && actorUrl!.isNotEmpty) {
      return 'url:${actorUrl!.trim()}::${providerId ?? ''}';
    }
    if (tmdbPersonId != null && tmdbPersonId! > 0) {
      return 'tmdb:$tmdbPersonId';
    }
    return 'name:${name.trim().toLowerCase()}';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ActorDetailsRequest &&
          runtimeType == other.runtimeType &&
          name == other.name &&
          photoUrl == other.photoUrl &&
          actorUrl == other.actorUrl &&
          tmdbPersonId == other.tmdbPersonId &&
          providerId == other.providerId;

  @override
  int get hashCode =>
      Object.hash(name, photoUrl, actorUrl, tmdbPersonId, providerId);
}

class ActorDetailsService {
  static const int _maxCacheEntries = 100;
  static const String _mobileUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 6) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

  static final RegExp _hdrezkaPersonPattern = RegExp(
    r'^(https?://[^/]+)/person/\d+-[^/?#]+/?',
    caseSensitive: false,
  );
  static final RegExp _yearPattern = RegExp(r'\b(19|20)\d{2}\b');

  final Dio _dio;
  final Dio _tmdbDio;
  final String Function() _cookieResolver;
  final LinkedHashMap<String, ActorProfile> _cache =
      LinkedHashMap<String, ActorProfile>();
  final Map<String, Future<ActorProfile>> _inFlight = {};

  static String _emptyCookie() => '';

  ActorDetailsService(Dio baseDio, {String Function()? cookieResolver})
    : _cookieResolver = cookieResolver ?? _emptyCookie,
      _dio = Dio(
        baseDio.options.copyWith(
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 12),
        ),
      ),
      _tmdbDio = Dio(
        baseDio.options.copyWith(
          baseUrl: TmdbConfig.baseUrl,
          connectTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 8),
        ),
      ) {
    _dio.httpClientAdapter = baseDio.httpClientAdapter;
    _tmdbDio.httpClientAdapter = baseDio.httpClientAdapter;
  }

  static bool isHdrezkaPersonUrl(String? url) {
    if (url == null || url.isEmpty) return false;
    return _hdrezkaPersonPattern.hasMatch(url.trim());
  }

  Future<ActorProfile> fetchProfile(ActorDetailsRequest request) {
    final key = request.cacheKey;
    final cached = _cache[key];
    if (cached != null) {
      return Future<ActorProfile>.value(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _fetchProfileUncached(request).then((profile) {
      _putCache(key, profile);
      return profile;
    });

    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key));
    return future;
  }

  Future<ActorProfile> _fetchProfileUncached(
    ActorDetailsRequest request,
  ) async {
    if (isHdrezkaPersonUrl(request.actorUrl)) {
      return _fetchFromHdrezkaUrl(
        request.actorUrl!.trim(),
        fallbackName: request.name,
        fallbackPhoto: request.photoUrl,
        providerId: request.providerId,
      );
    }

    if (request.tmdbPersonId != null && request.tmdbPersonId! > 0) {
      return _fetchFromTmdbPerson(
        request.tmdbPersonId!,
        fallbackName: request.name,
        fallbackPhoto: request.photoUrl,
      );
    }

    // Fallback when an older plugin did not populate actor.url: try TMDB search.
    final foundId = await _searchTmdbPersonId(request.name);
    if (foundId != null) {
      return _fetchFromTmdbPerson(
        foundId,
        fallbackName: request.name,
        fallbackPhoto: request.photoUrl,
      );
    }

    return ActorProfile(
      name: request.name,
      photoUrl: request.photoUrl,
    );
  }

  Future<ActorProfile> _fetchFromHdrezkaUrl(
    String url, {
    required String fallbackName,
    String? fallbackPhoto,
    String? providerId,
  }) async {
    final match = _hdrezkaPersonPattern.firstMatch(url);
    final origin = match?.group(1) ?? Uri.parse(url).origin;

    Map<String, String> buildHeaders(bool useAppHeaders) {
      final headers = <String, String>{
        'User-Agent': _mobileUserAgent,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7',
        'Referer': '$origin/',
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

    final useApp = HdrezkaCollectionsService.shouldUseAppHeaders(origin);
    var response = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: buildHeaders(useApp),
        validateStatus: (status) => status != null && status < 500,
      ),
    );
    if (response.statusCode == 403) {
      final retry = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: buildHeaders(!useApp),
          validateStatus: (status) => status != null && status < 500,
        ),
      );
      if (retry.statusCode != 403) {
        HdrezkaCollectionsService.rememberAppHeaderMode(origin, !useApp);
        response = retry;
      }
    }

    if (response.statusCode != 200 ||
        response.data == null ||
        response.data!.isEmpty) {
      throw DioException(
        requestOptions: response.requestOptions,
        response: response,
        message: 'Failed to load actor page (HTTP ${response.statusCode})',
      );
    }

    var profile = parseHdrezkaPersonHtml(
      response.data!,
      origin: origin,
      fallbackName: fallbackName,
      fallbackPhoto: fallbackPhoto,
      providerId: providerId,
    );

    // Best-effort narrative short biography from TMDB (non-blocking failure).
    if (TmdbConfig.apiKey.isNotEmpty &&
        (profile.biography == null || profile.biography!.isEmpty)) {
      final bio = await _fetchTmdbBiographyByName(
        profile.originalName?.isNotEmpty == true
            ? profile.originalName!
            : profile.name,
      );
      if (bio != null && bio.isNotEmpty) {
        profile = profile.copyWith(biography: bio);
      }
    }

    return profile;
  }

  @visibleForTesting
  static ActorProfile parseHdrezkaPersonHtml(
    String html, {
    required String origin,
    required String fallbackName,
    String? fallbackPhoto,
    String? providerId,
  }) {
    final doc = html_parser.parse(html);

    final rawName =
        doc.querySelector('.b-post__title h1 span.t1')?.text.trim() ??
        doc.querySelector('.b-post__title h1')?.text.trim();
    final name = (rawName != null && rawName.isNotEmpty)
        ? rawName
        : fallbackName;

    final rawOrig = doc
        .querySelector('.b-post__title h1 span.t2')
        ?.text
        .trim();
    final originalName =
        (rawOrig != null && rawOrig.isNotEmpty && rawOrig != name)
        ? rawOrig
        : null;

    final coverAnchorHref = doc
        .querySelector('.b-sidecover a')
        ?.attributes['href']
        ?.trim();
    final coverImgSrc = doc
        .querySelector('.b-sidecover img')
        ?.attributes['src']
        ?.trim();
    final String? photoUrl = _cleanPhotoUrl(coverAnchorHref, origin) ??
        _cleanPhotoUrl(coverImgSrc, origin) ??
        fallbackPhoto;

    String? career;
    String? birthDate;
    String? birthPlace;
    String? deathDate;
    String? deathPlace;
    String? height;

    final infoRows = doc.querySelectorAll('table.b-post__info tr');
    for (final row in infoRows) {
      final label = row.querySelector('td.l h2')?.text.trim();
      if (label == null || label.isEmpty) continue;
      final cells = row.querySelectorAll('td');
      if (cells.length < 2) continue;
      final value = _collapseWhitespace(cells.last.text);
      if (value.isEmpty) continue;

      switch (label) {
        case 'Карьера':
          career = value;
          break;
        case 'Дата рождения':
          birthDate = value;
          break;
        case 'Место рождения':
          birthPlace = value;
          break;
        case 'Дата смерти':
          deathDate = value;
          break;
        case 'Место смерти':
          deathPlace = value;
          break;
        case 'Рост':
          height = value;
          break;
      }
    }

    final careers = <ActorCareerSection>[];
    final careerNodes = doc.querySelectorAll('div.b-person__career');
    for (final sectionEl in careerNodes) {
      final heading = _collapseWhitespace(
        sectionEl.querySelector('h2')?.text ?? '',
      );
      if (heading.isEmpty) continue;

      final cards = sectionEl.querySelectorAll('.b-content__inline_item');
      final items = <MultimediaItem>[];
      final seenUrls = <String>{};

      for (final card in cards) {
        final linkEl = card.querySelector('.b-content__inline_item-link a');
        final title = _collapseWhitespace(linkEl?.text ?? '');
        if (title.isEmpty) continue;

        final rawUrl =
            card.attributes['data-url']?.trim() ??
            linkEl?.attributes['href']?.trim() ??
            '';
        final itemUrl = _resolveUrl(origin, rawUrl);
        if (itemUrl.isEmpty || !seenUrls.add(itemUrl)) continue;

        final rawPoster =
            card.querySelector('.b-content__inline_item-cover img')
                ?.attributes['src']
                ?.trim() ??
            '';
        final posterUrl = _resolveUrl(origin, rawPoster);

        final miscText =
            card.querySelector('.b-content__inline_item-link .misc')?.text ??
            '';
        final yearMatch = _yearPattern.firstMatch(miscText);
        final year = yearMatch != null ? int.tryParse(yearMatch.group(0)!) : null;

        final rawRating = card
            .querySelector('i.b-category-bestrating')
            ?.text
            .replaceAll('(', '')
            .replaceAll(')', '')
            .replaceAll(',', '.')
            .trim();
        final parsedRating = rawRating != null ? double.tryParse(rawRating) : null;
        final rezkaRating =
            (parsedRating != null && parsedRating > 0 && parsedRating <= 10)
            ? parsedRating
            : null;

        final contentType = _inferContentType(itemUrl);

        items.add(
          MultimediaItem(
            title: title,
            url: itemUrl,
            posterUrl: posterUrl,
            contentType: contentType,
            provider: providerId,
            year: year,
            score: rezkaRating,
            rezkaRating: rezkaRating,
          ),
        );
      }

      if (items.isNotEmpty) {
        careers.add(ActorCareerSection(title: heading, items: items));
      }
    }

    return ActorProfile(
      name: name,
      originalName: originalName,
      photoUrl: photoUrl,
      career: career,
      birthDate: birthDate,
      birthPlace: birthPlace,
      deathDate: deathDate,
      deathPlace: deathPlace,
      height: height,
      careers: careers,
      isTmdbSource: false,
    );
  }

  Future<String?> _fetchTmdbBiographyByName(String query) async {
    if (TmdbConfig.apiKey.isEmpty || query.trim().isEmpty) return null;
    try {
      final personId = await _searchTmdbPersonId(query);
      if (personId == null) return null;
      return await _fetchTmdbBiographyById(personId);
    } catch (_) {
      return null;
    }
  }

  Future<int?> _searchTmdbPersonId(String query) async {
    if (TmdbConfig.apiKey.isEmpty || query.trim().isEmpty) return null;
    try {
      final res = await _tmdbDio.get<Map<String, dynamic>>(
        '/search/person',
        queryParameters: {
          'api_key': TmdbConfig.apiKey,
          'query': query.trim(),
          'language': 'ru-RU',
          'include_adult': false,
        },
      );
      if (res.statusCode != 200 || res.data == null) return null;
      final results = res.data!['results'] as List?;
      if (results == null || results.isEmpty) return null;
      final first = results.first as Map<String, dynamic>;
      return (first['id'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchTmdbBiographyById(int personId) async {
    if (TmdbConfig.apiKey.isEmpty) return null;
    for (final lang in const ['ru-RU', 'en-US']) {
      try {
        final res = await _tmdbDio.get<Map<String, dynamic>>(
          '/person/$personId',
          queryParameters: {
            'api_key': TmdbConfig.apiKey,
            'language': lang,
          },
        );
        if (res.statusCode == 200 && res.data != null) {
          final bio = (res.data!['biography'] as String?)?.trim();
          if (bio != null && bio.isNotEmpty) {
            return bio;
          }
        }
      } catch (_) {
        // Try next language or return null.
      }
    }
    return null;
  }

  Future<ActorProfile> _fetchFromTmdbPerson(
    int personId, {
    required String fallbackName,
    String? fallbackPhoto,
  }) async {
    if (TmdbConfig.apiKey.isEmpty) {
      return ActorProfile(
        name: fallbackName,
        photoUrl: fallbackPhoto,
        isTmdbSource: true,
      );
    }

    final res = await _tmdbDio.get<Map<String, dynamic>>(
      '/person/$personId',
      queryParameters: {
        'api_key': TmdbConfig.apiKey,
        'language': 'ru-RU',
        'append_to_response': 'combined_credits',
      },
    );

    if (res.statusCode != 200 || res.data == null) {
      throw DioException(
        requestOptions: res.requestOptions,
        response: res,
        message: 'Failed to load TMDB person $personId',
      );
    }

    final data = res.data!;
    final name = (data['name'] as String?)?.trim();
    final profilePath = data['profile_path'] as String?;
    final photoUrl = (profilePath != null && profilePath.isNotEmpty)
        ? '${TmdbConfig.profileSizeUrl}$profilePath'
        : fallbackPhoto;

    var biography = (data['biography'] as String?)?.trim();
    if (biography == null || biography.isEmpty) {
      biography = await _fetchTmdbBiographyById(personId);
    }

    final birthday = (data['birthday'] as String?)?.trim();
    final deathday = (data['deathday'] as String?)?.trim();
    final placeOfBirth = (data['place_of_birth'] as String?)?.trim();
    final department = (data['known_for_department'] as String?)?.trim();

    final credits = data['combined_credits'] as Map<String, dynamic>?;
    final castList = (credits?['cast'] as List?) ?? const [];
    final crewList = (credits?['crew'] as List?) ?? const [];

    final careers = <ActorCareerSection>[];
    final actingItems = _parseTmdbCredits(castList);
    if (actingItems.isNotEmpty) {
      careers.add(ActorCareerSection(title: 'Актер', items: actingItems));
    }

    final crewByJob = <String, List<dynamic>>{};
    for (final raw in crewList) {
      if (raw is! Map<String, dynamic>) continue;
      final job = (raw['job'] as String?) ?? '';
      final localizedJob = switch (job) {
        'Director' => 'Режиссер',
        'Producer' || 'Executive Producer' => 'Продюсер',
        'Writer' || 'Screenplay' => 'Сценарист',
        _ => null,
      };
      if (localizedJob != null) {
        crewByJob.putIfAbsent(localizedJob, () => []).add(raw);
      }
    }
    for (final entry in crewByJob.entries) {
      final parsed = _parseTmdbCredits(entry.value);
      if (parsed.isNotEmpty) {
        careers.add(ActorCareerSection(title: entry.key, items: parsed));
      }
    }

    return ActorProfile(
      name: (name != null && name.isNotEmpty) ? name : fallbackName,
      photoUrl: photoUrl,
      career: _localizeDepartment(department),
      birthDate: birthday != null && birthday.isNotEmpty ? birthday : null,
      birthPlace:
          placeOfBirth != null && placeOfBirth.isNotEmpty ? placeOfBirth : null,
      deathDate: deathday != null && deathday.isNotEmpty ? deathday : null,
      biography: biography,
      careers: careers,
      isTmdbSource: true,
    );
  }

  List<MultimediaItem> _parseTmdbCredits(List<dynamic> rawCredits) {
    final scored = <(double, MultimediaItem)>[];
    final seenIds = <String>{};

    for (final raw in rawCredits) {
      if (raw is! Map<String, dynamic>) continue;
      final mediaType = (raw['media_type'] as String?) ?? 'movie';
      if (mediaType != 'movie' && mediaType != 'tv') continue;

      final id = (raw['id'] as num?)?.toInt();
      if (id == null || !seenIds.add('$mediaType:$id')) continue;

      final title =
          ((raw['title'] ?? raw['name'] ?? raw['original_title'] ?? '')
                  as String)
              .trim();
      if (title.isEmpty) continue;

      final posterPath = raw['poster_path'] as String?;
      final posterUrl = (posterPath != null && posterPath.isNotEmpty)
          ? '${TmdbConfig.posterSizeUrl}$posterPath'
          : '';
      final dateStr =
          ((raw['release_date'] ?? raw['first_air_date'] ?? '') as String)
              .trim();
      final year = dateStr.length >= 4 ? int.tryParse(dateStr.substring(0, 4)) : null;
      final voteAverage = (raw['vote_average'] as num?)?.toDouble();
      final score = (voteAverage != null && voteAverage > 0) ? voteAverage : null;
      final popularity = (raw['popularity'] as num?)?.toDouble() ?? 0.0;

      scored.add((
        popularity,
        MultimediaItem(
          title: title,
          url: 'tmdb://$mediaType/$id',
          posterUrl: posterUrl,
          contentType: mediaType == 'tv'
              ? MultimediaContentType.series
              : MultimediaContentType.movie,
          year: year,
          score: score,
          tmdbId: id,
          source: 'tmdb',
        ),
      ));
    }

    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return scored.map((e) => e.$2).toList();
  }

  static String? _localizeDepartment(String? dept) {
    if (dept == null || dept.isEmpty) return null;
    return switch (dept) {
      'Acting' => 'Актер',
      'Directing' => 'Режиссер',
      'Production' => 'Продюсер',
      'Writing' => 'Сценарист',
      _ => dept,
    };
  }

  static MultimediaContentType _inferContentType(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('/series/')) return MultimediaContentType.series;
    if (lower.contains('/animation/')) return MultimediaContentType.anime;
    return MultimediaContentType.movie;
  }

  static String? _cleanPhotoUrl(String? raw, String origin) {
    if (raw == null || raw.isEmpty) return null;
    final lower = raw.toLowerCase();
    if (lower.contains('nopersonphoto') || lower.contains('noavatar')) {
      return null;
    }
    final resolved = _resolveUrl(origin, raw);
    return resolved.isEmpty ? null : resolved;
  }

  static String _resolveUrl(String origin, String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    if (trimmed.startsWith('//')) {
      return 'https:$trimmed';
    }
    if (trimmed.startsWith('/')) {
      return '$origin$trimmed';
    }
    return '$origin/$trimmed';
  }

  static String _collapseWhitespace(String text) {
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  void _putCache(String key, ActorProfile value) {
    _cache.remove(key);
    _cache[key] = value;
    while (_cache.length > _maxCacheEntries) {
      _cache.remove(_cache.keys.first);
    }
  }
}

final actorDetailsServiceProvider = Provider<ActorDetailsService>((ref) {
  return ActorDetailsService(
    Dio(),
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

final actorDetailsProvider = FutureProvider.autoDispose
    .family<ActorProfile, ActorDetailsRequest>((ref, request) {
      final service = ref.watch(actorDetailsServiceProvider);
      return service.fetchProfile(request);
    });
