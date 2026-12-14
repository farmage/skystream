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
/// Orchestrates plan interpretation, session state transitions, and strict
/// single-intent routing to domain executors without embedding catalog logic.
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
/// 1. `GeminiPlanService.interpret()` runs before any catalog I/O.
/// 2. `invalid`, `failed`, `clarification`, and `reset` never invoke catalog
///    executors; `invalid`/`failed`/`clarification` leave [session] untouched.
/// 3. Valid `NEW`/`PATCH`/`REPLACE` transitions update the local session state
///    atomically before execution, and preserve the validated plan even if a
///    transient TMDB error occurs so the user's filters are not lost.
/// 4. Dispatches strictly to the single executor matching the active intent.
class DefaultDiscoveryOrchestrator implements DiscoveryOrchestrator {
  DefaultDiscoveryOrchestrator({
    required GeminiPlanService planService,
    required TmdbTitleSearchExecutor titleExecutor,
    required TmdbPersonExecutor personExecutor,
    required TmdbFranchiseExecutor franchiseExecutor,
    required TmdbDiscoverExecutor discoverExecutor,
    required TmdbRecommendationExecutor recommendationExecutor,
    required CollectionExecutor collectionExecutor,
  }) : _planService = planService,
       _titleExecutor = titleExecutor,
       _personExecutor = personExecutor,
       _franchiseExecutor = franchiseExecutor,
       _discoverExecutor = discoverExecutor,
       _recommendationExecutor = recommendationExecutor,
       _collectionExecutor = collectionExecutor;

  final GeminiPlanService _planService;
  final TmdbTitleSearchExecutor _titleExecutor;
  final TmdbPersonExecutor _personExecutor;
  final TmdbFranchiseExecutor _franchiseExecutor;
  final TmdbDiscoverExecutor _discoverExecutor;
  final TmdbRecommendationExecutor _recommendationExecutor;
  final CollectionExecutor _collectionExecutor;

  @override
  Future<DiscoveryOrchestrationResult> execute({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    TitleSearchPolicy titleSearchPolicy = TitleSearchPolicy.execute,
    CancelToken? cancelToken,
  }) async {
    // 1. Semantic interpretation via GeminiPlanService (zero catalog calls yet).
    final interpretation = await _planService.interpret(
      query: query,
      session: session,
      locale: locale,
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

    // 3. Dispatch strictly to the single executor for activePlan.intent.
    if (activePlan.intent == SearchIntent.collectionSearch) {
      final colResult = await _collectionExecutor.execute(
        query: activePlan.entity.collectionQuery ?? '',
        locale: effectiveLocale,
        cancelToken: cancelToken,
      );
      return DiscoveryOrchestrationResult(
        status: colResult.status,
        collections: colResult.items,
        candidates: colResult.candidates,
        session: transitionedSession,
        appliedIntent: activePlan.intent,
        summary: interpretation.summary,
        errorCode: colResult.errorCode,
        warnings: colResult.warnings,
        metadata: colResult.metadata,
      );
    }

    final execResult = await _dispatchMediaExecutor(
      plan: activePlan,
      session: transitionedSession,
      locale: effectiveLocale,
      cancelToken: cancelToken,
    );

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
      status: execResult.status,
      items: execResult.items,
      candidates: execResult.candidates,
      session: finalSession,
      appliedIntent: activePlan.intent,
      summary: interpretation.summary,
      errorCode: execResult.errorCode,
      warnings: execResult.warnings,
      metadata: execResult.metadata,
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
