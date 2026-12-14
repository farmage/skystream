import 'package:flutter/foundation.dart';

/// Separated language and regional parameters for language-independent search.
///
/// Keeps UI locale, query language, catalog metadata language, content
/// original language, and regional release/certificate locale strictly
/// decoupled so multilingual queries work predictably without script regexes.
@immutable
class DiscoveryLocale {
  /// Locale of the application interface (e.g. `en-US`, `es-ES`, `ru-RU`).
  final String uiLocale;

  /// Detected or declared language of the user's current query (e.g. `es`, `ru`).
  final String queryLanguage;

  /// Language requested for catalog metadata / localized titles (e.g. `es-ES`).
  final String metadataLanguage;

  /// Optional ISO 639-1 original language filter for content (e.g. `ko`, `ja`).
  ///
  /// Must only be set when the user explicitly requests content produced in a
  /// specific language — never inferred from [queryLanguage].
  final String? originalLanguage;

  /// Optional ISO 3166-1 alpha-2 region code (e.g. `US`, `ES`).
  ///
  /// Applied selectively since TMDB `region` affects release dates and ratings.
  final String? region;

  const DiscoveryLocale({
    required this.uiLocale,
    required this.queryLanguage,
    required this.metadataLanguage,
    this.originalLanguage,
    this.region,
  });

  factory DiscoveryLocale.fromJson(Map<String, dynamic> json) {
    final uiLocale = _requireNonEmptyString(json, 'ui_locale');
    final queryLanguage = _requireNonEmptyString(json, 'query_language');
    final metadataLanguage = _requireNonEmptyString(json, 'metadata_language');
    return DiscoveryLocale(
      uiLocale: uiLocale,
      queryLanguage: queryLanguage,
      metadataLanguage: metadataLanguage,
      originalLanguage: _optionalTrimmedString(json['original_language']),
      region: _optionalTrimmedString(json['region']),
    );
  }

  Map<String, dynamic> toJson() => {
    'ui_locale': uiLocale,
    'query_language': queryLanguage,
    'metadata_language': metadataLanguage,
    'original_language': originalLanguage,
    'region': region,
  };

  DiscoveryLocale copyWith({
    String? uiLocale,
    String? queryLanguage,
    String? metadataLanguage,
    String? Function()? originalLanguage,
    String? Function()? region,
  }) {
    return DiscoveryLocale(
      uiLocale: uiLocale ?? this.uiLocale,
      queryLanguage: queryLanguage ?? this.queryLanguage,
      metadataLanguage: metadataLanguage ?? this.metadataLanguage,
      originalLanguage: originalLanguage != null
          ? originalLanguage()
          : this.originalLanguage,
      region: region != null ? region() : this.region,
    );
  }

  static String _requireNonEmptyString(Map<String, dynamic> json, String key) {
    final raw = json[key];
    if (raw is! String || raw.trim().isEmpty) {
      throw FormatException('DiscoveryLocale requires non-empty "$key"');
    }
    return raw.trim();
  }

  static String? _optionalTrimmedString(Object? raw) {
    if (raw == null) return null;
    if (raw is! String) {
      throw FormatException('Expected String or null, got ${raw.runtimeType}');
    }
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DiscoveryLocale &&
        other.uiLocale == uiLocale &&
        other.queryLanguage == queryLanguage &&
        other.metadataLanguage == metadataLanguage &&
        other.originalLanguage == originalLanguage &&
        other.region == region;
  }

  @override
  int get hashCode => Object.hash(
    uiLocale,
    queryLanguage,
    metadataLanguage,
    originalLanguage,
    region,
  );

  @override
  String toString() =>
      'DiscoveryLocale(uiLocale: $uiLocale, queryLanguage: $queryLanguage, '
      'metadataLanguage: $metadataLanguage, '
      'originalLanguage: $originalLanguage, region: $region)';
}
