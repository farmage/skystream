import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../domain/entity/multimedia_item.dart';
import '../../services/hdrezka_collections_service.dart';
import '../ai/gemini_plan_service.dart';
import '../domain/domain.dart';
import 'collection_executor.dart';
import 'execution_contracts.dart';
import 'tmdb_discover_executor.dart';
import 'tmdb_franchise_executor.dart';
import 'tmdb_person_executor.dart';
import 'tmdb_recommendation_executor.dart';
import 'tmdb_title_search_executor.dart';

/// Controls how [DiscoveryOrchestrator] handles [SearchIntent.titleSearch].
///
/// - [execute]: invokes [TmdbTitleSearchExecutor] (e.g. explicit AI prefix
///   `?`, `ai:`, `gemini:` or standalone AI mode).
/// - [delegateToExistingSearch]: skips [TmdbTitleSearchExecutor] and leaves
///   [DiscoverySessionState] unchanged so SkyStream's standard parallel title
///   searchers own the result without duplicating TMDB requests.
enum TitleSearchPolicy { execute, delegateToExistingSearch }

/// Unified domain result returned by [DiscoveryOrchestrator.execute].
///
/// Keeps TMDB media cards ([items]) and curated HDRezka collections
/// ([collections]) cleanly separated so UI can render independent shelves.
@immutable
class DiscoveryOrchestrationResult {
  final DiscoveryExecutionStatus status;
  final List<MultimediaItem> items;
  final List<HdrezkaCollection> collections;
  final List<EntityCandidate> candidates;
  final DiscoverySessionState session;
  final SearchIntent? appliedIntent;
  final String summary;
  final String? clarificationReason;
  final String? errorCode;
  final List<String> warnings;
  final Map<String, Object?> metadata;

  const DiscoveryOrchestrationResult({
    required this.status,
    required this.session,
    this.items = const [],
    this.collections = const [],
    this.candidates = const [],
    this.appliedIntent,
    this.summary = '',
    this.clarificationReason,
    this.errorCode,
    this.warnings = const [],
    this.metadata = const {},
  });
}

/// Central coordinator for semantic media discovery.
///
/// Orchestrates plan interpretation, session state transitions, primary TMDB
/// executor dispatch, and cache-only HDRezka collection enrichment.
abstract interface class DiscoveryOrchestrator {
  Future<DiscoveryOrchestrationResult> execute({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    TitleSearchPolicy titleSearchPolicy = TitleSearchPolicy.execute,
    CancelToken? cancelToken,
  });
}

/// Default implementation of [DiscoveryOrchestrator].
///
/// Enforces strict invariants:
/// 1. `GeminiPlanService.interpret()` runs before any catalog I/O and receives
///    only read-only cached collection snapshots (zero HDRezka network I/O).
/// 2. `invalid`, `failed`, `clarification`, and `reset` never invoke catalog
///    executors; `invalid`/`failed`/`clarification` leave [session] untouched.
/// 3. Valid `NEW`/`PATCH`/`REPLACE` transitions update the local session state
///    atomically before execution, and preserve the validated plan even if a
///    transient TMDB error occurs so the user's filters are not lost.
/// 4. Hybrid multi-source routing (D1.7):
///    - `collectionSearch`: resolves HDRezka collections from local cache
///      (verified Gemini IDs + `browseRelated` fallback) and runs TMDB
///      Discover/Keywords in parallel whenever filters or keyword concepts exist.
///    - Discovery intents (`recommendation`, `filterSearch`, `franchiseSearch`,
///      `personSearch`, explicit-AI `titleSearch`): runs the primary TMDB
///      executor and attaches verified cached HDRezka collections without ever
///      blocking TMDB or performing HDRezka network calls.
///    - Neither shelf is dropped when the other returns empty.
class DefaultDiscoveryOrchestrator implements DiscoveryOrchestrator {
  DefaultDiscoveryOrchestrator({
    required GeminiPlanService planService,
    required TmdbTitleSearchExecutor titleExecutor,
    required TmdbPersonExecutor personExecutor,
    required TmdbFranchiseExecutor franchiseExecutor,
    required TmdbDiscoverExecutor discoverExecutor,
    required TmdbRecommendationExecutor recommendationExecutor,
    required CollectionExecutor collectionExecutor,
    List<HdrezkaCollection> Function()? collectionCatalogProvider,
  }) : _planService = planService,
       _titleExecutor = titleExecutor,
       _personExecutor = personExecutor,
       _franchiseExecutor = franchiseExecutor,
       _discoverExecutor = discoverExecutor,
       _recommendationExecutor = recommendationExecutor,
       _collectionExecutor = collectionExecutor,
       _collectionCatalogProvider = collectionCatalogProvider;

  final GeminiPlanService _planService;
  final TmdbTitleSearchExecutor _titleExecutor;
  final TmdbPersonExecutor _personExecutor;
  final TmdbFranchiseExecutor _franchiseExecutor;
  final TmdbDiscoverExecutor _discoverExecutor;
  final TmdbRecommendationExecutor _recommendationExecutor;
  final CollectionExecutor _collectionExecutor;
  final List<HdrezkaCollection> Function()? _collectionCatalogProvider;

  @override
  Future<DiscoveryOrchestrationResult> execute({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    TitleSearchPolicy titleSearchPolicy = TitleSearchPolicy.execute,
    CancelToken? cancelToken,
  }) async {
    // 1. Semantic interpretation via GeminiPlanService (zero catalog network I/O).
    final cachedCollections =
        _collectionCatalogProvider?.call() ?? const <HdrezkaCollection>[];
    final interpretation = await _planService.interpret(
      query: query,
      session: session,
      locale: locale,
      availableCollections: cachedCollections,
      cancelToken: cancelToken,
    );

    final detectedLang = interpretation.detectedQueryLanguage
        ?.trim()
        .toLowerCase();
    final uiBaseLang = locale.uiLocale.split('-').first.trim().toLowerCase();
    final effectiveLocale = (detectedLang != null && detectedLang.isNotEmpty)
        ? locale.copyWith(
            queryLanguage: detectedLang,
            metadataLanguage:
                (locale.metadataLanguage == locale.uiLocale &&
                    detectedLang != uiBaseLang)
                ? detectedLang
                : locale.metadataLanguage,
          )
        : locale;

    switch (interpretation.status) {
      case PlanInterpretationStatus.failed:
        return DiscoveryOrchestrationResult(
          status: DiscoveryExecutionStatus.failed,
          session: session,
          errorCode: interpretation.errorCode ?? 'plan_interpretation_failed',
        );

      case PlanInterpretationStatus.invalid:
        return DiscoveryOrchestrationResult(
          status: DiscoveryExecutionStatus.failed,
          session: session,
          errorCode: 'invalid_search_plan',
          warnings: interpretation.validationErrors,
        );

      case PlanInterpretationStatus.clarification:
        return DiscoveryOrchestrationResult(
          status: DiscoveryExecutionStatus.ambiguous,
          session: session,
          summary: interpretation.summary,
          clarificationReason: interpretation.clarificationReason,
          warnings: const ['clarification_required'],
        );

      case PlanInterpretationStatus.reset:
        return DiscoveryOrchestrationResult(
          status: DiscoveryExecutionStatus.empty,
          session: session.reset(),
          summary: interpretation.summary,
          metadata: const {'session_reset': true},
        );

      case PlanInterpretationStatus.patch:
      case PlanInterpretationStatus.plan:
        break;
    }

    // 1b. Delegate plain title searches back to standard parallel searchers
    // BEFORE mutating session state or executing any TMDB request.
    if (interpretation.status == PlanInterpretationStatus.plan &&
        interpretation.plan!.intent == SearchIntent.titleSearch &&
        titleSearchPolicy == TitleSearchPolicy.delegateToExistingSearch) {
      return DiscoveryOrchestrationResult(
        status: DiscoveryExecutionStatus.empty,
        session: session,
        appliedIntent: SearchIntent.titleSearch,
        summary: interpretation.summary,
        metadata: const {'delegated_to_existing_search': true},
      );
    }

    // 2. Atomic session transition on local copy before executing any catalog I/O.
    final DiscoverySessionState transitionedSession;
    try {
      if (interpretation.status == PlanInterpretationStatus.patch) {
        transitionedSession = session.applyPatch(
          interpretation.patch!,
          locale: effectiveLocale,
        );
      } else {
        transitionedSession = session.applyPlan(
          interpretation.plan!,
          locale: effectiveLocale,
        );
      }
    } on Object catch (e) {
      return DiscoveryOrchestrationResult(
        status: DiscoveryExecutionStatus.failed,
        session: session,
        errorCode: 'session_transition_failed',
        warnings: [e.toString()],
      );
    }

    final activePlan = transitionedSession.activePlan;
    if (activePlan == null) {
      return DiscoveryOrchestrationResult(
        status: DiscoveryExecutionStatus.empty,
        session: transitionedSession,
        summary: interpretation.summary,
      );
    }

    // 3a. Collection search: resolve local HDRezka collections (verified IDs
    //     or browseRelated local ranking) AND optionally fetch companion TMDB
    //     titles via Discover+Keywords if filters or keywords exist.
    if (activePlan.intent == SearchIntent.collectionSearch) {
      return _executeCollectionHybrid(
        activePlan: activePlan,
        interpretation: interpretation,
        transitionedSession: transitionedSession,
        effectiveLocale: effectiveLocale,
        cancelToken: cancelToken,
      );
    }

    // 3b. Primary TMDB executor + cache-only HDRezka collection enrichment.
    final execResult = await _dispatchMediaExecutor(
      plan: activePlan,
      session: transitionedSession,
      locale: effectiveLocale,
      cancelToken: cancelToken,
    );

    final enrichmentResult = interpretation.matchedCollectionIds.isNotEmpty
        ? _collectionExecutor.resolveByIds(interpretation.matchedCollectionIds)
        : null;
    final enrichedCollections =
        enrichmentResult?.items ?? const <HdrezkaCollection>[];

    final combinedWarnings = <String>[
      ...execResult.warnings,
      if (enrichmentResult != null) ...enrichmentResult.warnings,
    ];
    final combinedMetadata = <String, Object?>{
      ...execResult.metadata,
      if (enrichmentResult != null && enrichmentResult.metadata.isNotEmpty)
        'collection_enrichment': enrichmentResult.metadata,
    };

    // D1-01: Never drop verified HDRezka collections when TMDB fails, is
    // empty, or is unresolved (surface partial status on TMDB failure while
    // keeping errorCode/warnings visible for diagnostics).
    final DiscoveryExecutionStatus effectiveStatus;
    if (enrichedCollections.isNotEmpty &&
        execResult.status == DiscoveryExecutionStatus.failed) {
      effectiveStatus = DiscoveryExecutionStatus.partial;
    } else if (enrichedCollections.isNotEmpty &&
        (execResult.status == DiscoveryExecutionStatus.empty ||
            execResult.status == DiscoveryExecutionStatus.unresolved)) {
      effectiveStatus = DiscoveryExecutionStatus.success;
    } else {
      effectiveStatus = execResult.status;
    }

    // 4. Commit shown MediaIdentity items only on success/partial; on TMDB
    // error preserve `transitionedSession` so the user's validated filters
    // remain intact for retry.
    final finalSession =
        (execResult.status == DiscoveryExecutionStatus.success ||
            execResult.status == DiscoveryExecutionStatus.partial)
        ? transitionedSession.recordShownResults([
            for (final item in execResult.items)
              ?MediaIdentity.tryFromItem(item),
          ])
        : transitionedSession;

    return DiscoveryOrchestrationResult(
      status: effectiveStatus,
      items: execResult.items,
      collections: enrichedCollections,
      candidates: execResult.candidates,
      session: finalSession,
      appliedIntent: activePlan.intent,
      summary: interpretation.summary,
      errorCode: execResult.errorCode,
      warnings: List<String>.unmodifiable(combinedWarnings),
      metadata: Map<String, Object?>.unmodifiable(combinedMetadata),
    );
  }

  Future<DiscoveryOrchestrationResult> _executeCollectionHybrid({
    required MediaSearchPlan activePlan,
    required PlanInterpretationResult interpretation,
    required DiscoverySessionState transitionedSession,
    required DiscoveryLocale effectiveLocale,
    required CancelToken? cancelToken,
  }) async {
    final warnings = <String>[];
    final metadata = <String, Object?>{};

    // Step A: Cache-only HDRezka collection lookup (zero network I/O).
    DiscoveryExecutionResult<HdrezkaCollection> colResult;
    if (interpretation.matchedCollectionIds.isNotEmpty) {
      colResult = _collectionExecutor.resolveByIds(
        interpretation.matchedCollectionIds,
      );
      warnings.addAll(colResult.warnings);
      if (colResult.items.isEmpty) {
        final fallbackCol = await _collectionExecutor.execute(
          query: activePlan.entity.collectionQuery ?? '',
          locale: effectiveLocale,
          mode: CollectionSearchMode.browseRelated,
          cancelToken: cancelToken,
        );
        warnings.addAll(fallbackCol.warnings);
        colResult = fallbackCol;
      }
    } else {
      colResult = await _collectionExecutor.execute(
        query: activePlan.entity.collectionQuery ?? '',
        locale: effectiveLocale,
        mode: CollectionSearchMode.browseRelated,
        cancelToken: cancelToken,
      );
      warnings.addAll(colResult.warnings);
    }
    metadata.addAll(colResult.metadata);

    // Step B: Companion TMDB Discover + Keywords whenever filters or keyword
    // concepts are available so thematic collection requests return both
    // HDRezka shelves and verified TMDB cards (or TMDB fallback when cache is
    // cold / no exact HDRezka collection matches).
    DiscoveryExecutionResult<MultimediaItem>? tmdbResult;
    final hasKeywords = activePlan.recommendation.keywordConcepts.isNotEmpty;
    if (activePlan.hasAnyFilter || hasKeywords) {
      final companionPlan = MediaSearchPlan(
        schemaVersion: activePlan.schemaVersion,
        intent: SearchIntent.filterSearch,
        target: activePlan.target,
        sessionOperation: activePlan.sessionOperation,
        filters: activePlan.filters,
        recommendation: hasKeywords
            ? PlanRecommendation(
                keywordConcepts: activePlan.recommendation.keywordConcepts,
              )
            : PlanRecommendation.empty,
        excludedIds: activePlan.excludedIds,
      );
      tmdbResult = await _discoverExecutor.execute(
        plan: companionPlan,
        locale: effectiveLocale,
        sessionExcludedIds: transitionedSession.effectiveExcludedIds,
        cancelToken: cancelToken,
      );
      warnings.addAll(tmdbResult.warnings);
      if (tmdbResult.metadata.isNotEmpty) {
        metadata['companion_tmdb'] = tmdbResult.metadata;
      }
    }

    final collections = colResult.items;
    final items = tmdbResult?.items ?? const <MultimediaItem>[];

    final finalSession = items.isNotEmpty
        ? transitionedSession.recordShownResults([
            for (final item in items) ?MediaIdentity.tryFromItem(item),
          ])
        : transitionedSession;

    final DiscoveryExecutionStatus combinedStatus;
    if (collections.isNotEmpty || items.isNotEmpty) {
      combinedStatus =
          (tmdbResult?.status == DiscoveryExecutionStatus.partial ||
              colResult.status == DiscoveryExecutionStatus.partial)
          ? DiscoveryExecutionStatus.partial
          : DiscoveryExecutionStatus.success;
    } else if (colResult.status == DiscoveryExecutionStatus.ambiguous) {
      combinedStatus = DiscoveryExecutionStatus.ambiguous;
    } else if (tmdbResult != null &&
        tmdbResult.status == DiscoveryExecutionStatus.failed) {
      combinedStatus = DiscoveryExecutionStatus.failed;
    } else {
      combinedStatus = colResult.status;
    }

    return DiscoveryOrchestrationResult(
      status: combinedStatus,
      items: items,
      collections: collections,
      candidates: colResult.candidates,
      session: finalSession,
      appliedIntent: activePlan.intent,
      summary: interpretation.summary,
      errorCode: combinedStatus == DiscoveryExecutionStatus.failed
          ? (tmdbResult?.errorCode ?? colResult.errorCode)
          : null,
      warnings: List<String>.unmodifiable(warnings),
      metadata: Map<String, Object?>.unmodifiable(metadata),
    );
  }

  Future<DiscoveryExecutionResult<MultimediaItem>> _dispatchMediaExecutor({
    required MediaSearchPlan plan,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    required CancelToken? cancelToken,
  }) async {
    final excluded = session.effectiveExcludedIds;

    return switch (plan.intent) {
      SearchIntent.titleSearch => _titleExecutor.execute(
        title: plan.entity.title ?? '',
        target: plan.target,
        locale: locale,
        excludedIds: excluded,
        cancelToken: cancelToken,
      ),
      SearchIntent.personSearch => _personExecutor.execute(
        personName: plan.entity.personName ?? '',
        role: plan.entity.personRole,
        target: plan.target,
        locale: locale,
        cancelToken: cancelToken,
      ),
      SearchIntent.franchiseSearch => _franchiseExecutor.execute(
        franchiseName: plan.entity.franchiseName ?? '',
        locale: locale,
        cancelToken: cancelToken,
      ),
      SearchIntent.filterSearch => _discoverExecutor.execute(
        plan: plan,
        locale: locale,
        sessionExcludedIds: excluded,
        cancelToken: cancelToken,
      ),
      SearchIntent.recommendation => _recommendationExecutor.execute(
        plan: plan,
        locale: locale,
        sessionExcludedIds: excluded,
        cancelToken: cancelToken,
      ),
      SearchIntent.collectionSearch => throw StateError(
        'collectionSearch handled before media executor dispatch',
      ),
      SearchIntent.followUp => DiscoveryExecutionResult.failed(
        'unresolved_follow_up_intent',
      ),
    };
  }
}
