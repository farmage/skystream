import 'package:flutter/foundation.dart';

import '../../domain/entity/multimedia_item.dart';

/// Strongly-typed catalog identity separating Movie and TV TMDB ID spaces.
///
/// TMDB assigns numeric IDs independently for Movies and TV Series (e.g.
/// `movie:603` and `series:603` are distinct works). Using [MediaIdentity] for
/// deduplication, exclusions, and provenance prevents cross-catalog collisions.
@immutable
class MediaIdentity {
  final MultimediaContentType contentType;
  final int tmdbId;

  const MediaIdentity({required this.contentType, required this.tmdbId})
    : assert(tmdbId > 0, 'MediaIdentity.tmdbId must be positive');

  /// Runtime-validated constructor for untrusted/dynamic inputs.
  factory MediaIdentity.create({
    required MultimediaContentType contentType,
    required int tmdbId,
  }) {
    if (tmdbId <= 0) {
      throw ArgumentError.value(tmdbId, 'tmdbId', 'must be > 0');
    }
    if (contentType != MultimediaContentType.movie &&
        contentType != MultimediaContentType.series) {
      throw ArgumentError.value(
        contentType,
        'contentType',
        'MediaIdentity supports only movie or series',
      );
    }
    return MediaIdentity(contentType: contentType, tmdbId: tmdbId);
  }

  /// Parses strict typed JSON: `{"content_type": "movie"|"series"|"tv", "tmdb_id": 603}`.
  ///
  /// Never silently coerces unknown `content_type` values into `movie`.
  factory MediaIdentity.fromJson(Map<String, dynamic> json) {
    final rawType = json['content_type'];
    if (rawType is! String) {
      throw const FormatException(
        'MediaIdentity requires string "content_type"',
      );
    }
    final normalizedType = rawType.trim().toLowerCase();
    final MultimediaContentType contentType;
    switch (normalizedType) {
      case 'movie':
        contentType = MultimediaContentType.movie;
      case 'series':
      case 'tv':
        contentType = MultimediaContentType.series;
      default:
        throw FormatException('Unknown MediaIdentity content_type: "$rawType"');
    }

    final rawId = json['tmdb_id'];
    if (rawId is! int || rawId <= 0) {
      throw FormatException(
        'MediaIdentity requires positive integer "tmdb_id", got "$rawId"',
      );
    }

    return MediaIdentity(contentType: contentType, tmdbId: rawId);
  }

  /// Extracts a [MediaIdentity] from a [MultimediaItem], or `null` if the item
  /// lacks a positive TMDB ID or supported content type.
  static MediaIdentity? tryFromItem(MultimediaItem item) {
    final id = item.tmdbId;
    if (id == null || id <= 0) return null;
    if (item.contentType != MultimediaContentType.movie &&
        item.contentType != MultimediaContentType.series) {
      return null;
    }
    return MediaIdentity(contentType: item.contentType, tmdbId: id);
  }

  String get contentTypeWire =>
      contentType == MultimediaContentType.series ? 'series' : 'movie';

  /// Stable string key for diagnostic metadata maps (e.g. `movie:603`, `series:603`).
  String get wireKey => '$contentTypeWire:$tmdbId';

  Map<String, dynamic> toJson() => {
    'content_type': contentTypeWire,
    'tmdb_id': tmdbId,
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MediaIdentity &&
        other.contentType == contentType &&
        other.tmdbId == tmdbId;
  }

  @override
  int get hashCode => Object.hash(contentType, tmdbId);

  @override
  String toString() => 'MediaIdentity($wireKey)';
}
