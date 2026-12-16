import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/extensions/base_provider.dart';
import 'package:skystream/core/extensions/extension_manager.dart';
import 'package:skystream/core/services/tmdb_service.dart';
import 'package:skystream/core/storage/episode_watch_repository.dart';
import 'package:skystream/core/storage/history_repository.dart';
import 'package:skystream/core/storage/settings_repository.dart';
import 'package:skystream/core/storage/storage_service.dart';
import 'package:skystream/features/details/data/metadata_resolution_service.dart';
import 'package:skystream/features/details/presentation/details_controller.dart';
import 'package:skystream/features/details/presentation/downloaded_file_provider.dart';
import 'package:skystream/features/details/presentation/widgets/details_layout_widgets.dart';
import 'package:skystream/features/details/presentation/widgets/episode_card.dart';
import 'package:skystream/features/library/presentation/history_provider.dart';
import 'package:skystream/l10n/generated/app_localizations.dart';

class _MemoryStorageService extends StorageService {
  final Map<String, String> _strings = <String, String>{};
  final Map<String, dynamic> _playerSettings = <String, dynamic>{};

  @override
  String? getString(String key) => _strings[key];

  @override
  Future<void> setString(String key, String? value) async {
    if (value == null) {
      _strings.remove(key);
    } else {
      _strings[key] = value;
    }
  }

  @override
  T? getPlayerSetting<T>(String key, {T? defaultValue}) {
    final val = _playerSettings[key];
    return val is T ? val : defaultValue;
  }

  @override
  Future<void> setPlayerSetting(String key, dynamic value) async {
    _playerSettings[key] = value;
  }
}

class _SpySettingsRepository extends SettingsRepository {
  _SpySettingsRepository(super.storageService);

  final List<(String, String)> getTitleVariantCalls = <(String, String)>[];
  final List<(String, String, String?)> setTitleVariantCalls =
      <(String, String, String?)>[];

  @override
  String? getTitleVariant(String packageName, String titleId) {
    getTitleVariantCalls.add((packageName, titleId));
    return super.getTitleVariant(packageName, titleId);
  }

  @override
  Future<void> setTitleVariant(
    String packageName,
    String titleId,
    String? variantId,
  ) {
    setTitleVariantCalls.add((packageName, titleId, variantId));
    return super.setTitleVariant(packageName, titleId, variantId);
  }
}

class _NoHistoryRepo extends HistoryRepository {
  _NoHistoryRepo(super.storage);

  @override
  List<HistoryItem> getWatchHistory() => const <HistoryItem>[];

  @override
  String? getLastEpisodeUrl(String mainUrl) => null;

  @override
  int getPosition(String url) => 0;

  @override
  int getDuration(String url) => 0;

  @override
  int getEpisodePosition(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;

  @override
  int getEpisodeDuration(
    String url, {
    String? mainUrl,
    int? season,
    int? episode,
  }) => 0;
}

class _NoWatchHistory extends WatchHistory {
  @override
  List<HistoryItem> build() => const <HistoryItem>[];
}

class _NoEpisodeWatchRepo extends EpisodeWatchRepository {
  _NoEpisodeWatchRepo(StorageService storage, HistoryRepository history)
    : super(storage, history, () {});

  @override
  bool? getExplicitState(String mainUrl, Episode episode) => null;

  @override
  bool isWatched(String mainUrl, Episode episode) => false;
}

class _FakeMetadataResolutionService extends MetadataResolutionService {
  _FakeMetadataResolutionService() : super(TmdbService(Dio()));

  @override
  Future<MultimediaItem> enrichWithIds(MultimediaItem item) async => item;
}

class _FakeDownloadedFiles extends DownloadedFiles {
  @override
  Map<String, File?> build() => const <String, File?>{};

  @override
  Future<void> checkFile(MultimediaItem item, {Episode? episode}) async {}
}

class _FakeExtensionManager extends ExtensionManager {
  _FakeExtensionManager(this._providers);

  final List<SkyStreamProvider> _providers;

  @override
  List<SkyStreamProvider> build() => _providers;
}

class _VariantFakeProvider extends SkyStreamProvider {
  _VariantFakeProvider(this._responses);

  final Map<String, MultimediaItem> _responses;

  @override
  String get packageName => 'com.test.hdrezka';

  @override
  String get name => 'TestHDRezka';

  @override
  String get mainUrl => 'https://example.test';

  @override
  String get version => '1.0.0';

  @override
  List<String> get languages => const ['ru'];

  @override
  Set<ProviderType> get supportedTypes => const {ProviderType.series};

  @override
  Future<MultimediaItem> getDetails(String url) async {
    final item = _responses[url];
    if (item == null) throw StateError('Unexpected URL: $url');
    return item;
  }

  @override
  Future<Map<String, List<MultimediaItem>>> getHome() async => const {};

  @override
  Future<List<StreamResult>> loadStreams(String url) async => const [];

  @override
  Future<List<MultimediaItem>> search(
    String query, {
    CancelToken? cancelToken,
  }) async => const [];
}

List<Episode> _makeEpisodes(int count, String variantId) {
  return List<Episode>.generate(
    count,
    (index) => Episode(
      name: 'Episode ${index + 1}',
      url:
          'https://example.test/show#hdrezka={"id":1,"t":"$variantId","e":${index + 1}}',
      season: 1,
      episode: index + 1,
    ),
  );
}

ProviderContainer _createContainer({
  required SkyStreamProvider provider,
  required _SpySettingsRepository settingsRepo,
  StorageService? storage,
}) {
  final memStorage = storage ?? _MemoryStorageService();
  final history = _NoHistoryRepo(memStorage);
  return ProviderContainer(
    overrides: [
      storageServiceProvider.overrideWithValue(memStorage),
      settingsRepositoryProvider.overrideWithValue(settingsRepo),
      historyRepositoryProvider.overrideWithValue(history),
      watchHistoryProvider.overrideWith(_NoWatchHistory.new),
      episodeWatchRepositoryProvider.overrideWithValue(
        _NoEpisodeWatchRepo(memStorage, history),
      ),
      metadataResolutionServiceProvider.overrideWithValue(
        _FakeMetadataResolutionService(),
      ),
      downloadedFilesProvider.overrideWith(_FakeDownloadedFiles.new),
      extensionManagerProvider.overrideWith(
        () => _FakeExtensionManager([provider]),
      ),
      activeProviderProvider.overrideWithValue(provider),
    ],
  );
}

void main() {
  const variants = <AudioVariant>[
    AudioVariant(
      id: '56',
      label: 'Voice A',
      selectionUrl: 'https://example.test/show#variant=56',
    ),
    AudioVariant(
      id: '110',
      label: 'Voice B',
      selectionUrl: 'https://example.test/show#variant=110',
    ),
  ];

  group('DetailsController variant fixes', () {
    test('a confirmed voice is restored only for the same title', () async {
      const firstUrl = 'https://example.test/show';
      const secondUrl = 'https://example.test/other';
      final first = MultimediaItem(
        title: 'First show',
        url: firstUrl,
        posterUrl: '',
        contentType: MultimediaContentType.series,
        provider: 'com.test.hdrezka',
        variantTitleId: '42',
        selectedVariantId: '56',
        audioVariants: variants,
        episodes: _makeEpisodes(2, '56'),
      );
      final chosen = first.copyWith(
        selectedVariantId: '110',
        episodes: _makeEpisodes(2, '110'),
      );
      final other = first.copyWith(
        title: 'Other show',
        url: secondUrl,
        variantTitleId: '43',
      );
      final storage = _MemoryStorageService();
      final settings = _SpySettingsRepository(storage);
      final provider = _VariantFakeProvider({
        firstUrl: first,
        variants.last.selectionUrl: chosen,
        secondUrl: other,
      });
      final initial = _createContainer(
        provider: provider,
        settingsRepo: settings,
      );
      addTearDown(initial.dispose);
      final firstController = detailsControllerProvider(firstUrl);
      final firstNotifier = initial.read(firstController.notifier);
      await firstNotifier.loadDetails(first);
      expect(initial.read(firstController).hasConfirmedVariant, isFalse);
      expect(await firstNotifier.selectVariant('110', persist: true), isTrue);

      final reopened = _createContainer(
        provider: provider,
        settingsRepo: settings,
      );
      addTearDown(reopened.dispose);
      await reopened.read(firstController.notifier).loadDetails(first);
      expect(reopened.read(firstController).hasConfirmedVariant, isTrue);
      expect(reopened.read(firstController).activeVariantId, '110');
      final otherController = detailsControllerProvider(secondUrl);
      await reopened.read(otherController.notifier).loadDetails(other);
      expect(reopened.read(otherController).hasConfirmedVariant, isFalse);
    });

    test(
      'switching from batch 2 of Voice A to shorter Voice B resets/clamps selectedRangeIndex',
      () async {
        const showUrl = 'https://example.test/show';
        final voiceA = MultimediaItem(
          title: 'Long Show',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          provider: 'com.test.hdrezka',
          variantTitleId: '42',
          selectedVariantId: '56',
          audioVariants: variants,
          sourceSelectionMode: SourceSelectionMode.onDemand,
          episodes: _makeEpisodes(25, '56'),
        );
        final voiceB = MultimediaItem(
          title: 'Long Show',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          provider: 'com.test.hdrezka',
          variantTitleId: '42',
          selectedVariantId: '110',
          audioVariants: variants,
          sourceSelectionMode: SourceSelectionMode.onDemand,
          episodes: _makeEpisodes(10, '110'),
        );

        final storage = _MemoryStorageService();
        final settings = _SpySettingsRepository(storage);
        final provider = _VariantFakeProvider({
          showUrl: voiceA,
          'https://example.test/show#variant=110': voiceB,
        });
        final container = _createContainer(
          provider: provider,
          settingsRepo: settings,
          storage: storage,
        );
        addTearDown(container.dispose);

        final notifier = container.read(
          detailsControllerProvider(showUrl).notifier,
        );
        await notifier.loadDetails(voiceA);
        notifier.setRangeIndex(1);
        expect(
          container.read(detailsControllerProvider(showUrl)).selectedRangeIndex,
          1,
        );

        final switched = await notifier.selectVariant('110');
        expect(switched, isTrue);

        final afterSwitch = container.read(detailsControllerProvider(showUrl));
        expect(afterSwitch.activeVariantId, '110');
        expect(afterSwitch.selectedRangeIndex, 0);
        expect(afterSwitch.seasonMap[1], hasLength(10));

        // Switching back to cached Voice A snapshot also resets range index.
        notifier.setRangeIndex(5);
        final switchedBack = await notifier.selectVariant('56');
        expect(switchedBack, isTrue);
        expect(
          container.read(detailsControllerProvider(showUrl)).selectedRangeIndex,
          0,
        );
      },
    );

    test(
      'empty variantTitleId is safely ignored without empty-key lookups or writes',
      () async {
        const showUrl = 'https://example.test/empty-title-id';
        final voiceA = MultimediaItem(
          title: 'Show',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          provider: 'com.test.hdrezka',
          variantTitleId: '',
          selectedVariantId: '56',
          audioVariants: variants,
          sourceSelectionMode: SourceSelectionMode.onDemand,
          episodes: _makeEpisodes(5, '56'),
        );
        final voiceB = MultimediaItem(
          title: 'Show',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          provider: 'com.test.hdrezka',
          variantTitleId: '',
          selectedVariantId: '110',
          audioVariants: variants,
          sourceSelectionMode: SourceSelectionMode.onDemand,
          episodes: _makeEpisodes(5, '110'),
        );

        final storage = _MemoryStorageService();
        final settings = _SpySettingsRepository(storage);
        final provider = _VariantFakeProvider({
          showUrl: voiceA,
          'https://example.test/show#variant=110': voiceB,
        });
        final container = _createContainer(
          provider: provider,
          settingsRepo: settings,
          storage: storage,
        );
        addTearDown(container.dispose);

        final notifier = container.read(
          detailsControllerProvider(showUrl).notifier,
        );
        await notifier.loadDetails(voiceA);
        expect(settings.getTitleVariantCalls, isEmpty);

        final switched = await notifier.selectVariant('110', persist: true);
        expect(switched, isTrue);
        expect(settings.setTitleVariantCalls, isEmpty);
      },
    );

    test(
      '1-episode variant-aware series is NOT misclassified as a movie',
      () async {
        const showUrl = 'https://example.test/one-ep-series';
        final oneEpSeries = MultimediaItem(
          title: 'Mini Series',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          provider: 'com.test.hdrezka',
          variantTitleId: '99',
          selectedVariantId: '56',
          audioVariants: variants,
          sourceSelectionMode: SourceSelectionMode.onDemand,
          episodes: _makeEpisodes(1, '56'),
        );

        final storage = _MemoryStorageService();
        final settings = _SpySettingsRepository(storage);
        final provider = _VariantFakeProvider({showUrl: oneEpSeries});
        final container = _createContainer(
          provider: provider,
          settingsRepo: settings,
          storage: storage,
        );
        addTearDown(container.dispose);

        await container
            .read(detailsControllerProvider(showUrl).notifier)
            .loadDetails(oneEpSeries);

        final state = container.read(detailsControllerProvider(showUrl));
        expect(state.isMovie, isFalse);
        expect(state.seasonMap[1], hasLength(1));
      },
    );

    testWidgets(
      'episode widgets clamp out-of-range selectedRangeIndex without throwing RangeError',
      (tester) async {
        const showUrl = 'https://example.test/clamp-widget';
        final episodes = _makeEpisodes(10, '110');
        final item = MultimediaItem(
          title: 'Clamped Show',
          url: showUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          episodes: episodes,
        );
        final storage = _MemoryStorageService();
        final history = _NoHistoryRepo(storage);

        final container = ProviderContainer(
          overrides: [
            historyRepositoryProvider.overrideWithValue(history),
            episodeWatchRepositoryProvider.overrideWithValue(
              _NoEpisodeWatchRepo(storage, history),
            ),
            downloadedFilesProvider.overrideWith(_FakeDownloadedFiles.new),
            detailsControllerProvider(showUrl).overrideWithValue(
              DetailsState(
                details: AsyncValue.data(item),
                item: item,
                seasonMap: {1: episodes},
                selectedSeason: 1,
                selectedRangeIndex: 3, // Out of bounds for 10 episodes
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DetailsDesktopEpisodeColumn(
                    parentItem: item,
                    itemUrl: showUrl,
                    isMovie: false,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(find.text('1. EPISODE 1'), findsOneWidget);
      },
    );

    testWidgets(
      'EpisodeCard uses canonical itemUrl for detailsControllerProvider after mirror rebase',
      (tester) async {
        const canonicalUrl = 'https://mirror1.example/series/1';
        const rebasedUrl = 'https://mirror2.example/series/1';
        final ep = Episode(
          name: 'Pilot',
          url: '$rebasedUrl#hdrezka={"t":"56","s":1,"e":1}',
          season: 1,
          episode: 1,
        );
        final rebasedParent = MultimediaItem(
          title: 'Rebased Series',
          url: rebasedUrl,
          posterUrl: '',
          contentType: MultimediaContentType.series,
          episodes: [ep],
        );

        final storage = _MemoryStorageService();
        final history = _NoHistoryRepo(storage);
        final recordedControllerKeys = <String>[];

        final container = ProviderContainer(
          overrides: [
            historyRepositoryProvider.overrideWithValue(history),
            episodeWatchRepositoryProvider.overrideWithValue(
              _NoEpisodeWatchRepo(storage, history),
            ),
            downloadedFilesProvider.overrideWith(_FakeDownloadedFiles.new),
            detailsControllerProvider.overrideWith2((key) {
              recordedControllerKeys.add(key);
              return _RecordingController(
                DetailsState(
                  details: AsyncValue.data(rebasedParent),
                  item: rebasedParent,
                ),
              );
            }),
          ],
        );
        addTearDown(container.dispose);

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: EpisodeCard(
                  episode: ep,
                  parentItem: rebasedParent,
                  itemUrl: canonicalUrl,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.text('1. PILOT'));
        await tester.pump();

        expect(recordedControllerKeys, contains(canonicalUrl));
        expect(recordedControllerKeys, isNot(contains(rebasedUrl)));
        expect(_RecordingController.lastPlayedKey, canonicalUrl);
      },
    );
  });
}

class _RecordingController extends DetailsController {
  _RecordingController(this._initialState);

  final DetailsState _initialState;
  static String? lastPlayedKey;

  @override
  DetailsState build(String itemUrl) => _initialState;

  @override
  Future<void> handlePlayPress(
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    lastPlayedKey = itemUrl;
  }
}
