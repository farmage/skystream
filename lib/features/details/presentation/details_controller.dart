import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:collection/collection.dart';

import '../../../../core/domain/entity/multimedia_item.dart';
import '../../../core/extensions/base_provider.dart';
import '../../../core/extensions/extension_manager.dart';
import '../../../../core/services/notification_service.dart';
import '../../../../core/storage/library_repository.dart';
import '../../../../core/storage/history_repository.dart';
import '../../../../core/storage/settings_repository.dart';

import 'package:skystream/core/storage/episode_watch_repository.dart';
import 'package:skystream/core/storage/storage_service.dart';

import '../../library/presentation/library_provider.dart';
import '../../library/presentation/history_provider.dart';
import 'playback_launcher.dart';
import 'widgets/audio_variant_picker_dialog.dart';
import '../../../core/services/download_service.dart';
import '../data/metadata_resolution_service.dart';
import 'downloaded_file_provider.dart';
import '../../tracking/data/simkl_service.dart';
import '../../tracking/domain/sync_ids.dart';

part 'details_controller.g.dart';

String episodeSelectionKey(Episode episode) {
  return [
    episode.season,
    episode.episode,
    episode.dubStatus.name,
    episode.url,
  ].join('|');
}

class DetailsState {
  final AsyncValue<MultimediaItem?> details;
  final Map<int, List<Episode>> seasonMap;
  final int selectedSeason;
  final bool isMovie;
  final MultimediaItem? item;
  final bool isLaunching;
  final Episode? targetEpisode;
  final bool isAscending;
  final int selectedRangeIndex;
  final DubStatus selectedDubStatus;
  final Set<String> selectedEpisodeKeys;
  final bool isSwitchingVariant;
  final String? activeVariantId;
  final bool hasConfirmedVariant;

  const DetailsState({
    this.details = const AsyncLoading(),
    this.seasonMap = const {},
    this.selectedSeason = 1,
    this.isMovie = false,
    this.item,
    this.isLaunching = false,
    this.targetEpisode,
    this.isAscending = true,
    this.selectedRangeIndex = 0,
    this.selectedDubStatus = DubStatus.none,
    this.selectedEpisodeKeys = const <String>{},
    this.isSwitchingVariant = false,
    this.activeVariantId,
    this.hasConfirmedVariant = true,
  });

  DetailsState copyWith({
    AsyncValue<MultimediaItem?>? details,
    Map<int, List<Episode>>? seasonMap,
    int? selectedSeason,
    bool? isMovie,
    MultimediaItem? item,
    bool? isLaunching,
    Episode? targetEpisode,
    bool? isAscending,
    int? selectedRangeIndex,
    DubStatus? selectedDubStatus,
    Set<String>? selectedEpisodeKeys,
    bool? isSwitchingVariant,
    String? activeVariantId,
    bool? hasConfirmedVariant,
  }) {
    return DetailsState(
      details: details ?? this.details,
      seasonMap: seasonMap ?? this.seasonMap,
      selectedSeason: selectedSeason ?? this.selectedSeason,
      isMovie: isMovie ?? this.isMovie,
      item: item ?? this.item,
      isLaunching: isLaunching ?? this.isLaunching,
      targetEpisode: targetEpisode ?? this.targetEpisode,
      isAscending: isAscending ?? this.isAscending,
      selectedRangeIndex: selectedRangeIndex ?? this.selectedRangeIndex,
      selectedDubStatus: selectedDubStatus ?? this.selectedDubStatus,
      selectedEpisodeKeys: selectedEpisodeKeys ?? this.selectedEpisodeKeys,
      isSwitchingVariant: isSwitchingVariant ?? this.isSwitchingVariant,
      activeVariantId: activeVariantId ?? this.activeVariantId,
      hasConfirmedVariant: hasConfirmedVariant ?? this.hasConfirmedVariant,
    );
  }
}

@riverpod
class DetailsController extends _$DetailsController {
  static const int episodeBatchSize = 20;

  MultimediaItem? _initialVariantSnapshot;
  @override
  DetailsState build(String itemUrl) {
    ref.listen(activeDownloadsProvider, (prev, next) {
      final details = state.details.asData?.value;
      if (details == null) return;

      // Detect URLs that were active but are no longer active (completed/failed/canceled)
      final previousSet = prev ?? <String>{};
      final finishingUrls = previousSet.difference(next);

      if (finishingUrls.isNotEmpty) {
        if (kDebugMode) {
          debugPrint(
            '[DetailsController] Re-checking status immediately after download finished: $finishingUrls',
          );
        }

        // Re-check specific item if its URL finished
        if (finishingUrls.contains(details.url)) {
          ref.read(downloadedFilesProvider.notifier).checkFile(details);
        }

        // Re-check episodes
        final episodes = details.episodes ?? [];
        for (final ep in episodes) {
          if (finishingUrls.contains(ep.url)) {
            ref
                .read(downloadedFilesProvider.notifier)
                .checkFile(details, episode: ep);
          }
        }
      }
    });

    ref.listen(watchHistoryProvider, (prev, next) {
      final details = state.details.asData?.value;
      if (details != null) {
        _processEpisodes(details.episodes, details, isInitial: false);
      }
    });

    ref.listen(episodeWatchRevisionProvider, (prev, next) {
      final details = state.details.asData?.value;
      if (details != null) {
        _processEpisodes(details.episodes, details, isInitial: false);
      }
    });

    final savedAscending =
        ref
            .read(storageServiceProvider)
            .getPlayerSetting<bool>(
              'episode_sort_ascending',
              defaultValue: true,
            ) ??
        true;

    return DetailsState(isAscending: savedAscending);
  }

  void init(MultimediaItem initialItem) {
    if (state.item == null) {
      state = state.copyWith(item: initialItem);
    }
  }

  void setSeason(int season) {
    if (state.seasonMap.containsKey(season)) {
      state = state.copyWith(selectedSeason: season, selectedRangeIndex: 0);
    }
  }

  void toggleSort() {
    final nextAscending = !state.isAscending;
    state = state.copyWith(isAscending: nextAscending);

    unawaited(
      ref
          .read(storageServiceProvider)
          .setPlayerSetting('episode_sort_ascending', nextAscending),
    );
  }

  bool isEpisodeSelected(Episode episode) {
    return state.selectedEpisodeKeys.contains(episodeSelectionKey(episode));
  }

  void toggleEpisodeSelection(Episode episode) {
    final next = Set<String>.from(state.selectedEpisodeKeys);
    final key = episodeSelectionKey(episode);

    if (!next.add(key)) {
      next.remove(key);
    }

    state = state.copyWith(selectedEpisodeKeys: next);
  }

  void selectAllEpisodes() {
    final allEpisodeKeys = state.seasonMap.values
        .expand((episodes) => episodes)
        .map(episodeSelectionKey)
        .toSet();

    if (allEpisodeKeys.isEmpty) {
      return;
    }

    state = state.copyWith(selectedEpisodeKeys: allEpisodeKeys);
  }

  void clearEpisodeSelection() {
    if (state.selectedEpisodeKeys.isEmpty) {
      return;
    }

    state = state.copyWith(selectedEpisodeKeys: const <String>{});
  }

  Future<void> setSelectedEpisodesWatched(String mainUrl, bool watched) async {
    if (state.selectedEpisodeKeys.isEmpty) {
      return;
    }

    final selectedKeys = Set<String>.from(state.selectedEpisodeKeys);

    final selectedEpisodes = state.seasonMap.values
        .expand((episodes) => episodes)
        .where((episode) => selectedKeys.contains(episodeSelectionKey(episode)))
        .toList(growable: false);

    if (selectedEpisodes.isEmpty) {
      clearEpisodeSelection();
      return;
    }

    await ref
        .read(episodeWatchRepositoryProvider)
        .setManyWatched(mainUrl, selectedEpisodes, watched);

    if (!ref.mounted) {
      return;
    }

    state = state.copyWith(selectedEpisodeKeys: const <String>{});

    final currentDetails = state.details.asData?.value;
    if (currentDetails != null) {
      _processEpisodes(
        currentDetails.episodes,
        currentDetails,
        isInitial: false,
      );
    }
  }

  void setRangeIndex(int index) {
    state = state.copyWith(selectedRangeIndex: index);
  }

  void setDubStatus(DubStatus status) {
    state = state.copyWith(selectedDubStatus: status, selectedRangeIndex: 0);
  }

  void setLaunching(bool value) {
    if (state.isLaunching != value) {
      state = state.copyWith(isLaunching: value);
    }
  }

  Future<void> loadDetails(MultimediaItem item, {bool autoPlay = false}) async {
    if (state.details is AsyncData) return;

    state = state.copyWith(details: const AsyncLoading());

    final active = ref.read(activeProviderProvider);
    final manager = ref.read(extensionManagerProvider.notifier);

    try {
      if (item.provider == 'Local' ||
          item.provider == 'Torrent' ||
          item.provider == 'Remote') {
        var itemToUse = item;
        if (itemToUse.episodes == null || itemToUse.episodes!.isEmpty) {
          itemToUse = itemToUse.copyWith(
            episodes: [
              Episode(
                name: itemToUse.title,
                url: itemToUse.url,
                posterUrl: itemToUse.posterUrl,
              ),
            ],
          );
        }

        _processEpisodes(itemToUse.episodes, itemToUse);
        state = state.copyWith(details: AsyncData(itemToUse));
        return;
      }

      SkyStreamProvider? provider;
      if (item.provider != null) {
        try {
          provider = manager.getAllProviders().firstWhere(
            (p) => p.packageName == item.provider || p.name == item.provider,
          );
        } catch (e) {
          if (kDebugMode) debugPrint('DetailsController.loadDetails: $e');
        }
      }

      provider ??= active;

      if (provider != null) {
        final fetchedItem = await provider.getDetails(item.url);
        if (!ref.mounted) return;

        final withProvider = fetchedItem.copyWith(
          provider: provider.packageName,
          tmdbId: fetchedItem.tmdbId ?? item.tmdbId,
          imdbId: fetchedItem.imdbId ?? item.imdbId,
        );
        if (withProvider.selectedVariantId != null &&
            withProvider.selectedVariantId!.isNotEmpty) {
          _initialVariantSnapshot = withProvider;
        }

        MultimediaItem itemToUse = withProvider;
        String? activeVariantId = withProvider.selectedVariantId;
        bool hasConfirmedVariant = true;

        if (withProvider.audioVariants.length > 1 &&
            withProvider.variantTitleId != null &&
            withProvider.variantTitleId!.isNotEmpty) {
          final savedId = ref
              .read(settingsRepositoryProvider)
              .getTitleVariant(
                provider.packageName,
                withProvider.variantTitleId!,
              );
          final savedVariant = savedId == null
              ? null
              : withProvider.audioVariants.firstWhereOrNull(
                  (v) => v.id == savedId,
                );
          if (savedVariant != null) {
            if (savedVariant.id != withProvider.selectedVariantId) {
              try {
                final restoredRaw = await provider.getDetails(
                  savedVariant.selectionUrl,
                );
                if (!ref.mounted) return;
                final validTitle =
                    restoredRaw.variantTitleId == null ||
                    restoredRaw.variantTitleId!.isEmpty ||
                    restoredRaw.variantTitleId == withProvider.variantTitleId;
                final validVariant =
                    restoredRaw.selectedVariantId == null ||
                    restoredRaw.selectedVariantId!.isEmpty ||
                    restoredRaw.selectedVariantId == savedVariant.id;
                if (!_isErrorDetailsItem(restoredRaw) &&
                    validTitle &&
                    validVariant) {
                  itemToUse = _mergeVariantDetails(
                    base: withProvider,
                    fetched: restoredRaw,
                    variantId: savedVariant.id,
                  );
                  activeVariantId = savedVariant.id;
                  hasConfirmedVariant = true;
                } else {
                  hasConfirmedVariant = false;
                }
              } catch (_) {
                if (!ref.mounted) return;
                hasConfirmedVariant = false;
              }
            } else {
              hasConfirmedVariant = true;
            }
          } else {
            hasConfirmedVariant = false;
          }
        } else {
          activeVariantId ??= withProvider.audioVariants.length == 1
              ? withProvider.audioVariants.first.id
              : null;
          hasConfirmedVariant = true;
        }

        // Immediately render the UI with raw provider details so it's not blocked
        final sortedEpisodes = _processEpisodes(
          itemToUse.episodes,
          itemToUse,
          isInitial: true,
        );
        final readyItem = itemToUse.copyWith(episodes: sortedEpisodes);
        state = state.copyWith(
          details: AsyncData(readyItem),
          item: readyItem,
          activeVariantId: activeVariantId,
          hasConfirmedVariant: hasConfirmedVariant,
        );

        // Run Metadata Resolution in background silently (fire-and-forget).
        unawaited(_resolveMetadataInBackground(itemToUse));
      } else {
        throw Exception("No provider selected or found for this item");
      }
    } catch (e, st) {
      if (ref.mounted) {
        state = state.copyWith(details: AsyncError(e, st));
      }
    }
  }

  Future<void> _resolveMetadataInBackground(MultimediaItem withProvider) async {
    try {
      if (kDebugMode) {
        debugPrint(
          'DetailsController: Fetching missing IDs in background for ${withProvider.title}...',
        );
      }
      MultimediaItem enrichedItem = withProvider;

      final hasAnyWesternId =
          withProvider.tmdbId != null || withProvider.imdbId != null;

      try {
        if (!hasAnyWesternId) {
          enrichedItem = await ref
              .read(metadataResolutionServiceProvider)
              .enrichWithIds(withProvider);
          if (kDebugMode) {
            debugPrint(
              'DetailsController: Background resolution result -> tmdbId: ${enrichedItem.tmdbId}, imdbId: ${enrichedItem.imdbId}',
            );
          }
        } else {
          if (kDebugMode) {
            debugPrint(
              'DetailsController: Bypassed TMDB resolution (tmdbId or imdbId already provided by scraper)',
            );
          }
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            'DetailsController: TMDB metadata resolution failed, but continuing: $e',
          );
        }
      }

      // Pre-fetch Simkl / AniList tracking IDs
      MultimediaItem finalItem = enrichedItem;
      try {
        final isAnime =
            enrichedItem.contentType == MultimediaContentType.anime ||
            enrichedItem.syncData?['anilistId'] != null ||
            enrichedItem.syncData?['anilist_id'] != null ||
            (enrichedItem.tags != null &&
                enrichedItem.tags!.any(
                  (t) =>
                      t.toLowerCase() == 'anime' ||
                      t.toLowerCase() == 'animation',
                ));

        if (isAnime) {
          final hasAnilistId =
              enrichedItem.syncData?['anilist'] != null ||
              enrichedItem.syncData?['anilistId'] != null ||
              enrichedItem.syncData?['anilist_id'] != null;

          if (!hasAnilistId) {
            final simkl = ref.read(simklServiceProvider);
            final resolved = await simkl.syncIds(enrichedItem);
            if (resolved.isNotEmpty) {
              // Fills the gaps only: an extension's MAL id names the season,
              // Simkl's (looked up by IMDb or TMDB id) the series.
              final newSyncData = withLookedUpIds(
                enrichedItem.syncData,
                resolved,
              );
              finalItem = enrichedItem.copyWith(syncData: newSyncData);
              if (kDebugMode) {
                debugPrint('DetailsController: Fetched Simkl IDs: $resolved');
              }
            }
          } else {
            if (kDebugMode) {
              debugPrint(
                'DetailsController: Bypassed Simkl fetch (AniList ID already provided by scraper)',
              );
            }
          }
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint(
            'DetailsController: Failed to fetch Simkl IDs in background: $e',
          );
        }
      }

      if (!ref.mounted) return;

      if (finalItem.tmdbId != withProvider.tmdbId ||
          finalItem.imdbId != withProvider.imdbId ||
          finalItem.syncData != withProvider.syncData) {
        // preserve the episodes from the current state just in case
        final currentDetails = state.details.asData?.value;
        if (currentDetails != null) {
          final updatedItem = currentDetails.copyWith(
            tmdbId: finalItem.tmdbId,
            imdbId: finalItem.imdbId,
            syncData: finalItem.syncData,
          );
          state = state.copyWith(
            details: AsyncData(updatedItem),
            item: updatedItem,
          );
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint(
          'DetailsController: Background metadata resolution failed: $e',
        );
      }
    }
  }

  List<Episode>? _processEpisodes(
    List<Episode>? episodes,
    MultimediaItem contextItem, {
    bool isInitial = false,
  }) {
    if (episodes == null || episodes.isEmpty) {
      state = state.copyWith(
        isMovie: contextItem.contentType == MultimediaContentType.movie,
        seasonMap: {},
        selectedRangeIndex: 0,
      );
      return episodes;
    }

    bool isMovie =
        contextItem.contentType == MultimediaContentType.movie ||
        contextItem.contentType == MultimediaContentType.livestream;

    final isVariantAware =
        contextItem.audioVariants.isNotEmpty ||
        contextItem.sourceSelectionMode == SourceSelectionMode.onDemand;
    if (!isMovie && !isVariantAware && episodes.length == 1) {
      isMovie = true;
    }

    if (isMovie) {
      state = state.copyWith(
        isMovie: true,
        seasonMap: {1: episodes},
        selectedSeason: 1,
        selectedRangeIndex: 0,
      );
      return episodes;
    }

    final Map<int, List<Episode>> seasonMap = {};
    for (final ep in episodes) {
      final season = ep.season > 0 ? ep.season : 1;
      seasonMap.putIfAbsent(season, () => []).add(ep);
    }

    final sortedSeasons = seasonMap.keys.toList()..sort();
    int selectedSeason = sortedSeasons.isNotEmpty ? sortedSeasons.first : 1;
    Episode? targetEpisode;

    final historyRepo = ref.read(historyRepositoryProvider);
    final episodeWatchRepo = ref.read(episodeWatchRepositoryProvider);

    final allEpisodes = episodes;
    final lastEpisodeUrl = historyRepo.getLastEpisodeUrl(contextItem.url);

    if (lastEpisodeUrl != null) {
      int lastIndex = allEpisodes.indexWhere((e) => e.url == lastEpisodeUrl);

      if (lastIndex == -1) {
        final mainHistoryItem = ref
            .read(watchHistoryProvider)
            .firstWhereOrNull((h) => h.item.url == contextItem.url);
        if (mainHistoryItem != null &&
            mainHistoryItem.season != null &&
            mainHistoryItem.episode != null) {
          lastIndex = allEpisodes.indexWhere(
            (e) =>
                e.season == mainHistoryItem.season &&
                e.episode == mainHistoryItem.episode,
          );
        }
      }

      if (lastIndex != -1) {
        final matchedEp = allEpisodes[lastIndex];
        if (episodeWatchRepo.isWatched(contextItem.url, matchedEp)) {
          if (lastIndex + 1 < allEpisodes.length) {
            targetEpisode = allEpisodes[lastIndex + 1];
          } else {
            targetEpisode = allEpisodes[lastIndex];
          }
        } else {
          targetEpisode = allEpisodes[lastIndex];
        }
      }
    }

    targetEpisode ??= allEpisodes.firstWhereOrNull(
      (episode) => !episodeWatchRepo.isWatched(contextItem.url, episode),
    );

    targetEpisode ??= allEpisodes.last;

    if (isInitial && targetEpisode.season > 0) {
      selectedSeason = targetEpisode.season;
    } else {
      selectedSeason = seasonMap.containsKey(state.selectedSeason)
          ? state.selectedSeason
          : (sortedSeasons.isNotEmpty ? sortedSeasons.first : 1);
    }

    DubStatus selectedDubStatus = state.selectedDubStatus;
    if (isInitial) {
      final hasSub = episodes.any((e) => e.dubStatus == DubStatus.subbed);
      final hasDub = episodes.any((e) => e.dubStatus == DubStatus.dubbed);
      if (hasSub && hasDub) {
        selectedDubStatus = DubStatus.subbed;
      } else {
        selectedDubStatus = DubStatus.none;
      }
    }

    final seasonEpisodes = seasonMap[selectedSeason] ?? const <Episode>[];
    final hasSeasonDub = seasonEpisodes.any(
      (e) => e.dubStatus == DubStatus.dubbed,
    );
    final hasSeasonSub = seasonEpisodes.any(
      (e) => e.dubStatus == DubStatus.subbed,
    );
    final isMixedSeason = hasSeasonDub && hasSeasonSub;
    final filteredSeasonEpisodes =
        (isMixedSeason && selectedDubStatus != DubStatus.none)
        ? seasonEpisodes
              .where((e) => e.dubStatus == selectedDubStatus)
              .toList()
        : seasonEpisodes;
    final maxRangeIndex = filteredSeasonEpisodes.isEmpty
        ? 0
        : (filteredSeasonEpisodes.length - 1) ~/ episodeBatchSize;
    final clampedRangeIndex = (selectedSeason != state.selectedSeason)
        ? 0
        : state.selectedRangeIndex.clamp(0, maxRangeIndex);

    state = state.copyWith(
      isMovie: false,
      seasonMap: seasonMap,
      selectedSeason: selectedSeason,
      targetEpisode: targetEpisode,
      selectedDubStatus: selectedDubStatus,
      selectedRangeIndex: clampedRangeIndex,
    );
    return episodes;
  }

  void toggleLibrary() {
    final item = state.details.value;
    if (item == null) return;

    final libraryRepo = ref.read(libraryRepositoryProvider);
    final wasInLibrary = libraryRepo.isInLibrary(item.url);

    if (wasInLibrary) {
      ref.read(libraryProvider.notifier).removeItem(item.url);
    } else {
      ref.read(libraryProvider.notifier).addItem(item);
    }
  }

  static bool _isErrorDetailsItem(MultimediaItem item) {
    return item.title.startsWith('Error: ') &&
        item.posterUrl.isEmpty &&
        (item.episodes == null || item.episodes!.isEmpty);
  }

  static MultimediaItem _mergeVariantDetails({
    required MultimediaItem base,
    required MultimediaItem fetched,
    required String variantId,
  }) {
    return base.copyWith(
      episodes: fetched.episodes ?? const <Episode>[],
      streams: fetched.streams ?? base.streams,
      seasonNames: fetched.seasonNames ?? base.seasonNames,
      audioVariants: fetched.audioVariants.isNotEmpty
          ? fetched.audioVariants
          : base.audioVariants,
      selectedVariantId: fetched.selectedVariantId ?? variantId,
      preferredVariantId: fetched.preferredVariantId ?? base.preferredVariantId,
      variantTitleId:
          (fetched.variantTitleId != null &&
              fetched.variantTitleId!.isNotEmpty)
          ? fetched.variantTitleId
          : base.variantTitleId,
      sourceSelectionMode:
          fetched.sourceSelectionMode != SourceSelectionMode.legacy
          ? fetched.sourceSelectionMode
          : base.sourceSelectionMode,
    );
  }

  Future<bool> selectVariant(String variantId, {bool persist = true}) async {
    if (state.isSwitchingVariant) return false;
    final current = state.details.asData?.value ?? state.item;
    if (current == null) return false;
    final variant = current.audioVariants.firstWhereOrNull(
      (v) => v.id == variantId,
    );
    if (variant == null) return false;

    final packageName =
        current.provider ?? ref.read(activeProviderProvider)?.packageName;
    final titleId = current.variantTitleId;
    final hasTitleId = titleId != null && titleId.isNotEmpty;

    if (variantId == state.activeVariantId) {
      if (persist && packageName != null && hasTitleId) {
        await ref
            .read(settingsRepositoryProvider)
            .setTitleVariant(packageName, titleId, variantId);
      }
      if (!ref.mounted) return false;
      state = state.copyWith(hasConfirmedVariant: true);
      return true;
    }

    final initial = _initialVariantSnapshot;
    if (initial != null && initial.selectedVariantId == variantId) {
      final restored = _mergeVariantDetails(
        base: current,
        fetched: initial,
        variantId: variantId,
      );
      final sortedEpisodes = _processEpisodes(
        restored.episodes,
        restored,
        isInitial: false,
      );
      final updated = restored.copyWith(episodes: sortedEpisodes);
      state = state.copyWith(
        details: AsyncData(updated),
        item: updated,
        activeVariantId: variantId,
        hasConfirmedVariant: persist ? true : state.hasConfirmedVariant,
        selectedEpisodeKeys: const <String>{},
        selectedRangeIndex: 0,
      );
      if (persist && packageName != null && hasTitleId) {
        await ref
            .read(settingsRepositoryProvider)
            .setTitleVariant(packageName, titleId, variantId);
      }
      return true;
    }

    SkyStreamProvider? provider;
    final manager = ref.read(extensionManagerProvider.notifier);
    if (current.provider != null) {
      provider = manager.getAllProviders().firstWhereOrNull(
        (p) => p.packageName == current.provider || p.name == current.provider,
      );
    }
    provider ??= ref.read(activeProviderProvider);
    if (provider == null) return false;

    state = state.copyWith(isSwitchingVariant: true);
    try {
      final fetched = await provider.getDetails(variant.selectionUrl);
      if (!ref.mounted) return false;
      if (_isErrorDetailsItem(fetched)) {
        state = state.copyWith(isSwitchingVariant: false);
        return false;
      }
      if (hasTitleId &&
          fetched.variantTitleId != null &&
          fetched.variantTitleId!.isNotEmpty &&
          fetched.variantTitleId != titleId) {
        state = state.copyWith(isSwitchingVariant: false);
        return false;
      }
      if (fetched.selectedVariantId != null &&
          fetched.selectedVariantId != variantId) {
        state = state.copyWith(isSwitchingVariant: false);
        return false;
      }

      final merged = _mergeVariantDetails(
        base: current,
        fetched: fetched,
        variantId: variantId,
      );
      final sortedEpisodes = _processEpisodes(
        merged.episodes,
        merged,
        isInitial: false,
      );
      final updated = merged.copyWith(episodes: sortedEpisodes);
      state = state.copyWith(
        details: AsyncData(updated),
        item: updated,
        activeVariantId: variantId,
        hasConfirmedVariant: persist ? true : state.hasConfirmedVariant,
        isSwitchingVariant: false,
        selectedEpisodeKeys: const <String>{},
        selectedRangeIndex: 0,
      );

      if (persist && packageName != null && hasTitleId) {
        await ref
            .read(settingsRepositoryProvider)
            .setTitleVariant(packageName, titleId, variantId);
      }
      return true;
    } catch (_) {
      if (ref.mounted) {
        state = state.copyWith(isSwitchingVariant: false);
      }
      return false;
    }
  }

  Future<void> handlePlayPress(
    // Only handed on to the launcher, which needs it to push the player;
    // choosing the episode is the part that belongs here.
    // ignore: riverpod_lint/avoid_build_context_in_providers
    BuildContext context,
    MultimediaItem details, {
    Episode? specificEpisode,
    String? overrideUrl,
  }) async {
    if (state.isSwitchingVariant || state.isLaunching) return;

    MultimediaItem activeDetails = state.details.asData?.value ?? details;
    Episode? effectiveEpisode = specificEpisode;
    final preGateHistoryItem = ref
        .read(watchHistoryProvider)
        .firstWhereOrNull(
          (h) => h.item.url == itemUrl || h.item.url == activeDetails.url,
        );
    final bool switchedInGate;

    if (activeDetails.audioVariants.length > 1 && !state.hasConfirmedVariant) {
      final initialId =
          activeDetails.preferredVariantId ??
          state.activeVariantId ??
          activeDetails.selectedVariantId;
      final chosen = await showAudioVariantPickerDialog(
        context,
        activeDetails.audioVariants,
        initialSelectedId: initialId,
        title: activeDetails.title,
      );
      if (chosen == null || !context.mounted || !ref.mounted) {
        return;
      }
      final ok = await selectVariant(chosen.id, persist: true);
      if (!ok || !context.mounted || !ref.mounted) {
        if (context.mounted) {
          final isRu = Localizations.localeOf(
            context,
          ).languageCode.startsWith('ru');
          ref.read(notificationServiceProvider).showError(
            isRu
                ? 'Не удалось загрузить выбранную озвучку'
                : 'Failed to load selected voice',
            title: chosen.label,
          );
        }
        return;
      }
      activeDetails = state.details.asData?.value ?? activeDetails;
      switchedInGate = true;
    } else {
      switchedInGate = false;
    }

    if (switchedInGate && effectiveEpisode != null) {
      final rematched = activeDetails.episodes?.firstWhereOrNull(
        (e) =>
            e.season == effectiveEpisode!.season &&
            e.episode == effectiveEpisode.episode,
      );
      if (rematched == null) {
        if (context.mounted) {
          final isRu = Localizations.localeOf(
            context,
          ).languageCode.startsWith('ru');
          ref.read(notificationServiceProvider).showError(
            isRu
                ? 'Эта серия недоступна в выбранной озвучке'
                : 'This episode is unavailable in the selected voice',
            title: activeDetails.title,
          );
        }
        return;
      }
      effectiveEpisode = rematched;
    } else if (switchedInGate &&
        effectiveEpisode == null &&
        !state.isMovie &&
        preGateHistoryItem != null &&
        preGateHistoryItem.season != null &&
        preGateHistoryItem.episode != null) {
      final hasResumedEpisode = activeDetails.episodes?.any(
            (e) =>
                e.season == preGateHistoryItem.season &&
                e.episode == preGateHistoryItem.episode,
          ) ??
          false;
      if (!hasResumedEpisode) {
        if (context.mounted) {
          final isRu = Localizations.localeOf(
            context,
          ).languageCode.startsWith('ru');
          ref.read(notificationServiceProvider).showError(
            isRu
                ? 'Сохранённая серия недоступна в выбранной озвучке'
                : 'Saved episode is unavailable in the selected voice',
            title: activeDetails.title,
          );
        }
        return;
      }
    }

    final variantId = state.activeVariantId ?? activeDetails.selectedVariantId;

    if (overrideUrl != null) {
      await ref
          .read(playbackLauncherProvider)
          .play(
            context,
            overrideUrl,
            baseItem: activeDetails,
            itemUrl: itemUrl,
            sourceSelectionMode: activeDetails.sourceSelectionMode,
            variantTitleId: activeDetails.variantTitleId,
            variantId: variantId,
          );
      return;
    }

    if (effectiveEpisode != null) {
      await ref
          .read(playbackLauncherProvider)
          .play(
            context,
            effectiveEpisode.url,
            baseItem: activeDetails,
            itemUrl: itemUrl,
            episode: effectiveEpisode,
            sourceSelectionMode: activeDetails.sourceSelectionMode,
            variantTitleId: activeDetails.variantTitleId,
            variantId: variantId,
          );
      return;
    }

    if (state.isMovie) {
      final firstMovieEp = activeDetails.episodes?.firstOrNull;
      if (firstMovieEp == null) {
        if (context.mounted) {
          final isRu = Localizations.localeOf(
            context,
          ).languageCode.startsWith('ru');
          ref.read(notificationServiceProvider).showError(
            isRu
                ? 'Нет доступных источников для выбранной озвучки'
                : 'No playable sources for the selected voice',
            title: activeDetails.title,
          );
        }
        return;
      }
      await ref
          .read(playbackLauncherProvider)
          .play(
            context,
            firstMovieEp.url,
            baseItem: activeDetails,
            itemUrl: itemUrl,
            episode: firstMovieEp,
            sourceSelectionMode: activeDetails.sourceSelectionMode,
            variantTitleId: activeDetails.variantTitleId,
            variantId: variantId,
          );
      return;
    }

    if (state.targetEpisode != null) {
      await ref
          .read(playbackLauncherProvider)
          .play(
            context,
            state.targetEpisode!.url,
            baseItem: activeDetails,
            itemUrl: itemUrl,
            episode: state.targetEpisode!,
            sourceSelectionMode: activeDetails.sourceSelectionMode,
            variantTitleId: activeDetails.variantTitleId,
            variantId: variantId,
          );
      return;
    }

    final firstSeason = state.seasonMap.keys.toList()..sort();
    if (firstSeason.isNotEmpty) {
      final ep = state.seasonMap[firstSeason.first]?.firstOrNull;
      if (ep != null) {
        await ref
            .read(playbackLauncherProvider)
            .play(
              context,
              ep.url,
              baseItem: activeDetails,
              itemUrl: itemUrl,
              episode: ep,
              sourceSelectionMode: activeDetails.sourceSelectionMode,
              variantTitleId: activeDetails.variantTitleId,
              variantId: variantId,
            );
      }
    }
  }
}
