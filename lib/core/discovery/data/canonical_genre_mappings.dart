import 'package:flutter/foundation.dart';

import '../domain/discovery_enums.dart';

/// Maps a stable canonical genre concept to catalog-specific TMDB genre IDs.
///
/// Movie and TV genre IDs are kept explicitly separate because TMDB assigns
/// different IDs to combined TV genres (e.g. `science_fiction` is `878` for
/// movies and `10765` "Sci-Fi & Fantasy" for TV) and omits certain genres from
/// one catalog (e.g. `horror` exists on movies only; `reality` on TV only).
@immutable
class GenreMapping {
  /// Stable snake_case canonical concept identifier owned by SkyStream.
  final String concept;

  /// Official TMDB Movie Genre ID (`GET /3/genre/movie/list`), or `null` if
  /// not represented as a TMDB movie genre.
  final int? movieId;

  /// Official TMDB TV Genre ID (`GET /3/genre/tv/list`), or `null` if not
  /// represented as a TMDB TV genre.
  final int? tvId;

  const GenreMapping({
    required this.concept,
    required this.movieId,
    required this.tvId,
  });

  /// Returns the TMDB genre ID for a single-media [target] (`movie` or `tv`).
  ///
  /// Throws [ArgumentError] if [target] is [MediaTarget.both]; use
  /// [CanonicalGenreRegistry.tryResolve] when handling `both`.
  int? idFor(MediaTarget target) {
    return switch (target) {
      MediaTarget.movie => movieId,
      MediaTarget.tv => tvId,
      MediaTarget.both => throw ArgumentError(
        'Use CanonicalGenreRegistry.tryResolve() for MediaTarget.both',
      ),
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GenreMapping &&
        other.concept == concept &&
        other.movieId == movieId &&
        other.tvId == tvId;
  }

  @override
  int get hashCode => Object.hash(concept, movieId, tvId);
}

/// Resolution result for a single canonical concept against a [MediaTarget].
@immutable
class GenreResolution {
  final String concept;
  final int? movieId;
  final int? tvId;

  const GenreResolution({
    required this.concept,
    required this.movieId,
    required this.tvId,
  });

  bool get hasMovieId => movieId != null;
  bool get hasTvId => tvId != null;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GenreResolution &&
        other.concept == concept &&
        other.movieId == movieId &&
        other.tvId == tvId;
  }

  @override
  int get hashCode => Object.hash(concept, movieId, tvId);
}

/// Batch resolution output for a list of canonical concepts against one catalog
/// (`movie` or `tv`), explicitly separating matched TMDB IDs, unresolved
/// concepts, and many-to-one collapsed concept groups (C2-01).
@immutable
class GenreBatchResolution {
  final List<int> ids;
  final List<String> unresolvedConcepts;

  /// Groups of two or more distinct canonical concepts that resolved to the
  /// same TMDB genre ID (e.g. `['science_fiction', 'fantasy']` -> TV `10765`).
  final List<List<String>> collapsedConceptGroups;

  const GenreBatchResolution({
    required this.ids,
    required this.unresolvedConcepts,
    this.collapsedConceptGroups = const [],
  });
}

/// Static, zero-network registry of canonical genre concepts verified against
/// TMDB's official `/3/genre/movie/list` (19 genres) and `/3/genre/tv/list`
/// (16 genres).
///
/// Strictly accepts canonical concept IDs only — unknown concepts resolve to
/// `null` and never fall back to a guessed genre.
class CanonicalGenreRegistry {
  CanonicalGenreRegistry._();

  static const List<GenreMapping> mappings = [
    // Shared exact Movie/TV IDs
    GenreMapping(concept: 'animation', movieId: 16, tvId: 16),
    GenreMapping(concept: 'comedy', movieId: 35, tvId: 35),
    GenreMapping(concept: 'crime', movieId: 80, tvId: 80),
    GenreMapping(concept: 'documentary', movieId: 99, tvId: 99),
    GenreMapping(concept: 'drama', movieId: 18, tvId: 18),
    GenreMapping(concept: 'family', movieId: 10751, tvId: 10751),
    GenreMapping(concept: 'mystery', movieId: 9648, tvId: 9648),
    GenreMapping(concept: 'western', movieId: 37, tvId: 37),

    // Divergent Movie vs TV IDs (TMDB combined TV genres)
    GenreMapping(concept: 'action', movieId: 28, tvId: 10759),
    GenreMapping(concept: 'adventure', movieId: 12, tvId: 10759),
    GenreMapping(concept: 'science_fiction', movieId: 878, tvId: 10765),
    GenreMapping(concept: 'fantasy', movieId: 14, tvId: 10765),
    GenreMapping(concept: 'war', movieId: 10752, tvId: 10768),

    // Movie-only TMDB genres
    GenreMapping(concept: 'history', movieId: 36, tvId: null),
    GenreMapping(concept: 'horror', movieId: 27, tvId: null),
    GenreMapping(concept: 'music', movieId: 10402, tvId: null),
    GenreMapping(concept: 'romance', movieId: 10749, tvId: null),
    GenreMapping(concept: 'thriller', movieId: 53, tvId: null),
    GenreMapping(concept: 'tv_movie', movieId: 10770, tvId: null),

    // TV-only TMDB genres
    GenreMapping(concept: 'kids', movieId: null, tvId: 10762),
    GenreMapping(concept: 'news', movieId: null, tvId: 10763),
    GenreMapping(concept: 'reality', movieId: null, tvId: 10764),
    GenreMapping(concept: 'soap', movieId: null, tvId: 10766),
    GenreMapping(concept: 'talk', movieId: null, tvId: 10767),
    GenreMapping(concept: 'politics', movieId: null, tvId: 10768),
  ];

  static final Map<String, GenreMapping> _byConcept = Map.unmodifiable({
    for (final m in mappings) m.concept: m,
  });

  /// All supported canonical concept IDs, suitable for structured output enums.
  static final List<String> allConcepts = List.unmodifiable([
    for (final m in mappings) m.concept,
  ]);

  /// Looks up the raw [GenreMapping] for a canonical [concept], or `null` if
  /// unknown.
  static GenreMapping? lookup(String concept) {
    final normalized = concept.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    return _byConcept[normalized];
  }

  /// Strictly resolves [concept] for [target].
  ///
  /// Returns `null` if:
  /// - [concept] is not a registered canonical concept, OR
  /// - [target] is [MediaTarget.movie] and `movieId == null`, OR
  /// - [target] is [MediaTarget.tv] and `tvId == null`.
  ///
  /// For [MediaTarget.both], returns a [GenreResolution] containing whichever
  /// catalog IDs exist (never `null` for a valid canonical concept).
  static GenreResolution? tryResolve(String concept, MediaTarget target) {
    final mapping = lookup(concept);
    if (mapping == null) return null;

    return switch (target) {
      MediaTarget.movie =>
        mapping.movieId == null
            ? null
            : GenreResolution(
                concept: mapping.concept,
                movieId: mapping.movieId,
                tvId: null,
              ),
      MediaTarget.tv =>
        mapping.tvId == null
            ? null
            : GenreResolution(
                concept: mapping.concept,
                movieId: null,
                tvId: mapping.tvId,
              ),
      MediaTarget.both => GenreResolution(
        concept: mapping.concept,
        movieId: mapping.movieId,
        tvId: mapping.tvId,
      ),
    };
  }

  /// Resolves a list of canonical [concepts] to deduplicated TMDB Movie IDs,
  /// preserving order and reporting any concepts without a movie mapping.
  static GenreBatchResolution resolveForMovie(Iterable<String> concepts) =>
      _resolveBatch(concepts, MediaTarget.movie);

  /// Resolves a list of canonical [concepts] to deduplicated TMDB TV IDs,
  /// preserving order and reporting any concepts without a TV mapping.
  static GenreBatchResolution resolveForTv(Iterable<String> concepts) =>
      _resolveBatch(concepts, MediaTarget.tv);

  static GenreBatchResolution _resolveBatch(
    Iterable<String> concepts,
    MediaTarget target,
  ) {
    final ids = <int>[];
    final conceptsById = <int, List<String>>{};
    final unresolved = <String>[];

    for (final raw in concepts) {
      final res = tryResolve(raw, target);
      final id = target == MediaTarget.movie ? res?.movieId : res?.tvId;
      if (id == null) {
        unresolved.add(raw);
        continue;
      }
      final bucket = conceptsById.putIfAbsent(id, () {
        ids.add(id);
        return <String>[];
      });
      if (!bucket.contains(res!.concept)) {
        bucket.add(res.concept);
      }
    }

    final collapsed = <List<String>>[
      for (final group in conceptsById.values)
        if (group.length > 1) List.unmodifiable(group),
    ];

    return GenreBatchResolution(
      ids: List.unmodifiable(ids),
      unresolvedConcepts: List.unmodifiable(unresolved),
      collapsedConceptGroups: List.unmodifiable(collapsed),
    );
  }
}
