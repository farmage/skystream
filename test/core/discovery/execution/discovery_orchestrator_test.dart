import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/ai/gemini_plan_service.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/discovery/execution/collection_executor.dart';
import 'package:skystream/core/discovery/execution/discovery_orchestrator.dart';
import 'package:skystream/core/discovery/execution/execution_contracts.dart';
import 'package:skystream/core/discovery/execution/tmdb_discover_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_franchise_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_person_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_recommendation_executor.dart';
import 'package:skystream/core/discovery/execution/tmdb_title_search_executor.dart';
import 'package:skystream/core/discovery/session/discovery_session_manager.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';
import 'package:skystream/core/services/hdrezka_collections_service.dart';

class _StubPlanService implements GeminiPlanService {
  _StubPlanService(this.handler);

  final Future<PlanInterpretationResult> Function({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  })
  handler;

  @override
  Future<PlanInterpretationResult> interpret({
    required String query,
    required DiscoverySessionState session,
    required DiscoveryLocale locale,
    List<HdrezkaCollection> availableCollections = const [],
    CancelToken? cancelToken,
  }) => handler(
    query: query,
    session: session,
    locale: locale,
    cancelToken: cancelToken,
  );
}

class _SpyTitleExecutor implements TmdbTitleSearchExecutor {
  int calls = 0;
  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String title,
    required MediaTarget target,
    required DiscoveryLocale locale,
    Set<MediaIdentity> excludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    calls++;
    return DiscoveryExecutionResult.success([
      MultimediaItem(
        title: title,
        url: 'tmdb://movie/10',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        tmdbId: 10,
      ),
    ]);
  }
}

class _SpyPersonExecutor implements TmdbPersonExecutor {
  int calls = 0;
  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String personName,
    required PersonRole role,
    required MediaTarget target,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return DiscoveryExecutionResult.success([
      MultimediaItem(
        title: 'By $personName',
        url: 'tmdb://movie/20',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        tmdbId: 20,
      ),
    ]);
  }
}

class _SpyFranchiseExecutor implements TmdbFranchiseExecutor {
  int calls = 0;
  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required String franchiseName,
    required DiscoveryLocale locale,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return DiscoveryExecutionResult.success([
      MultimediaItem(
        title: '$franchiseName 1',
        url: 'tmdb://movie/30',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        tmdbId: 30,
      ),
    ]);
  }
}

class _SpyDiscoverExecutor implements TmdbDiscoverExecutor {
  int calls = 0;
  Set<MediaIdentity> lastExcluded = const {};
  DiscoveryExecutionResult<MultimediaItem>? nextResult;

  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    calls++;
    lastExcluded = sessionExcludedIds;
    if (nextResult != null) return nextResult!;
    return DiscoveryExecutionResult.success([
      MultimediaItem(
        title: 'Filtered Result',
        url: 'tmdb://movie/40',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        tmdbId: 40,
      ),
    ]);
  }
}

class _SpyRecExecutor implements TmdbRecommendationExecutor {
  int calls = 0;
  @override
  Future<DiscoveryExecutionResult<MultimediaItem>> execute({
    required MediaSearchPlan plan,
    required DiscoveryLocale locale,
    Set<MediaIdentity> sessionExcludedIds = const {},
    CancelToken? cancelToken,
  }) async {
    calls++;
    return DiscoveryExecutionResult.success([
      MultimediaItem(
        title: 'Recommended Result',
        url: 'tmdb://movie/50',
        posterUrl: '',
        contentType: MultimediaContentType.movie,
        tmdbId: 50,
      ),
    ]);
  }
}

class _SpyCollectionExecutor implements CollectionExecutor {
  int calls = 0;
  int resolveByIdsCalls = 0;
  static const _sample = HdrezkaCollection(
    id: '137',
    title: 'Фильмы про Новый год и Рождество',
    url: 'https://hdrzk.org/collections/137/',
    coverUrl: 'https://img/137.jpg',
    count: 1173,
  );

  @override
  Future<DiscoveryExecutionResult<HdrezkaCollection>> execute({
    required String query,
    required DiscoveryLocale locale,
    CollectionSearchMode mode = CollectionSearchMode.resolveSingle,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return DiscoveryExecutionResult.success(const [_sample]);
  }

  @override
  DiscoveryExecutionResult<HdrezkaCollection> resolveByIds(
    List<String> ids, {
    int maxResults = 3,
  }) {
    resolveByIdsCalls++;
    if (ids.contains('137')) {
      return DiscoveryExecutionResult.success(const [_sample]);
    }
    return DiscoveryExecutionResult.unresolved(
      warnings: [for (final id in ids) 'unknown_collection_id:$id'],
    );
  }
}

class _FakeHttpAdapter implements HttpClientAdapter {
  _FakeHttpAdapter(this.handler);
  final ResponseBody Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.cancelToken?.isCancelled ?? false) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.cancel,
      );
    }
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  const locale = DiscoveryLocale(
    uiLocale: 'en-US',
    queryLanguage: 'es',
    metadataLanguage: 'es-ES',
  );

  group('TmdbHttpTitleSearchExecutor', () {
    test('searches movie/tv/both and applies typed MediaIdentity exclusions without cross-catalog collision', () async {
      final dio = Dio()
        ..httpClientAdapter = _FakeHttpAdapter((options) {
          if (options.path == '/search/movie') {
            return ResponseBody.fromString(
              jsonEncode({
                'results': [
                  {
                    'id': 500,
                    'title': 'Dune',
                    'release_date': '2021-09-15',
                    'popularity': 100.0,
                  },
                ],
              }),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/json; charset=utf-8'],
              },
            );
          }
          return ResponseBody.fromString(
            jsonEncode({
              'results': [
                {
                  'id': 500,
                  'name': 'Dune: Prophecy',
                  'first_air_date': '2024-11-17',
                  'popularity': 90.0,
                },
              ],
            }),
            200,
            headers: {
              Headers.contentTypeHeader: ['application/json; charset=utf-8'],
            },
          );
        });

      final exec = TmdbHttpTitleSearchExecutor(
        dio: dio,
        apiKeyProvider: () => 'k',
      );
      final res = await exec.execute(
        title: 'Dune',
        target: MediaTarget.both,
        locale: locale,
        excludedIds: {
          const MediaIdentity(
            contentType: MultimediaContentType.movie,
            tmdbId: 500,
          ),
        },
      );

      expect(res.status, DiscoveryExecutionStatus.success);
      expect(res.items.length, 1);
      expect(res.items.single.contentType, MultimediaContentType.series);
      expect(res.items.single.tmdbId, 500);
    });
  });

  group(
    'DefaultDiscoveryOrchestrator strict intent routing & error policy',
    () {
      test(
        'routes each intent strictly to its single dedicated executor',
        () async {
          final titleSpy = _SpyTitleExecutor();
          final personSpy = _SpyPersonExecutor();
          final franchiseSpy = _SpyFranchiseExecutor();
          final discoverSpy = _SpyDiscoverExecutor();
          final recSpy = _SpyRecExecutor();
          final colSpy = _SpyCollectionExecutor();

          late PlanInterpretationResult nextInterpretation;
          final orchestrator = DefaultDiscoveryOrchestrator(
            planService: _StubPlanService(
              ({
                required query,
                required session,
                required locale,
                cancelToken,
              }) async => nextInterpretation,
            ),
            titleExecutor: titleSpy,
            personExecutor: personSpy,
            franchiseExecutor: franchiseSpy,
            discoverExecutor: discoverSpy,
            recommendationExecutor: recSpy,
            collectionExecutor: colSpy,
          );

          // 1. titleSearch
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.titleSearch,
              target: MediaTarget.movie,
              entity: PlanEntity(title: 'Dune'),
            ),
          );
          final rTitle = await orchestrator.execute(
            query: 'Dune',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(rTitle.appliedIntent, SearchIntent.titleSearch);
          expect(titleSpy.calls, 1);
          expect(colSpy.calls, 0);

          final existingSession = DiscoverySessionState.empty.startNew(
            const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.movie,
              filters: PlanFilters(yearFrom: 2024),
            ),
            locale: locale,
          );
          final rDelegated = await orchestrator.execute(
            query: 'Dune',
            session: existingSession,
            locale: locale,
            titleSearchPolicy: TitleSearchPolicy.delegateToExistingSearch,
          );
          expect(rDelegated.appliedIntent, SearchIntent.titleSearch);
          expect(rDelegated.metadata['delegated_to_existing_search'], isTrue);
          expect(rDelegated.items, isEmpty);
          expect(rDelegated.session, existingSession);
          expect(titleSpy.calls, 1);

          // 2. personSearch
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.personSearch,
              target: MediaTarget.movie,
              entity: PlanEntity(
                personName: 'Christopher Nolan',
                personRole: PersonRole.director,
              ),
            ),
          );
          await orchestrator.execute(
            query: 'Nolan movies',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(personSpy.calls, 1);

          // 3. franchiseSearch
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.franchiseSearch,
              target: MediaTarget.movie,
              entity: PlanEntity(franchiseName: 'Die Hard'),
            ),
          );
          await orchestrator.execute(
            query: 'all Die Hard movies',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(franchiseSpy.calls, 1);

          // 4. collectionSearch (only time CollectionExecutor is called!)
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.collectionSearch,
              target: MediaTarget.both,
              entity: PlanEntity(collectionQuery: 'Christmas'),
            ),
          );
          final rCol = await orchestrator.execute(
            query: 'Christmas collection',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(rCol.collections.single.id, '137');
          expect(colSpy.calls, 1);

          // 5. filterSearch
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.filterSearch,
              target: MediaTarget.movie,
              filters: PlanFilters(genreConcepts: ['science_fiction']),
            ),
          );
          await orchestrator.execute(
            query: 'sci-fi movies',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(discoverSpy.calls, 1);

          // 6. recommendation
          nextInterpretation = PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.recommendation,
              target: MediaTarget.movie,
              recommendation: PlanRecommendation(
                seedEntities: [
                  SeedEntity(title: 'Interstellar', target: MediaTarget.movie),
                ],
              ),
            ),
          );
          await orchestrator.execute(
            query: 'like Interstellar',
            session: DiscoverySessionState.empty,
            locale: locale,
          );
          expect(recSpy.calls, 1);
        },
      );

      test('never invokes catalog executors on invalid/failed/clarification/reset and preserves validated plan on transient TMDB error', () async {
        final discoverSpy = _SpyDiscoverExecutor();
        late PlanInterpretationResult nextInterpretation;

        final orchestrator = DefaultDiscoveryOrchestrator(
          planService: _StubPlanService(
            ({
              required query,
              required session,
              required locale,
              cancelToken,
            }) async => nextInterpretation,
          ),
          titleExecutor: _SpyTitleExecutor(),
          personExecutor: _SpyPersonExecutor(),
          franchiseExecutor: _SpyFranchiseExecutor(),
          discoverExecutor: discoverSpy,
          recommendationExecutor: _SpyRecExecutor(),
          collectionExecutor: _SpyCollectionExecutor(),
        );

        // Turn 1: Valid NEW filter_search -> records shown movie:40
        nextInterpretation = PlanInterpretationResult.plan(
          const MediaSearchPlan(
            intent: SearchIntent.filterSearch,
            target: MediaTarget.movie,
            filters: PlanFilters(
              genreConcepts: ['science_fiction'],
              yearFrom: 2020,
            ),
          ),
          summary: 'Sci-fi from 2020',
        );
        final t1 = await orchestrator.execute(
          query: 'sci-fi from 2020',
          session: DiscoverySessionState.empty,
          locale: locale,
        );
        expect(t1.status, DiscoveryExecutionStatus.success);
        expect(t1.session.turnCount, 1);
        expect(t1.session.previousResultIds, const [
          MediaIdentity(contentType: MultimediaContentType.movie, tmdbId: 40),
        ]);

        // Turn 2: Invalid interpretation -> ZERO executor calls, session unchanged!
        nextInterpretation = PlanInterpretationResult.invalid(const [
          'bad_plan',
        ]);
        final t2 = await orchestrator.execute(
          query: 'gibberish',
          session: t1.session,
          locale: locale,
        );
        expect(t2.status, DiscoveryExecutionStatus.failed);
        expect(t2.session, t1.session);
        expect(discoverSpy.calls, 1);

        // Turn 3: Clarification -> ZERO executor calls, session unchanged!
        nextInterpretation = PlanInterpretationResult.clarification(
          reason: 'Movies or TV?',
        );
        final t3 = await orchestrator.execute(
          query: 'ambiguous',
          session: t1.session,
          locale: locale,
        );
        expect(t3.status, DiscoveryExecutionStatus.ambiguous);
        expect(t3.clarificationReason, 'Movies or TV?');
        expect(t3.session, t1.session);
        expect(discoverSpy.calls, 1);

        // Turn 4: Valid PATCH + transient TMDB 503 -> new validated plan IS preserved!
        discoverSpy.nextResult = DiscoveryExecutionResult.failed('http_503');
        nextInterpretation = PlanInterpretationResult.patch(
          const MediaSearchPlanPatch(
            sessionOperation: PatchValue.value(SessionOperation.patch),
            filters: PlanFiltersPatch(minimumRating: PatchValue.value(8.0)),
          ),
          summary: 'Min rating 8.0',
        );
        final t4 = await orchestrator.execute(
          query: 'rating 8+',
          session: t1.session,
          locale: locale,
        );
        expect(t4.status, DiscoveryExecutionStatus.failed);
        expect(t4.errorCode, 'http_503');
        expect(t4.session.turnCount, 2);
        expect(t4.session.activePlan!.filters.minimumRating, 8.0);
        expect(t4.session.activePlan!.filters.genreConcepts, [
          'science_fiction',
        ]);
        expect(t4.session.previousResultIds, t1.session.previousResultIds);

        // Turn 5: RESET -> clears session without invoking any executor (idempotent on empty too)
        nextInterpretation = PlanInterpretationResult.reset(summary: 'Cleared');
        final t5 = await orchestrator.execute(
          query: 'reset',
          session: t4.session,
          locale: locale,
        );
        expect(t5.session, DiscoverySessionState.empty);
        final t5Idempotent = await orchestrator.execute(
          query: 'reset again',
          session: DiscoverySessionState.empty,
          locale: locale,
        );
        expect(t5Idempotent.session, DiscoverySessionState.empty);
        expect(discoverSpy.calls, 2);
      });
    },
  );

  group('DiscoverySessionManager concurrency & cancellation (C6.3.3)', () {
    test('cancels prior in-flight query and prevents stale result from overwriting newer session state', () async {
      final firstStarted = Completer<void>();
      final firstTokenCancelled = Completer<bool>();
      final releaseFirst = Completer<void>();

      final orchestrator = DefaultDiscoveryOrchestrator(
        planService: _StubPlanService(({
          required query,
          required session,
          required locale,
          cancelToken,
        }) async {
          if (query == 'slow_first') {
            firstStarted.complete();
            unawaited(
              cancelToken!.whenCancel.then((_) {
                if (!firstTokenCancelled.isCompleted) {
                  firstTokenCancelled.complete(true);
                }
              }),
            );
            await releaseFirst.future;
            return PlanInterpretationResult.plan(
              const MediaSearchPlan(
                intent: SearchIntent.titleSearch,
                target: MediaTarget.movie,
                entity: PlanEntity(title: 'Stale Movie'),
              ),
            );
          }
          return PlanInterpretationResult.plan(
            const MediaSearchPlan(
              intent: SearchIntent.titleSearch,
              target: MediaTarget.movie,
              entity: PlanEntity(title: 'Fresh Movie'),
            ),
          );
        }),
        titleExecutor: _SpyTitleExecutor(),
        personExecutor: _SpyPersonExecutor(),
        franchiseExecutor: _SpyFranchiseExecutor(),
        discoverExecutor: _SpyDiscoverExecutor(),
        recommendationExecutor: _SpyRecExecutor(),
        collectionExecutor: _SpyCollectionExecutor(),
      );

      final manager = DiscoverySessionManager(orchestrator: orchestrator);

      final firstFuture = manager.runQuery(query: 'slow_first', locale: locale);
      await firstStarted.future;

      final secondRes = await manager.runQuery(
        query: 'fast_second',
        locale: locale,
      );
      expect(await firstTokenCancelled.future, isTrue);
      expect(secondRes.session.activePlan!.entity.title, 'Fresh Movie');
      expect(manager.state.activePlan!.entity.title, 'Fresh Movie');

      // Even if the slow first call completes afterwards, it must NOT overwrite state!
      releaseFirst.complete();
      await firstFuture;
      expect(manager.state.activePlan!.entity.title, 'Fresh Movie');
    });
  });
}
