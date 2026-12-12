import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/download_service.dart';

void main() {
  group('DownloadService variant matching', () {
    test(
      'movie downloaded in Voice A (56) rejects Voice B (110) and matches Voice A (56)',
      () {
        const movieUrl = 'https://hdrzk.org/films/action/123-movie.html';
        final savedMovie = MultimediaItem(
          title: 'Sample Movie',
          url: movieUrl,
          posterUrl: '',
          contentType: MultimediaContentType.movie,
          variantTitleId: '123',
          selectedVariantId: '56',
        );
        final savedEp = Episode(
          name: 'Sample Movie',
          url: '$movieUrl#hdrezka={"id":123,"t":"56"}',
          season: 1,
          episode: 1,
        );

        final records = <DownloadVariantCandidate>[
          DownloadVariantCandidate(
            metadata: {
              'item': savedMovie.toJson(),
              'episode': savedEp.toJson(),
            },
            recordFilePath: '/downloads/Skystream/Sample Movie/Sample Movie.mp4',
            trackingUrl: savedEp.url,
          ),
        ];

        final queryItemVoiceB = savedMovie.copyWith(selectedVariantId: '110');
        final queryEpVoiceB = Episode(
          name: 'Sample Movie',
          url: '$movieUrl#hdrezka={"id":123,"t":"110"}',
          season: 1,
          episode: 1,
        );

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: queryItemVoiceB,
            episode: queryEpVoiceB,
            variantId: '110',
            records: records,
            filePath: '/downloads/Skystream/Sample Movie/Sample Movie.mp4',
          ),
          isFalse,
        );

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: savedMovie,
            episode: savedEp,
            variantId: '56',
            records: records,
            filePath: '/downloads/Skystream/Sample Movie/Sample Movie.mp4',
          ),
          isTrue,
        );
      },
    );

    test(
      'series S1E1 downloaded in Voice A (56) rejects Voice B (110) despite variant-scoped #hdrezka= episode URLs',
      () {
        const seriesUrl = 'https://hdrzk.org/series/drama/777-show.html';
        final savedSeries = MultimediaItem(
          title: 'Sample Series',
          url: seriesUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          variantTitleId: '777',
          selectedVariantId: '56',
        );
        final savedS1E1 = Episode(
          name: 'Pilot',
          url: '$seriesUrl#hdrezka={"id":777,"t":"56","s":1,"e":1}',
          season: 1,
          episode: 1,
        );

        final records = <DownloadVariantCandidate>[
          DownloadVariantCandidate(
            metadata: {
              'item': savedSeries.toJson(),
              'episode': savedS1E1.toJson(),
            },
            recordFilePath:
                '/downloads/Skystream/Sample Series/S1-E1 Pilot.mp4',
            trackingUrl: savedS1E1.url,
          ),
        ];

        final querySeriesVoiceB = savedSeries.copyWith(selectedVariantId: '110');
        final queryS1E1VoiceB = Episode(
          name: 'Pilot',
          url: '$seriesUrl#hdrezka={"id":777,"t":"110","s":1,"e":1}',
          season: 1,
          episode: 1,
        );

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: querySeriesVoiceB,
            episode: queryS1E1VoiceB,
            variantId: '110',
            records: records,
            filePath: '/downloads/Skystream/Sample Series/S1-E1 Pilot.mp4',
          ),
          isFalse,
        );

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: savedSeries,
            episode: savedS1E1,
            variantId: '56',
            records: records,
            filePath: '/downloads/Skystream/Sample Series/S1-E1 Pilot.mp4',
          ),
          isTrue,
        );
      },
    );

    test(
      'mirror-rebased item still matches same logical episode via variantTitleId and rejects mismatched voice',
      () {
        final savedSeries = MultimediaItem(
          title: 'Sample Series',
          url: 'https://mirror1.example/series/777.html',
          posterUrl: '',
          contentType: MultimediaContentType.series,
          variantTitleId: '777',
          selectedVariantId: '56',
        );
        final savedEp = Episode(
          name: 'Pilot',
          url: 'https://mirror1.example/series/777.html#hdrezka={"t":"56"}',
          season: 1,
          episode: 1,
        );
        final records = <DownloadVariantCandidate>[
          DownloadVariantCandidate(
            metadata: {
              'item': savedSeries.toJson(),
              'episode': savedEp.toJson(),
            },
          ),
        ];

        final rebasedVoiceB = MultimediaItem(
          title: 'Sample Series',
          url: 'https://mirror2.example/series/777.html',
          posterUrl: '',
          contentType: MultimediaContentType.series,
          variantTitleId: '777',
          selectedVariantId: '110',
        );
        final rebasedEpB = Episode(
          name: 'Pilot',
          url: 'https://mirror2.example/series/777.html#hdrezka={"t":"110"}',
          season: 1,
          episode: 1,
        );

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: rebasedVoiceB,
            episode: rebasedEpB,
            variantId: '110',
            records: records,
          ),
          isFalse,
        );
      },
    );

    test('legacy non-variant query (variantId: null) returns true', () {
      const movieUrl = 'https://example.test/movie';
      final legacyItem = MultimediaItem(
        title: 'Legacy Movie',
        url: movieUrl,
        posterUrl: '',
        contentType: MultimediaContentType.movie,
      );

      final records = <DownloadVariantCandidate>[
        DownloadVariantCandidate(
          metadata: {'item': legacyItem.toJson(), 'episode': null},
          recordFilePath: '/downloads/Skystream/Legacy Movie/Legacy Movie.mp4',
          trackingUrl: movieUrl,
        ),
      ];

      expect(
        DownloadService.matchesDownloadVariantRecords(
          item: legacyItem,
          variantId: null,
          records: records,
          filePath: '/downloads/Skystream/Legacy Movie/Legacy Movie.mp4',
        ),
        isTrue,
      );
    });

    test(
      'legacy non-variant download rejects variant-scoped query when variantId is non-null',
      () {
        const movieUrl = 'https://example.test/movie';
        final legacyItem = MultimediaItem(
          title: 'Legacy Movie',
          url: movieUrl,
          posterUrl: '',
          contentType: MultimediaContentType.movie,
        );

        final records = <DownloadVariantCandidate>[
          DownloadVariantCandidate(
            metadata: {'item': legacyItem.toJson(), 'episode': null},
            recordFilePath:
                '/downloads/Skystream/Legacy Movie/Legacy Movie.mp4',
            trackingUrl: movieUrl,
          ),
        ];

        expect(
          DownloadService.matchesDownloadVariantRecords(
            item: legacyItem.copyWith(selectedVariantId: '56'),
            variantId: '56',
            records: records,
            filePath: '/downloads/Skystream/Legacy Movie/Legacy Movie.mp4',
          ),
          isFalse,
        );
      },
    );
  });
}
