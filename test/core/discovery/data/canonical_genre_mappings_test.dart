import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/data/canonical_genre_mappings.dart';
import 'package:skystream/core/discovery/domain/discovery_enums.dart';

void main() {
  // Official TMDB /3/genre/movie/list (19 genres) and /3/genre/tv/list (16 genres).
  const officialTmdbMovieIds = <int>{
    28,
    12,
    16,
    35,
    80,
    99,
    18,
    10751,
    14,
    36,
    27,
    10402,
    9648,
    10749,
    878,
    10770,
    53,
    10752,
    37,
  };
  const officialTmdbTvIds = <int>{
    10759,
    16,
    35,
    80,
    99,
    18,
    10751,
    10762,
    9648,
    10763,
    10764,
    10765,
    10766,
    10767,
    10768,
    37,
  };

  group('CanonicalGenreRegistry integrity', () {
    test('covers every official TMDB movie and TV genre ID with unique canonical concepts', () {
      final concepts = <String>{};
      final mappedMovieIds = <int>{};
      final mappedTvIds = <int>{};

      for (final mapping in CanonicalGenreRegistry.mappings) {
        expect(
          concepts.add(mapping.concept),
          isTrue,
          reason: 'Duplicate concept: ${mapping.concept}',
        );
        expect(
          mapping.movieId != null || mapping.tvId != null,
          isTrue,
          reason: 'Concept ${mapping.concept} must map to at least one catalog',
        );
        if (mapping.movieId != null) {
          expect(officialTmdbMovieIds, contains(mapping.movieId));
          mappedMovieIds.add(mapping.movieId!);
        }
        if (mapping.tvId != null) {
          expect(officialTmdbTvIds, contains(mapping.tvId));
          mappedTvIds.add(mapping.tvId!);
        }
      }

      expect(mappedMovieIds, equals(officialTmdbMovieIds));
      expect(mappedTvIds, equals(officialTmdbTvIds));
    });

    test('resolves every concept explicitly for movie, tv, and both', () {
      for (final mapping in CanonicalGenreRegistry.mappings) {
        final movieRes = CanonicalGenreRegistry.tryResolve(
          mapping.concept,
          MediaTarget.movie,
        );
        final tvRes = CanonicalGenreRegistry.tryResolve(
          mapping.concept,
          MediaTarget.tv,
        );
        final bothRes = CanonicalGenreRegistry.tryResolve(
          mapping.concept,
          MediaTarget.both,
        );

        if (mapping.movieId != null) {
          expect(movieRes, isNotNull);
          expect(movieRes!.movieId, mapping.movieId);
          expect(movieRes.tvId, isNull);
        } else {
          expect(movieRes, isNull);
        }

        if (mapping.tvId != null) {
          expect(tvRes, isNotNull);
          expect(tvRes!.tvId, mapping.tvId);
          expect(tvRes.movieId, isNull);
        } else {
          expect(tvRes, isNull);
        }

        expect(bothRes, isNotNull);
        expect(bothRes!.movieId, mapping.movieId);
        expect(bothRes.tvId, mapping.tvId);
      }
    });
  });

  group('Divergent Movie vs TV mappings and strict unknown handling', () {
    test('separates divergent TMDB Movie and TV IDs accurately', () {
      expect(
        CanonicalGenreRegistry.tryResolve(
          'science_fiction',
          MediaTarget.movie,
        )?.movieId,
        878,
      );
      expect(
        CanonicalGenreRegistry.tryResolve(
          'science_fiction',
          MediaTarget.tv,
        )?.tvId,
        10765,
      );
      expect(
        CanonicalGenreRegistry.tryResolve('action', MediaTarget.movie)?.movieId,
        28,
      );
      expect(
        CanonicalGenreRegistry.tryResolve('action', MediaTarget.tv)?.tvId,
        10759,
      );
      expect(
        CanonicalGenreRegistry.tryResolve('war', MediaTarget.movie)?.movieId,
        10752,
      );
      expect(
        CanonicalGenreRegistry.tryResolve('war', MediaTarget.tv)?.tvId,
        10768,
      );
    });

    test(
      'returns null for unknown concepts and free-form localized strings',
      () {
        for (final unknown in const [
          '',
          '   ',
          'sci-fi',
          'фантастика',
          'ciencia ficción',
          'space_opera',
          '878',
        ]) {
          expect(
            CanonicalGenreRegistry.tryResolve(unknown, MediaTarget.movie),
            isNull,
          );
          expect(
            CanonicalGenreRegistry.tryResolve(unknown, MediaTarget.tv),
            isNull,
          );
          expect(
            CanonicalGenreRegistry.tryResolve(unknown, MediaTarget.both),
            isNull,
          );
        }
      },
    );

    test('batch resolution deduplicates merged TV IDs and reports unresolved concepts', () {
      final tvBatch = CanonicalGenreRegistry.resolveForTv(const [
        'science_fiction',
        'fantasy', // Also maps to TV 10765 -> deduplicated
        'horror', // Movie-only -> unresolved for TV
        'unknown_concept',
      ]);
      expect(tvBatch.ids, [10765]);
      expect(tvBatch.unresolvedConcepts, ['horror', 'unknown_concept']);
      expect(tvBatch.collapsedConceptGroups, [
        ['science_fiction', 'fantasy'],
      ]);

      final movieBatch = CanonicalGenreRegistry.resolveForMovie(const [
        'science_fiction',
        'fantasy',
        'reality', // TV-only -> unresolved for movie
      ]);
      expect(movieBatch.ids, [878, 14]);
      expect(movieBatch.unresolvedConcepts, ['reality']);
      expect(movieBatch.collapsedConceptGroups, isEmpty);
    });
  });
}
