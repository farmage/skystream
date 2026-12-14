import 'package:flutter_test/flutter_test.dart';
import 'package:skystream/core/discovery/domain/domain.dart';
import 'package:skystream/core/domain/entity/multimedia_item.dart';

void main() {
  group('Discovery enums', () {
    test('SearchIntent supports all seven canonical intents and rejects unknown values', () {
      expect(SearchIntent.values.length, 7);
      for (final intent in SearchIntent.values) {
        expect(SearchIntent.parse(intent.wireValue), intent);
        expect(SearchIntent.tryParse(intent.wireValue.toUpperCase()), intent);
      }

      // Unknown intent must never silently fall back to recommendation.
      expect(SearchIntent.tryParse('magic_intent'), isNull);
      expect(SearchIntent.tryParse(''), isNull);
      expect(SearchIntent.tryParse(null), isNull);
      expect(() => SearchIntent.parse('unknown_intent'), throwsFormatException);
    });

    test('MediaTarget, PersonRole, FilterCombination, EntityResolutionStatus, SessionOperation parse strictly', () {
      for (final v in MediaTarget.values) {
        expect(MediaTarget.parse(v.wireValue), v);
      }
      for (final v in PersonRole.values) {
        expect(PersonRole.parse(v.wireValue), v);
      }
      for (final v in FilterCombination.values) {
        expect(FilterCombination.parse(v.wireValue), v);
      }
      for (final v in EntityResolutionStatus.values) {
        expect(EntityResolutionStatus.parse(v.wireValue), v);
      }
      for (final v in SessionOperation.values) {
        expect(SessionOperation.parse(v.wireValue), v);
      }

      expect(() => MediaTarget.parse('podcast'), throwsFormatException);
      expect(() => PersonRole.parse('producer'), throwsFormatException);
      expect(() => FilterCombination.parse('xor'), throwsFormatException);
      expect(
        () => EntityResolutionStatus.parse('maybe'),
        throwsFormatException,
      );
      expect(() => SessionOperation.parse('merge'), throwsFormatException);
    });
  });

  group('DiscoveryLocale', () {
    test('round-trips JSON and separates ui, query, metadata, original language, and region', () {
      const locale = DiscoveryLocale(
        uiLocale: 'en-US',
        queryLanguage: 'es',
        metadataLanguage: 'es-ES',
        originalLanguage: 'ko',
        region: 'ES',
      );

      final json = locale.toJson();
      expect(json, {
        'ui_locale': 'en-US',
        'query_language': 'es',
        'metadata_language': 'es-ES',
        'original_language': 'ko',
        'region': 'ES',
      });
      expect(DiscoveryLocale.fromJson(json), locale);
    });

    test('normalizes blank optional fields to null and rejects missing required fields', () {
      final parsed = DiscoveryLocale.fromJson(const {
        'ui_locale': ' es-ES ',
        'query_language': 'ru',
        'metadata_language': 'es-ES',
        'original_language': '   ',
        'region': null,
      });

      expect(parsed.uiLocale, 'es-ES');
      expect(parsed.queryLanguage, 'ru');
      expect(parsed.originalLanguage, isNull);
      expect(parsed.region, isNull);

      expect(
        () => DiscoveryLocale.fromJson(const {
          'ui_locale': '',
          'query_language': 'en',
          'metadata_language': 'en-US',
        }),
        throwsFormatException,
      );
    });
  });

  group('MediaSearchPlan serialization and validation', () {
    test('round-trips full structured plan JSON', () {
      final raw = <String, dynamic>{
        'schema_version': 1,
        'intent': 'filter_search',
        'target': 'movie',
        'session_operation': 'new',
        'entity': {
          'title': null,
          'person_name': 'Christopher Nolan',
          'person_role': 'director',
          'franchise_name': null,
          'collection_query': null,
        },
        'filters': {
          'genre_concepts': ['science_fiction', 'thriller'],
          'genre_mode': 'all',
          'year_from': 2010,
          'year_to': 2024,
          'minimum_rating': 7.5,
          'minimum_vote_count': 250,
          'original_language': 'en',
          'region': 'US',
          'sort_preference': 'vote_average.desc',
        },
        'recommendation': {
          'seed_entities': [
            {
              'title': 'Interstellar',
              'original_title': 'Interstellar',
              'year': 2014,
              'target': 'movie',
            },
          ],
          'mood_concepts': ['cerebral'],
          'keyword_concepts': ['space_travel'],
        },
        'excluded_ids': [
          {'content_type': 'movie', 'tmdb_id': 157336},
          {'content_type': 'series', 'tmdb_id': 27205},
        ],
        'needs_clarification': false,
        'clarification_reason': null,
      };

      final plan = MediaSearchPlan.fromJson(raw);
      expect(plan.schemaVersion, 1);
      expect(plan.intent, SearchIntent.filterSearch);
      expect(plan.target, MediaTarget.movie);
      expect(plan.entity.personName, 'Christopher Nolan');
      expect(plan.entity.personRole, PersonRole.director);
      expect(plan.filters.genreConcepts, ['science_fiction', 'thriller']);
      expect(plan.filters.genreMode, FilterCombination.all);
      expect(plan.recommendation.seedEntities.single.year, 2014);
      expect(plan.validate().isValid, isTrue);
      expect(plan.blocksExecution, isFalse);

      final reserialized = plan.toJson();
      expect(MediaSearchPlan.fromJson(reserialized), plan);
    });

    test('requires schema_version and rejects unknown intent or invalid schema version', () {
      expect(
        () => MediaSearchPlan.fromJson(const {
          'intent': 'title_search',
          'target': 'movie',
        }),
        throwsFormatException,
      );

      expect(
        () => MediaSearchPlan.fromJson(const {
          'schema_version': 1,
          'intent': 'invented_intent',
          'target': 'movie',
        }),
        throwsFormatException,
      );

      const futureVersion = MediaSearchPlan(
        schemaVersion: 2,
        intent: SearchIntent.titleSearch,
        target: MediaTarget.movie,
        entity: PlanEntity(title: 'Dune'),
      );
      final validation = futureVersion.validate();
      expect(validation.isValid, isFalse);
      expect(validation.errors.single, contains('schema_version'));
    });

    test('validates year range, rating bounds, vote count, concept caps, and clarification gate', () {
      final invalid = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.both,
        filters: PlanFilters(
          genreConcepts: List.generate(9, (i) => 'g$i'),
          yearFrom: 2025,
          yearTo: 2020,
          minimumRating: 10.5,
          minimumVoteCount: -5,
        ),
        recommendation: PlanRecommendation(
          seedEntities: List.generate(
            6,
            (i) => SeedEntity(title: 'Seed $i', target: MediaTarget.movie),
          ),
          moodConcepts: List.generate(9, (i) => 'm$i'),
          keywordConcepts: List.generate(11, (i) => 'k$i'),
        ),
        needsClarification: true,
        clarificationReason: 'Multiple franchises match query',
      );

      final result = invalid.validate();
      expect(result.isValid, isFalse);
      expect(result.errors.length, 7);

      // MediaIdentity runtime validation prevents non-positive IDs and unknown types
      expect(
        () => MediaIdentity.create(
          contentType: MultimediaContentType.movie,
          tmdbId: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => MediaIdentity.fromJson(const {
          'content_type': 'podcast',
          'tmdb_id': 42,
        }),
        throwsFormatException,
      );
      const movie603 = MediaIdentity(
        contentType: MultimediaContentType.movie,
        tmdbId: 603,
      );
      const series603 = MediaIdentity(
        contentType: MultimediaContentType.series,
        tmdbId: 603,
      );
      expect(movie603, isNot(equals(series603)));
      expect(MediaIdentity.fromJson(movie603.toJson()), movie603);
      expect(MediaIdentity.fromJson(series603.toJson()), series603);
      expect(invalid.blocksExecution, isTrue);
    });

    test('enforces semantic intent invariants (C1-06) and session-level follow_up check', () {
      const missingTitle = MediaSearchPlan(
        intent: SearchIntent.titleSearch,
        target: MediaTarget.movie,
      );
      expect(missingTitle.validate().isValid, isFalse);

      const missingPerson = MediaSearchPlan(
        intent: SearchIntent.personSearch,
        target: MediaTarget.movie,
      );
      expect(missingPerson.validate().isValid, isFalse);

      const missingFranchise = MediaSearchPlan(
        intent: SearchIntent.franchiseSearch,
        target: MediaTarget.movie,
      );
      expect(missingFranchise.validate().isValid, isFalse);

      const missingCollection = MediaSearchPlan(
        intent: SearchIntent.collectionSearch,
        target: MediaTarget.both,
      );
      expect(missingCollection.validate().isValid, isFalse);

      const emptyFilter = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
      );
      expect(emptyFilter.validate().isValid, isFalse);

      const yearOnlyFilter = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
        filters: PlanFilters(yearFrom: 2024),
      );
      expect(yearOnlyFilter.validate().isValid, isTrue);

      const emptyRec = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.movie,
      );
      expect(emptyRec.validate().isValid, isFalse);

      const standaloneFollowUp = MediaSearchPlan(
        intent: SearchIntent.followUp,
        target: MediaTarget.movie,
      );
      expect(
        standaloneFollowUp
            .validateAgainstSession(hasActiveSession: false)
            .isValid,
        isFalse,
      );
      expect(
        standaloneFollowUp
            .validateAgainstSession(hasActiveSession: true)
            .isValid,
        isTrue,
      );
    });
  });

  group('Three-state PATCH semantics', () {
    const basePlan = MediaSearchPlan(
      intent: SearchIntent.filterSearch,
      target: MediaTarget.movie,
      entity: PlanEntity(personName: 'Tom Hardy', personRole: PersonRole.actor),
      filters: PlanFilters(
        genreConcepts: ['science_fiction', 'action'],
        genreMode: FilterCombination.all,
        yearFrom: 2015,
        yearTo: 2024,
        minimumRating: 7.0,
        minimumVoteCount: 100,
        originalLanguage: 'en',
      ),
      recommendation: PlanRecommendation(
        seedEntities: [
          SeedEntity(
            title: 'Mad Max: Fury Road',
            year: 2015,
            target: MediaTarget.movie,
          ),
        ],
        moodConcepts: ['intense'],
        keywordConcepts: ['dystopia'],
      ),
      excludedIds: [
        MediaIdentity(contentType: MultimediaContentType.movie, tmdbId: 76341),
      ],
    );

    test('absent fields keep existing values, explicit null clears nullable fields', () {
      final patch = MediaSearchPlanPatch.fromJson(const {
        'session_operation': 'patch',
        'target': 'tv',
        'entity': {'person_name': null},
        'filters': {'year_from': null, 'minimum_rating': 8.0},
      });

      final updated = basePlan.applyPatch(patch);
      expect(updated.target, MediaTarget.tv);
      expect(updated.entity.personName, isNull);
      expect(updated.filters.yearFrom, isNull);
      expect(updated.filters.minimumRating, 8.0);

      // Omitted fields preserved verbatim
      expect(updated.intent, SearchIntent.filterSearch);
      expect(updated.entity.personRole, PersonRole.actor);
      expect(updated.filters.genreConcepts, ['science_fiction', 'action']);
      expect(updated.filters.yearTo, 2024);
      expect(updated.filters.minimumVoteCount, 100);
      expect(updated.filters.originalLanguage, 'en');
      expect(updated.recommendation.seedEntities.length, 1);
      expect(updated.recommendation.moodConcepts, ['intense']);
      expect(updated.excludedIds, const [
        MediaIdentity(contentType: MultimediaContentType.movie, tmdbId: 76341),
      ]);
    });

    test('arrays: absent preserves, empty [] clears, non-empty replaces without merging', () {
      final replaceAndClearPatch = MediaSearchPlanPatch.fromJson(const {
        'filters': {
          'genre_concepts': ['comedy'],
          'genre_mode': 'any',
        },
        'recommendation': {'mood_concepts': <String>[]},
      });

      final updated = basePlan.applyPatch(replaceAndClearPatch);
      expect(updated.filters.genreConcepts, ['comedy']);
      expect(updated.filters.genreMode, FilterCombination.any);
      expect(updated.recommendation.moodConcepts, isEmpty);
      expect(updated.recommendation.keywordConcepts, ['dystopia']);
      expect(updated.recommendation.seedEntities.length, 1);
    });

    test('rejects contradictory lifecycle operations and explicit null in PATCH (C1-02, C1-09)', () {
      for (final forbidden in const ['new', 'replace', 'reset', null]) {
        expect(
          () => MediaSearchPlanPatch.fromJson({
            'session_operation': forbidden,
            'filters': const {'minimum_rating': 8.0},
          }),
          throwsFormatException,
        );
      }

      for (final forbiddenOp in const <SessionOperation?>[
        SessionOperation.newSession,
        SessionOperation.replace,
        SessionOperation.reset,
        null,
      ]) {
        final badPatch = MediaSearchPlanPatch(
          sessionOperation: PatchValue.value(forbiddenOp),
        );
        expect(badPatch.validate().isValid, isFalse);
        expect(() => basePlan.applyPatch(badPatch), throwsArgumentError);
      }
    });

    test('validates resulting plan atomically after PATCH (C1-07)', () {
      const recPlan = MediaSearchPlan(
        intent: SearchIntent.recommendation,
        target: MediaTarget.movie,
        recommendation: PlanRecommendation(moodConcepts: ['adventurous']),
      );
      final invalidTransitionPatch = MediaSearchPlanPatch.fromJson(const {
        'session_operation': 'patch',
        'intent': 'person_search',
        'recommendation': {'mood_concepts': <String>[]},
      });
      expect(
        () => recPlan.applyPatch(invalidTransitionPatch),
        throwsArgumentError,
      );
    });
  });

  group('DiscoverySessionState lifecycle', () {
    const ruLocale = DiscoveryLocale(
      uiLocale: 'en-US',
      queryLanguage: 'ru',
      metadataLanguage: 'ru-RU',
    );
    const esLocale = DiscoveryLocale(
      uiLocale: 'en-US',
      queryLanguage: 'es',
      metadataLanguage: 'es-ES',
    );
    const id101 = MediaIdentity(
      contentType: MultimediaContentType.movie,
      tmdbId: 101,
    );
    const id102 = MediaIdentity(
      contentType: MultimediaContentType.series,
      tmdbId: 102,
    );
    const id501 = MediaIdentity(
      contentType: MultimediaContentType.movie,
      tmdbId: 501,
    );
    const initialPlan = MediaSearchPlan(
      intent: SearchIntent.recommendation,
      target: MediaTarget.movie,
      filters: PlanFilters(genreConcepts: ['science_fiction'], yearFrom: 2020),
      excludedIds: [id501],
    );

    test('handles NEW, PATCH, REPLACE, RESET, plan-vs-session exclusions (C1-03), and locale isolation (C1-04)', () {
      var session = DiscoverySessionState.empty.startNew(
        initialPlan,
        locale: ruLocale,
      );
      expect(session.hasActiveSession, isTrue);
      expect(session.turnCount, 1);
      expect(session.locale, ruLocale);
      expect(session.validate().isValid, isTrue);

      session = session
          .recordShownResults(const [id101, id102, id101])
          .recordSelectedResult(id102)
          .excludeResults(const [id101]);
      expect(session.previousResultIds, const [id101, id102]);
      expect(session.selectedResultIds, const [id102]);
      expect(session.excludedResultIds, const [id101]);
      expect(session.effectiveExcludedIds, {id101, id501});

      final clearPlanExclusionsPatch = MediaSearchPlanPatch.fromJson(const {
        'session_operation': 'patch',
        'target': 'tv',
        'filters': {'minimum_rating': 7.5},
        'excluded_ids': <Object>[],
      });
      session = session.applyPatch(clearPlanExclusionsPatch);
      expect(session.turnCount, 2);
      expect(session.activePlan!.target, MediaTarget.tv);
      expect(session.activePlan!.filters.genreConcepts, ['science_fiction']);
      expect(session.activePlan!.filters.minimumRating, 7.5);
      expect(session.activePlan!.excludedIds, isEmpty);
      expect(session.excludedResultIds, const [id101]);
      expect(session.effectiveExcludedIds, {id101});

      const replacementPlan = MediaSearchPlan(
        intent: SearchIntent.franchiseSearch,
        target: MediaTarget.movie,
        sessionOperation: SessionOperation.replace,
        entity: PlanEntity(franchiseName: 'Die Hard'),
      );
      session = session.applyPlan(replacementPlan);
      expect(session.turnCount, 3);
      expect(session.activePlan!.intent, SearchIntent.franchiseSearch);
      expect(session.activePlan!.filters.genreConcepts, isEmpty);
      expect(session.excludedResultIds, const [id101]);
      expect(session.locale, ruLocale);

      // JSON round-trip of full session state
      expect(DiscoverySessionState.fromJson(session.toJson()), session);
      expect(session.validate().isValid, isTrue);

      // NEW requires explicit locale and never inherits previous session locale (C1-04)
      expect(() => session.applyPlan(initialPlan), throwsArgumentError);
      session = session.startNew(initialPlan, locale: esLocale);
      expect(session.turnCount, 1);
      expect(session.locale, esLocale);
      expect(session.previousResultIds, isEmpty);
      expect(session.selectedResultIds, isEmpty);
      expect(session.excludedResultIds, isEmpty);

      // RESET clears everything
      session = session.reset();
      expect(session, DiscoverySessionState.empty);
      expect(session.hasActiveSession, isFalse);
      expect(session.validate().isValid, isTrue);
    });

    test('applyPlan rejects SessionOperation.patch (C1-01) and applyPatch rejects empty session', () {
      const patchPlan = MediaSearchPlan(
        intent: SearchIntent.filterSearch,
        target: MediaTarget.movie,
        sessionOperation: SessionOperation.patch,
        filters: PlanFilters(minimumRating: 8.0),
      );

      final active = DiscoverySessionState.empty.startNew(
        initialPlan,
        locale: ruLocale,
      );

      expect(() => active.applyPlan(patchPlan), throwsStateError);
      expect(
        () => DiscoverySessionState.empty.applyPlan(patchPlan),
        throwsStateError,
      );
      expect(
        () => DiscoverySessionState.empty.applyPatch(
          const MediaSearchPlanPatch(),
        ),
        throwsStateError,
      );
    });

    test('DiscoverySessionState.validate catches negative turnCount, invalid/duplicate IDs, and plan mismatches (C1-05)', () {
      const badTurn = DiscoverySessionState(turnCount: -1);
      expect(badTurn.validate().isValid, isFalse);

      const nonZeroWithoutPlan = DiscoverySessionState(turnCount: 2);
      expect(nonZeroWithoutPlan.validate().isValid, isFalse);

      const zeroWithPlan = DiscoverySessionState(
        activePlan: initialPlan,
        locale: ruLocale,
        turnCount: 0,
      );
      expect(zeroWithPlan.validate().isValid, isFalse);

      final dupIds = DiscoverySessionState.fromJson(const {
        'active_plan': null,
        'locale': null,
        'previous_result_ids': [
          {'content_type': 'movie', 'tmdb_id': 5},
          {'content_type': 'movie', 'tmdb_id': 5},
        ],
        'selected_result_ids': <Object>[],
        'excluded_result_ids': [
          {'content_type': 'series', 'tmdb_id': 42},
          {'content_type': 'series', 'tmdb_id': 42},
        ],
        'turn_count': 0,
      });
      final validation = dupIds.validate();
      expect(validation.isValid, isFalse);
      expect(validation.errors.length, 2);

      const activeWithoutLocale = DiscoverySessionState(
        activePlan: initialPlan,
        turnCount: 1,
      );
      expect(activeWithoutLocale.validate().isValid, isFalse);
    });

    test('enforces atomic validation on startNew/replacePlan (C1-07) and rejects REPLACE without active session (C1-08)', () {
      const invalidPlan = MediaSearchPlan(
        intent: SearchIntent.personSearch,
        target: MediaTarget.movie,
      );
      expect(
        () =>
            DiscoverySessionState.empty.startNew(invalidPlan, locale: ruLocale),
        throwsArgumentError,
      );

      const standaloneFollowUp = MediaSearchPlan(
        intent: SearchIntent.followUp,
        target: MediaTarget.movie,
      );
      expect(
        () => DiscoverySessionState.empty.startNew(
          standaloneFollowUp,
          locale: ruLocale,
        ),
        throwsArgumentError,
      );

      const replacePlan = MediaSearchPlan(
        intent: SearchIntent.franchiseSearch,
        target: MediaTarget.movie,
        sessionOperation: SessionOperation.replace,
        entity: PlanEntity(franchiseName: 'Die Hard'),
      );
      expect(
        () => DiscoverySessionState.empty.replacePlan(
          replacePlan,
          locale: ruLocale,
        ),
        throwsStateError,
      );
      expect(
        () => DiscoverySessionState.empty.applyPlan(
          replacePlan,
          locale: ruLocale,
        ),
        throwsStateError,
      );

      final active = DiscoverySessionState.empty.startNew(
        initialPlan,
        locale: ruLocale,
      );
      expect(() => active.replacePlan(invalidPlan), throwsArgumentError);

      expect(
        () =>
            DiscoverySessionState.empty.startNew(replacePlan, locale: ruLocale),
        throwsArgumentError,
      );
      expect(() => active.replacePlan(initialPlan), throwsArgumentError);
    });
  });
}
