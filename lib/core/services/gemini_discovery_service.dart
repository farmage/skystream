import 'dart:ui' show PlatformDispatcher;

import 'package:dio/dio.dart';

import '../config/gemini_config.dart';
import '../discovery/ai/gemini_plan_service.dart';
import '../discovery/domain/domain.dart';
import '../discovery/execution/collection_executor.dart';
import '../discovery/execution/discovery_orchestrator.dart';
import '../discovery/execution/execution_contracts.dart';
import '../discovery/execution/tmdb_discover_executor.dart';
import '../discovery/execution/tmdb_franchise_executor.dart';
import '../discovery/execution/tmdb_person_executor.dart';
import '../discovery/execution/tmdb_recommendation_executor.dart';
import '../discovery/execution/tmdb_title_search_executor.dart';
import '../discovery/session/discovery_session_manager.dart';
import '../domain/entity/multimedia_item.dart';
import '../logger/app_logger.dart';
import 'hdrezka_collections_service.dart';
import 'tmdb_service.dart';

/// Legacy compatibility DTO kept while existing UI contracts reference it.
///
/// New discovery results populate real TMDB [MultimediaItem] cards directly
/// via domain executors rather than model-invented recommendation lists.
class GeminiRecommendation {
  final String title;
  final String originalTitle;
  final int? year;
  final String mediaType;
  final String reason;

  const GeminiRecommendation({
    required this.title,
    required this.originalTitle,
    required this.year,
    required this.mediaType,
    required this.reason,
  });

  factory GeminiRecommendation.fromJson(Map<String, dynamic> json) {
    final rawType = (json['media_type'] as String? ?? 'movie')
        .trim()
        .toLowerCase();
    return GeminiRecommendation(
      title: (json['title'] as String? ?? '').trim(),
      originalTitle: (json['original_title'] as String? ?? '').trim(),
      year: (json['year'] as num?)?.toInt(),
      mediaType: rawType == 'tv' || rawType == 'series' ? 'tv' : 'movie',
      reason: (json['reason'] as String? ?? '').trim(),
    );
  }
}

/// Deprecated compatibility record from the pre-C6 history model.
@Deprecated('Use DiscoverySessionState via DiscoverySessionManager instead')
class GeminiDiscoveryTurn {
  final String query;
  final String summary;
  final List<GeminiRecommendation> recommendations;
  final List<String> collectionIds;

  const GeminiDiscoveryTurn({
    required this.query,
    required this.summary,
    required this.recommendations,
    this.collectionIds = const [],
  });
}

/// Legacy UI adapter result returned by [GeminiDiscoveryService.discover].
class GeminiDiscoveryResult {
  final bool isDiscovery;
  final bool isFollowUp;
  final String summary;
  final List<GeminiRecommendation> recommendations;
  final List<MultimediaItem> items;
  final List<HdrezkaCollection> collections;
  final String? clarificationReason;
  final String? errorCode;
  final List<String> warnings;

  const GeminiDiscoveryResult({
    this.isDiscovery = false,
    this.isFollowUp = false,
    required this.summary,
    required this.recommendations,
    required this.items,
    this.collections = const [],
    this.clarificationReason,
    this.errorCode,
    this.warnings = const [],
  });

  bool get isEmpty => items.isEmpty && collections.isEmpty;
}

/// Backwards-compatible Facade over SkyStream's language-independent Discovery
/// architecture ([DiscoverySessionManager] → [DiscoveryOrchestrator] →
/// [GeminiPlanService] + verified TMDB / cache-only Collection executors).
///
/// Preserves the public contract consumed by `search_provider.dart`,
/// `search_sources.dart`, and `search_screen.dart` without touching TV UI.
class GeminiDiscoveryService {
  GeminiDiscoveryService({
    TmdbService? tmdb,
    HdrezkaCollectionsService? collectionsService,
    Dio? dio,
    Dio? tmdbDio,
    DiscoverySessionManager? sessionManager,
    DiscoveryOrchestrator? orchestrator,
    CollectionCatalogCache? collectionCache,
    CollectionCatalogRefreshService? collectionRefresher,
    Map<String, List<String>> collectionAliases = const {},
    this.maxHistoryTurns = 8,
  }) : _collectionCache = collectionCache ?? CollectionCatalogCache() {
    _collectionRefresher =
        collectionRefresher ??
        (collectionsService != null
            ? CollectionCatalogRefreshService(
                cache: _collectionCache,
                fetcher: ({CancelToken? cancelToken}) => collectionsService
                    .getAllCollections(cancelToken: cancelToken),
              )
            : null);

    _collectionExecutor = CacheOnlyCollectionExecutor(
      cache: _collectionCache,
      aliasesByCollectionId: collectionAliases,
    );

    if (sessionManager != null) {
      _sessionManager = sessionManager;
    } else {
      final effectiveOrchestrator =
          orchestrator ??
          _buildDefaultOrchestrator(
            geminiDio: dio,
            tmdbDio: tmdbDio ?? dio ?? Dio(),
            collectionExecutor: _collectionExecutor,
          );
      _sessionManager = DiscoverySessionManager(
        orchestrator: effectiveOrchestrator,
      );
    }
  }

  final int maxHistoryTurns;
  final CollectionCatalogCache _collectionCache;
  late final CollectionCatalogRefreshService? _collectionRefresher;
  late final CacheOnlyCollectionExecutor _collectionExecutor;
  late final DiscoverySessionManager _sessionManager;
  String? _lastSummary;

  static final RegExp _explicitPrefixRegex = RegExp(
    r'^(?:\?|ai:|gemini:)\s*',
    caseSensitive: false,
  );

  /// Deprecated legacy history getter (empty in the session-state model).
  @Deprecated('Use sessionState and turnCount instead')
  List<GeminiDiscoveryTurn> get history => const [];

  /// Active domain session state managed by [DiscoverySessionManager].
  DiscoverySessionState get sessionState => _sessionManager.state;

  /// Number of discovery turns retained in the active session.
  int get turnCount => _sessionManager.turnCount;

  /// True when an active discovery session exists.
  bool get hasHistory => _sessionManager.hasActiveSession;

  /// Most recent non-empty summary returned by the orchestrator.
  String? get lastSummary => _lastSummary;

  /// Cancels any active discovery request and resets the session.
  void clearHistory() {
    _sessionManager.reset();
    _lastSummary = null;
  }

  /// Explicitly refreshes the local HDRezka collection cache without blocking
  /// ordinary search queries.
  Future<CollectionRefreshResult?> warmCollectionCache({
    CancelToken? cancelToken,
  }) async {
    final refresher = _collectionRefresher;
    if (refresher == null) return null;
    return refresher.refresh(cancelToken: cancelToken);
  }

  /// Strips an explicit `?`, `ai:`, or `gemini:` prefix if present.
  static String stripExplicitPrefix(String query) =>
      query.trim().replaceFirst(_explicitPrefixRegex, '').trim();

  /// True when [query] explicitly requests Gemini AI (`? ...`, `ai: ...`,
  /// `gemini: ...`).
  static bool hasExplicitPrefix(String query) =>
      _explicitPrefixRegex.hasMatch(query.trim());

  /// Executes semantic discovery through [DiscoverySessionManager] and adapts
  /// the domain result into [GeminiDiscoveryResult] for existing search UI.
  Future<GeminiDiscoveryResult> discover(
    String query, {
    CancelToken? cancelToken,
    String? language,
    DiscoveryLocale? locale,
  }) async {
    if (!GeminiConfig.isConfigured) {
      return const GeminiDiscoveryResult(
        summary: '',
        recommendations: [],
        items: [],
      );
    }

    final explicitPrefix = hasExplicitPrefix(query);
    final cleanQuery = stripExplicitPrefix(query);
    if (cleanQuery.length < 2) {
      return const GeminiDiscoveryResult(
        summary: '',
        recommendations: [],
        items: [],
      );
    }

    final effectiveLocale = locale ?? _resolveLocale(language);
    final previousTurns = _sessionManager.turnCount;

    var orchestration = await _sessionManager.runQuery(
      query: cleanQuery,
      locale: effectiveLocale,
      titleSearchPolicy: explicitPrefix
          ? TitleSearchPolicy.execute
          : TitleSearchPolicy.delegateToExistingSearch,
      externalCancelToken: cancelToken,
    );

    // If the user explicitly asked for a curated collection while the cache
    // was cold, perform a single decoupled refresh and re-run cache lookup
    // (ordinary searches still make zero HDRezka calls).
    if (orchestration.appliedIntent == SearchIntent.collectionSearch &&
        orchestration.collections.isEmpty &&
        orchestration.warnings.contains(
          CacheOnlyCollectionExecutor.catalogUnavailableWarning,
        ) &&
        _collectionRefresher != null) {
      final refreshed = await _collectionRefresher.refresh(
        cancelToken: cancelToken,
      );
      if (refreshed.succeeded) {
        final colQuery =
            orchestration.session.activePlan?.entity.collectionQuery ??
            cleanQuery;
        final retry = await _collectionExecutor.execute(
          query: colQuery,
          locale: orchestration.session.locale ?? effectiveLocale,
          cancelToken: cancelToken,
        );
        orchestration = DiscoveryOrchestrationResult(
          status: retry.status,
          collections: retry.items,
          candidates: retry.candidates,
          session: orchestration.session,
          appliedIntent: orchestration.appliedIntent,
          summary: orchestration.summary,
          errorCode: retry.errorCode,
          warnings: retry.warnings,
          metadata: retry.metadata,
        );
      }
    }

    // Delegated plain title search: let SkyStream's standard providers own it.
    if (orchestration.metadata['delegated_to_existing_search'] == true) {
      return GeminiDiscoveryResult(
        isDiscovery: false,
        isFollowUp: false,
        summary: orchestration.summary,
        recommendations: const [],
        items: const [],
      );
    }

    // Session reset: clear summary cleanly.
    if (orchestration.metadata['session_reset'] == true) {
      _lastSummary = null;
      return GeminiDiscoveryResult(
        isDiscovery: false,
        isFollowUp: false,
        summary: orchestration.summary,
        recommendations: const [],
        items: const [],
      );
    }

    if (orchestration.status == DiscoveryExecutionStatus.failed) {
      talker.warning(
        'GeminiDiscoveryService: discovery failed '
        '(${orchestration.errorCode}): ${orchestration.warnings.join(', ')}',
      );
      return GeminiDiscoveryResult(
        isDiscovery: false,
        isFollowUp: false,
        summary: '',
        recommendations: const [],
        items: const [],
        errorCode: orchestration.errorCode,
        warnings: orchestration.warnings,
      );
    }

    if (orchestration.summary.isNotEmpty) {
      _lastSummary = orchestration.summary;
    }

    final isFollowUp =
        previousTurns > 0 && orchestration.session.turnCount > previousTurns;

    final stampedItems = List<MultimediaItem>.unmodifiable([
      for (final item in orchestration.items) _stampGeminiItem(item),
    ]);

    return GeminiDiscoveryResult(
      isDiscovery: true,
      isFollowUp: isFollowUp,
      summary: orchestration.summary,
      recommendations: const [],
      items: stampedItems,
      collections: orchestration.collections,
      clarificationReason: orchestration.clarificationReason,
      warnings: orchestration.warnings,
    );
  }

  static DefaultDiscoveryOrchestrator _buildDefaultOrchestrator({
    required Dio? geminiDio,
    required Dio tmdbDio,
    required CollectionExecutor collectionExecutor,
  }) {
    final discoverExecutor = TmdbHttpDiscoverExecutor(dio: tmdbDio);
    return DefaultDiscoveryOrchestrator(
      planService: GeminiHttpPlanService(dio: geminiDio),
      titleExecutor: TmdbHttpTitleSearchExecutor(dio: tmdbDio),
      personExecutor: TmdbHttpPersonExecutor(dio: tmdbDio),
      franchiseExecutor: TmdbHttpFranchiseExecutor(dio: tmdbDio),
      discoverExecutor: discoverExecutor,
      recommendationExecutor: TmdbHttpRecommendationExecutor(
        dio: tmdbDio,
        discoverFallback: discoverExecutor,
      ),
      collectionExecutor: collectionExecutor,
    );
  }

  static DiscoveryLocale _resolveLocale(String? explicitLanguage) {
    final platformLocale = PlatformDispatcher.instance.locale;
    final platformLang = platformLocale.languageCode.trim().isNotEmpty
        ? platformLocale.languageCode.trim().toLowerCase()
        : 'en';
    final platformCountry = platformLocale.countryCode?.trim();
    final uiTag = (platformCountry != null && platformCountry.isNotEmpty)
        ? '$platformLang-${platformCountry.toUpperCase()}'
        : platformLang;

    if (explicitLanguage != null && explicitLanguage.trim().isNotEmpty) {
      final tag = explicitLanguage.trim();
      final base = tag.split(RegExp(r'[-_]')).first.toLowerCase();
      return DiscoveryLocale(
        uiLocale: uiTag,
        queryLanguage: base,
        metadataLanguage: tag,
      );
    }

    return DiscoveryLocale(
      uiLocale: uiTag,
      queryLanguage: platformLang,
      metadataLanguage: uiTag,
    );
  }

  static MultimediaItem _stampGeminiItem(MultimediaItem item) {
    return MultimediaItem(
      title: item.title,
      url: item.url,
      posterUrl: item.posterUrl,
      bannerUrl: item.bannerUrl,
      logoUrl: item.logoUrl,
      description: item.description,
      contentType: item.contentType,
      provider: 'gemini_ai',
      year: item.year,
      score: item.score,
      tmdbId: item.tmdbId,
      imdbId: item.imdbId,
      source: 'gemini_ai',
    );
  }
}
