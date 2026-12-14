import 'package:dio/dio.dart';

import '../../config/tmdb_config.dart';
import '../../domain/entity/multimedia_item.dart';
import '../domain/discovery_enums.dart';
import '../domain/discovery_locale.dart';
import '../domain/media_identity.dart';
import 'execution_contracts.dart';

/// Dedicated TMDB executor for [SearchIntent.titleSearch].
///
/// Queries `/search/movie`, `/search/tv`, or both depending on [MediaTarget],
/// deduplicating and excluding strictly by typed [MediaIdentity].
abstract interface class TmdbTitleSearchExecutor {
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String title,
    required MediaTarget target,
    required DiscoveryLocale locale,
    Set<MediaIdentity> excludedIds = const {},
    CancelToken? cancelToken,
  });
}

class TmdbHttpTitleSearchExecutor implements TmdbTitleSearchExecutor {
  TmdbHttpTitleSearchExecutor({
    required Dio dio,
    String Function()? apiKeyProvider,
    this.maxResults = 20,
  }) : _dio = Dio(dio.options.copyWith(baseUrl: TmdbConfig.baseUrl)),
       _apiKeyProvider = apiKeyProvider ?? (() => TmdbConfig.apiKey) {
    if (maxResults < 1) {
      throw ArgumentError.value(maxResults, 'maxResults', 'must be >= 1');
    }
    _dio.httpClientAdapter = dio.httpClientAdapter;
    _dio.interceptors.addAll(dio.interceptors);
  }

  final Dio _dio;
  final String Function() _apiKeyProvider;
  final int maxResults;

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String title,
    required MediaTarget target,
    required DiscoveryLocale locale,
    Set<MediaIdentity> excludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    final query = title.trim();
    if (query.isEmpty) {
      return DiscoveryExecutionResult.unresolved(
        warnings: const ['empty_title_query'],
      );
    }

    final apiKey = _apiKeyProvider().trim();
    if (apiKey.isEmpty) {
      return DiscoveryExecutionResult.failed('tmdb_api_key_missing');
    }

    final targets = switch (target) {
      MediaTarget.movie => const [MediaTarget.movie],
      MediaTarget.tv => const [MediaTarget.tv],
      MediaTarget.both => const [MediaTarget.movie, MediaTarget.tv],
    };

    final entries = <({MultimediaItem item, double popularity, int index})>[];
    final seen = <MediaIdentity>{};
    final warnings = <String>[];
    var failedCatalogs = 0;
    String? lastErrorCode;

    for (final t in targets) {
      final isMovie = t == MediaTarget.movie;
      final path = isMovie ? '/search/movie' : '/search/tv';
      if (cancelToken?.isCancelled ?? false) {
        throw DioException(
          requestOptions: RequestOptions(path: path),
          type: DioExceptionType.cancel,
        );
      }

      try {
        final resp = await _dio.get<Map<String, dynamic>>(
          path,
          queryParameters: {
            'api_key': apiKey,
            'query': query,
            'language': locale.metadataLanguage,
            'include_adult': false,
            'page': 1,
          },
          cancelToken: cancelToken,
        );

        final rawList = resp.data?['results'];
        if (rawList is! List) continue;

        for (final raw in rawList) {
          if (raw is! Map) continue;
          final map = Map<String, dynamic>.from(raw);
          final id = map['id'];
          if (id is! int || id <= 0) continue;

          final contentType = isMovie
              ? MultimediaContentType.movie
              : MultimediaContentType.series;
          final identity = MediaIdentity(contentType: contentType, tmdbId: id);
          if (excludedIds.contains(identity) || !seen.add(identity)) continue;

          final normalized = <String, dynamic>{
            ...map,
            'media_type': isMovie ? 'movie' : 'tv',
          };
          final base = MultimediaItem.fromTmdbJson(normalized);
          final rawDate =
              ((isMovie ? map['release_date'] : map['first_air_date'])
                      as String?)
                  ?.trim() ??
              '';
          final parsedDate = rawDate.isEmpty
              ? null
              : DateTime.tryParse(rawDate);

          final item = MultimediaItem(
            title: base.title,
            url: 'tmdb://${isMovie ? 'movie' : 'tv'}/$id',
            posterUrl: base.posterUrl,
            bannerUrl: base.bannerUrl,
            description: base.description,
            contentType: contentType,
            year: parsedDate?.year,
            score: base.score,
            tmdbId: id,
            imdbId: base.imdbId,
          );
          final pop = (map['popularity'] as num?)?.toDouble() ?? 0.0;
          entries.add((
            item: item,
            popularity: pop.isFinite ? pop : 0.0,
            index: entries.length,
          ));
        }
      } on DioException catch (e) {
        if (CancelToken.isCancel(e)) rethrow;
        failedCatalogs++;
        final status = e.response?.statusCode;
        lastErrorCode = status != null ? 'http_$status' : 'network_error';
        warnings.add(
          'title_search_${isMovie ? 'movie' : 'tv'}_failed:$lastErrorCode',
        );
      } catch (_) {
        failedCatalogs++;
        lastErrorCode = 'unexpected_error';
        warnings.add(
          'title_search_${isMovie ? 'movie' : 'tv'}_failed:unexpected_error',
        );
      }
    }

    if (failedCatalogs == targets.length) {
      return DiscoveryExecutionResult.failed(
        lastErrorCode ?? 'title_search_failed',
        warnings: warnings,
      );
    }

    if (entries.isEmpty) {
      return DiscoveryExecutionResult.empty(warnings: warnings);
    }

    if (target == MediaTarget.both && targets.length == 2) {
      entries.sort((a, b) {
        final cmp = b.popularity.compareTo(a.popularity);
        if (cmp != 0) return cmp;
        return a.index.compareTo(b.index);
      });
    }

    final capped = entries.length > maxResults
        ? entries.sublist(0, maxResults)
        : entries;
    final items = [for (final e in capped) e.item];

    if (failedCatalogs > 0) {
      return DiscoveryExecutionResult.partial(items, warnings: warnings);
    }
    return DiscoveryExecutionResult.success(items, warnings: warnings);
  }
}
