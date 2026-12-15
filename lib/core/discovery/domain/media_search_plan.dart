import 'package:flutter/foundation.dart';

import 'discovery_enums.dart';
import 'media_identity.dart';

/// Three-state wrapper used for PATCH operations on nullable and list fields.
///
/// - [PatchValue.absent]: key omitted in JSON — keep the current value.
/// - [PatchValue.value]: key present — set to [value] (or clear when `null`).
@immutable
class PatchValue<T> {
  final bool isPresent;
  final T? value;

  const PatchValue.absent() : isPresent = false, value = null;

  const PatchValue.value(this.value) : isPresent = true;

  /// Resolves this patch against [current].
  T? applyTo(T? current) => isPresent ? value : current;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PatchValue<T> &&
        other.isPresent == isPresent &&
        other.value == value;
  }

  @override
  int get hashCode => Object.hash(isPresent, value);

  @override
  String toString() =>
      isPresent ? 'PatchValue.value($value)' : 'PatchValue.absent()';
}

/// Reference title used as an anchor for similarity/recommendation lookup.
///
/// Resolved by TMDB executors to a verified TMDB ID before fetching
/// `/recommendations` or `/similar`.
@immutable
class SeedEntity {
  final String title;
  final String? originalTitle;
  final int? year;
  final MediaTarget target;

  const SeedEntity({
    required this.title,
    this.originalTitle,
    this.year,
    this.target = MediaTarget.both,
  });

  factory SeedEntity.fromJson(Map<String, dynamic> json) {
    final rawTitle = json['title'];
    if (rawTitle is! String || rawTitle.trim().isEmpty) {
      throw const FormatException('SeedEntity requires non-empty "title"');
    }
    return SeedEntity(
      title: rawTitle.trim(),
      originalTitle: _parseOptionalString(json['original_title']),
      year: _parseOptionalInt(json['year'], field: 'year'),
      target: json['target'] == null
          ? MediaTarget.both
          : MediaTarget.parse(json['target']),
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'original_title': originalTitle,
    'year': year,
    'target': target.wireValue,
  };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SeedEntity &&
        other.title == title &&
        other.originalTitle == originalTitle &&
        other.year == year &&
        other.target == target;
  }

  @override
  int get hashCode => Object.hash(title, originalTitle, year, target);
}

/// Named entity targets extracted from the user's query.
@immutable
class PlanEntity {
  final String? title;
  final String? personName;
  final PersonRole personRole;
  final String? franchiseName;
  final String? collectionQuery;

  const PlanEntity({
    this.title,
    this.personName,
    this.personRole = PersonRole.any,
    this.franchiseName,
    this.collectionQuery,
  });

  static const PlanEntity empty = PlanEntity();

  factory PlanEntity.fromJson(Map<String, dynamic> json) {
    return PlanEntity(
      title: _parseOptionalString(json['title']),
      personName: _parseOptionalString(json['person_name']),
      personRole: json['person_role'] == null
          ? PersonRole.any
          : PersonRole.parse(json['person_role']),
      franchiseName: _parseOptionalString(json['franchise_name']),
      collectionQuery: _parseOptionalString(json['collection_query']),
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'person_name': personName,
    'person_role': personRole.wireValue,
    'franchise_name': franchiseName,
    'collection_query': collectionQuery,
  };

  PlanEntity applyPatch(PlanEntityPatch patch) {
    return PlanEntity(
      title: patch.title.applyTo(title),
      personName: patch.personName.applyTo(personName),
      personRole: patch.personRole.isPresent
          ? (patch.personRole.value ?? PersonRole.any)
          : personRole,
      franchiseName: patch.franchiseName.applyTo(franchiseName),
      collectionQuery: patch.collectionQuery.applyTo(collectionQuery),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlanEntity &&
        other.title == title &&
        other.personName == personName &&
        other.personRole == personRole &&
        other.franchiseName == franchiseName &&
        other.collectionQuery == collectionQuery;
  }

  @override
  int get hashCode => Object.hash(
    title,
    personName,
    personRole,
    franchiseName,
    collectionQuery,
  );
}

/// Three-state PATCH for [PlanEntity].
@immutable
class PlanEntityPatch {
  final PatchValue<String> title;
  final PatchValue<String> personName;
  final PatchValue<PersonRole> personRole;
  final PatchValue<String> franchiseName;
  final PatchValue<String> collectionQuery;

  const PlanEntityPatch({
    this.title = const PatchValue.absent(),
    this.personName = const PatchValue.absent(),
    this.personRole = const PatchValue.absent(),
    this.franchiseName = const PatchValue.absent(),
    this.collectionQuery = const PatchValue.absent(),
  });

  factory PlanEntityPatch.fromJson(Map<String, dynamic> json) {
    return PlanEntityPatch(
      title: json.containsKey('title')
          ? PatchValue.value(_parseOptionalString(json['title']))
          : const PatchValue.absent(),
      personName: json.containsKey('person_name')
          ? PatchValue.value(_parseOptionalString(json['person_name']))
          : const PatchValue.absent(),
      personRole: json.containsKey('person_role')
          ? PatchValue.value(
              json['person_role'] == null
                  ? PersonRole.any
                  : PersonRole.parse(json['person_role']),
            )
          : const PatchValue.absent(),
      franchiseName: json.containsKey('franchise_name')
          ? PatchValue.value(_parseOptionalString(json['franchise_name']))
          : const PatchValue.absent(),
      collectionQuery: json.containsKey('collection_query')
          ? PatchValue.value(_parseOptionalString(json['collection_query']))
          : const PatchValue.absent(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (title.isPresent) 'title': title.value,
    if (personName.isPresent) 'person_name': personName.value,
    if (personRole.isPresent) 'person_role': personRole.value?.wireValue,
    if (franchiseName.isPresent) 'franchise_name': franchiseName.value,
    if (collectionQuery.isPresent) 'collection_query': collectionQuery.value,
  };
}

/// Language-independent catalog filter constraints.
@immutable
class PlanFilters {
  final List<String> genreConcepts;
  final FilterCombination genreMode;
  final int? yearFrom;
  final int? yearTo;
  final double? minimumRating;
  final int? minimumVoteCount;
  final String? originalLanguage;
  final String? region;
  final String? sortPreference;

  const PlanFilters({
    this.genreConcepts = const [],
    this.genreMode = FilterCombination.all,
    this.yearFrom,
    this.yearTo,
    this.minimumRating,
    this.minimumVoteCount,
    this.originalLanguage,
    this.region,
    this.sortPreference,
  });

  static const PlanFilters empty = PlanFilters();

  factory PlanFilters.fromJson(Map<String, dynamic> json) {
    return PlanFilters(
      genreConcepts: _parseStringList(
        json['genre_concepts'],
        field: 'genre_concepts',
      ),
      genreMode: json['genre_mode'] == null
          ? FilterCombination.all
          : FilterCombination.parse(json['genre_mode']),
      yearFrom: _parseOptionalInt(json['year_from'], field: 'year_from'),
      yearTo: _parseOptionalInt(json['year_to'], field: 'year_to'),
      minimumRating: _parseOptionalDouble(
        json['minimum_rating'],
        field: 'minimum_rating',
      ),
      minimumVoteCount: _parseOptionalInt(
        json['minimum_vote_count'],
        field: 'minimum_vote_count',
      ),
      originalLanguage: _parseOptionalString(json['original_language']),
      region: _parseOptionalString(json['region']),
      sortPreference: _parseOptionalString(json['sort_preference']),
    );
  }

  Map<String, dynamic> toJson() => {
    'genre_concepts': genreConcepts,
    'genre_mode': genreMode.wireValue,
    'year_from': yearFrom,
    'year_to': yearTo,
    'minimum_rating': minimumRating,
    'minimum_vote_count': minimumVoteCount,
    'original_language': originalLanguage,
    'region': region,
    'sort_preference': sortPreference,
  };

  /// Applies [patch] using 3-state semantics (arrays replace or clear when
  /// present, and are preserved untouched when absent).
  PlanFilters applyPatch(PlanFiltersPatch patch) {
    return PlanFilters(
      genreConcepts: patch.genreConcepts.isPresent
          ? List.unmodifiable(patch.genreConcepts.value ?? const <String>[])
          : genreConcepts,
      genreMode: patch.genreMode.isPresent
          ? (patch.genreMode.value ?? FilterCombination.all)
          : genreMode,
      yearFrom: patch.yearFrom.applyTo(yearFrom),
      yearTo: patch.yearTo.applyTo(yearTo),
      minimumRating: patch.minimumRating.applyTo(minimumRating),
      minimumVoteCount: patch.minimumVoteCount.applyTo(minimumVoteCount),
      originalLanguage: patch.originalLanguage.applyTo(originalLanguage),
      region: patch.region.applyTo(region),
      sortPreference: patch.sortPreference.applyTo(sortPreference),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlanFilters &&
        listEquals(other.genreConcepts, genreConcepts) &&
        other.genreMode == genreMode &&
        other.yearFrom == yearFrom &&
        other.yearTo == yearTo &&
        other.minimumRating == minimumRating &&
        other.minimumVoteCount == minimumVoteCount &&
        other.originalLanguage == originalLanguage &&
        other.region == region &&
        other.sortPreference == sortPreference;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(genreConcepts),
    genreMode,
    yearFrom,
    yearTo,
    minimumRating,
    minimumVoteCount,
    originalLanguage,
    region,
    sortPreference,
  );
}

/// Three-state PATCH for [PlanFilters].
@immutable
class PlanFiltersPatch {
  final PatchValue<List<String>> genreConcepts;
  final PatchValue<FilterCombination> genreMode;
  final PatchValue<int> yearFrom;
  final PatchValue<int> yearTo;
  final PatchValue<double> minimumRating;
  final PatchValue<int> minimumVoteCount;
  final PatchValue<String> originalLanguage;
  final PatchValue<String> region;
  final PatchValue<String> sortPreference;

  const PlanFiltersPatch({
    this.genreConcepts = const PatchValue.absent(),
    this.genreMode = const PatchValue.absent(),
    this.yearFrom = const PatchValue.absent(),
    this.yearTo = const PatchValue.absent(),
    this.minimumRating = const PatchValue.absent(),
    this.minimumVoteCount = const PatchValue.absent(),
    this.originalLanguage = const PatchValue.absent(),
    this.region = const PatchValue.absent(),
    this.sortPreference = const PatchValue.absent(),
  });

  factory PlanFiltersPatch.fromJson(Map<String, dynamic> json) {
    return PlanFiltersPatch(
      genreConcepts: json.containsKey('genre_concepts')
          ? PatchValue.value(
              json['genre_concepts'] == null
                  ? const <String>[]
                  : _parseStringList(
                      json['genre_concepts'],
                      field: 'genre_concepts',
                    ),
            )
          : const PatchValue.absent(),
      genreMode: json.containsKey('genre_mode')
          ? PatchValue.value(
              json['genre_mode'] == null
                  ? FilterCombination.all
                  : FilterCombination.parse(json['genre_mode']),
            )
          : const PatchValue.absent(),
      yearFrom: json.containsKey('year_from')
          ? PatchValue.value(
              _parseOptionalInt(json['year_from'], field: 'year_from'),
            )
          : const PatchValue.absent(),
      yearTo: json.containsKey('year_to')
          ? PatchValue.value(
              _parseOptionalInt(json['year_to'], field: 'year_to'),
            )
          : const PatchValue.absent(),
      minimumRating: json.containsKey('minimum_rating')
          ? PatchValue.value(
              _parseOptionalDouble(
                json['minimum_rating'],
                field: 'minimum_rating',
              ),
            )
          : const PatchValue.absent(),
      minimumVoteCount: json.containsKey('minimum_vote_count')
          ? PatchValue.value(
              _parseOptionalInt(
                json['minimum_vote_count'],
                field: 'minimum_vote_count',
              ),
            )
          : const PatchValue.absent(),
      originalLanguage: json.containsKey('original_language')
          ? PatchValue.value(_parseOptionalString(json['original_language']))
          : const PatchValue.absent(),
      region: json.containsKey('region')
          ? PatchValue.value(_parseOptionalString(json['region']))
          : const PatchValue.absent(),
      sortPreference: json.containsKey('sort_preference')
          ? PatchValue.value(_parseOptionalString(json['sort_preference']))
          : const PatchValue.absent(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (genreConcepts.isPresent) 'genre_concepts': genreConcepts.value,
    if (genreMode.isPresent) 'genre_mode': genreMode.value?.wireValue,
    if (yearFrom.isPresent) 'year_from': yearFrom.value,
    if (yearTo.isPresent) 'year_to': yearTo.value,
    if (minimumRating.isPresent) 'minimum_rating': minimumRating.value,
    if (minimumVoteCount.isPresent)
      'minimum_vote_count': minimumVoteCount.value,
    if (originalLanguage.isPresent) 'original_language': originalLanguage.value,
    if (region.isPresent) 'region': region.value,
    if (sortPreference.isPresent) 'sort_preference': sortPreference.value,
  };
}

/// Semantic preference cues used by recommendation executors.
@immutable
class PlanRecommendation {
  final List<SeedEntity> seedEntities;
  final List<String> moodConcepts;
  final List<String> keywordConcepts;

  const PlanRecommendation({
    this.seedEntities = const [],
    this.moodConcepts = const [],
    this.keywordConcepts = const [],
  });

  static const PlanRecommendation empty = PlanRecommendation();

  factory PlanRecommendation.fromJson(Map<String, dynamic> json) {
    final rawSeeds = json['seed_entities'];
    final seeds = <SeedEntity>[];
    if (rawSeeds != null) {
      if (rawSeeds is! List) {
        throw const FormatException('"seed_entities" must be a JSON array');
      }
      for (final entry in rawSeeds) {
        if (entry is! Map) {
          throw const FormatException('Each seed entity must be a JSON object');
        }
        seeds.add(SeedEntity.fromJson(Map<String, dynamic>.from(entry)));
      }
    }
    return PlanRecommendation(
      seedEntities: List.unmodifiable(seeds),
      moodConcepts: _parseStringList(
        json['mood_concepts'],
        field: 'mood_concepts',
      ),
      keywordConcepts: _parseStringList(
        json['keyword_concepts'],
        field: 'keyword_concepts',
      ),
    );
  }

  Map<String, dynamic> toJson() => {
    'seed_entities': seedEntities.map((s) => s.toJson()).toList(),
    'mood_concepts': moodConcepts,
    'keyword_concepts': keywordConcepts,
  };

  PlanRecommendation applyPatch(PlanRecommendationPatch patch) {
    return PlanRecommendation(
      seedEntities: patch.seedEntities.isPresent
          ? List.unmodifiable(patch.seedEntities.value ?? const <SeedEntity>[])
          : seedEntities,
      moodConcepts: patch.moodConcepts.isPresent
          ? List.unmodifiable(patch.moodConcepts.value ?? const <String>[])
          : moodConcepts,
      keywordConcepts: patch.keywordConcepts.isPresent
          ? List.unmodifiable(patch.keywordConcepts.value ?? const <String>[])
          : keywordConcepts,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is PlanRecommendation &&
        listEquals(other.seedEntities, seedEntities) &&
        listEquals(other.moodConcepts, moodConcepts) &&
        listEquals(other.keywordConcepts, keywordConcepts);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(seedEntities),
    Object.hashAll(moodConcepts),
    Object.hashAll(keywordConcepts),
  );
}

/// Three-state PATCH for [PlanRecommendation].
@immutable
class PlanRecommendationPatch {
  final PatchValue<List<SeedEntity>> seedEntities;
  final PatchValue<List<String>> moodConcepts;
  final PatchValue<List<String>> keywordConcepts;

  const PlanRecommendationPatch({
    this.seedEntities = const PatchValue.absent(),
    this.moodConcepts = const PatchValue.absent(),
    this.keywordConcepts = const PatchValue.absent(),
  });

  factory PlanRecommendationPatch.fromJson(Map<String, dynamic> json) {
    PatchValue<List<SeedEntity>> seedsPatch = const PatchValue.absent();
    if (json.containsKey('seed_entities')) {
      final raw = json['seed_entities'];
      if (raw == null) {
        seedsPatch = const PatchValue.value(<SeedEntity>[]);
      } else {
        if (raw is! List) {
          throw const FormatException('"seed_entities" must be a JSON array');
        }
        seedsPatch = PatchValue.value(
          List.unmodifiable([
            for (final entry in raw)
              if (entry is Map)
                SeedEntity.fromJson(Map<String, dynamic>.from(entry))
              else
                throw const FormatException(
                  'Each seed entity must be a JSON object',
                ),
          ]),
        );
      }
    }

    return PlanRecommendationPatch(
      seedEntities: seedsPatch,
      moodConcepts: json.containsKey('mood_concepts')
          ? PatchValue.value(
              json['mood_concepts'] == null
                  ? const <String>[]
                  : _parseStringList(
                      json['mood_concepts'],
                      field: 'mood_concepts',
                    ),
            )
          : const PatchValue.absent(),
      keywordConcepts: json.containsKey('keyword_concepts')
          ? PatchValue.value(
              json['keyword_concepts'] == null
                  ? const <String>[]
                  : _parseStringList(
                      json['keyword_concepts'],
                      field: 'keyword_concepts',
                    ),
            )
          : const PatchValue.absent(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (seedEntities.isPresent)
      'seed_entities': seedEntities.value?.map((s) => s.toJson()).toList(),
    if (moodConcepts.isPresent) 'mood_concepts': moodConcepts.value,
    if (keywordConcepts.isPresent) 'keyword_concepts': keywordConcepts.value,
  };
}

/// Validation outcome produced by [MediaSearchPlan.validate].
@immutable
class SearchPlanValidationResult {
  final List<String> errors;

  const SearchPlanValidationResult(this.errors);

  bool get isValid => errors.isEmpty;
}

/// Central language-independent contract produced by semantic interpretation
/// and consumed by domain search executors.
///
/// Gemini produces only structured intent, entities, filters, and semantic
/// preferences — never TMDB IDs or invented final recommendation cards.
@immutable
class MediaSearchPlan {
  static const int currentSchemaVersion = 1;
  static const int maxGenreConcepts = 8;
  static const int maxKeywordConcepts = 10;
  static const int maxMoodConcepts = 8;
  static const int maxSeedEntities = 5;

  final int schemaVersion;
  final SearchIntent intent;
  final MediaTarget target;
  final SessionOperation sessionOperation;
  final PlanEntity entity;
  final PlanFilters filters;
  final PlanRecommendation recommendation;
  final List<MediaIdentity> excludedIds;
  final bool needsClarification;
  final String? clarificationReason;

  const MediaSearchPlan({
    this.schemaVersion = currentSchemaVersion,
    required this.intent,
    required this.target,
    this.sessionOperation = SessionOperation.newSession,
    this.entity = PlanEntity.empty,
    this.filters = PlanFilters.empty,
    this.recommendation = PlanRecommendation.empty,
    this.excludedIds = const [],
    this.needsClarification = false,
    this.clarificationReason,
  });

  factory MediaSearchPlan.fromJson(Map<String, dynamic> json) {
    final version = _parseOptionalInt(
      json['schema_version'],
      field: 'schema_version',
    );
    if (version == null) {
      throw const FormatException('MediaSearchPlan requires "schema_version"');
    }

    final intent = SearchIntent.parse(json['intent']);
    final target = MediaTarget.parse(json['target']);
    final sessionOp = json['session_operation'] == null
        ? SessionOperation.newSession
        : SessionOperation.parse(json['session_operation']);

    final rawEntity = json['entity'];
    final rawFilters = json['filters'];
    final rawRec = json['recommendation'];
    final rawNeedsClarification = json['needs_clarification'];
    if (rawNeedsClarification != null && rawNeedsClarification is! bool) {
      throw const FormatException('"needs_clarification" must be a boolean');
    }

    return MediaSearchPlan(
      schemaVersion: version,
      intent: intent,
      target: target,
      sessionOperation: sessionOp,
      entity: rawEntity == null
          ? PlanEntity.empty
          : PlanEntity.fromJson(_requireMap(rawEntity, 'entity')),
      filters: rawFilters == null
          ? PlanFilters.empty
          : PlanFilters.fromJson(_requireMap(rawFilters, 'filters')),
      recommendation: rawRec == null
          ? PlanRecommendation.empty
          : PlanRecommendation.fromJson(_requireMap(rawRec, 'recommendation')),
      excludedIds: _parseIdentityList(
        json['excluded_ids'],
        field: 'excluded_ids',
      ),
      needsClarification: rawNeedsClarification as bool? ?? false,
      clarificationReason: _parseOptionalString(json['clarification_reason']),
    );
  }

  Map<String, dynamic> toJson() => {
    'schema_version': schemaVersion,
    'intent': intent.wireValue,
    'target': target.wireValue,
    'session_operation': sessionOperation.wireValue,
    'entity': entity.toJson(),
    'filters': filters.toJson(),
    'recommendation': recommendation.toJson(),
    'excluded_ids': excludedIds.map((e) => e.toJson()).toList(),
    'needs_clarification': needsClarification,
    'clarification_reason': clarificationReason,
  };

  /// Applies [patch] to this plan with strict 3-state field semantics.
  MediaSearchPlan applyPatch(MediaSearchPlanPatch patch) {
    final patchValidation = patch.validate();
    if (!patchValidation.isValid) {
      throw ArgumentError(
        'Invalid MediaSearchPlanPatch: ${patchValidation.errors.join('; ')}',
      );
    }
    final nextIntent = patch.intent.isPresent && patch.intent.value != null
        ? patch.intent.value!
        : intent;
    final nextTarget = patch.target.isPresent && patch.target.value != null
        ? patch.target.value!
        : target;
    final nextSessionOp =
        patch.sessionOperation.isPresent && patch.sessionOperation.value != null
        ? patch.sessionOperation.value!
        : SessionOperation.patch;
    final nextExcludedIds = patch.excludedIds.isPresent
        ? List<MediaIdentity>.unmodifiable(
            patch.excludedIds.value ?? const <MediaIdentity>[],
          )
        : excludedIds;
    final nextNeedsClarification = patch.needsClarification.isPresent
        ? (patch.needsClarification.value ?? false)
        : needsClarification;

    final patchedPlan = MediaSearchPlan(
      schemaVersion: patch.schemaVersion ?? schemaVersion,
      intent: nextIntent,
      target: nextTarget,
      sessionOperation: nextSessionOp,
      entity: patch.entity != null ? entity.applyPatch(patch.entity!) : entity,
      filters: patch.filters != null
          ? filters.applyPatch(patch.filters!)
          : filters,
      recommendation: patch.recommendation != null
          ? recommendation.applyPatch(patch.recommendation!)
          : recommendation,
      excludedIds: nextExcludedIds,
      needsClarification: nextNeedsClarification,
      clarificationReason: patch.clarificationReason.applyTo(
        clarificationReason,
      ),
    );
    final result = patchedPlan.validate();
    if (!result.isValid) {
      throw ArgumentError(
        'Patched MediaSearchPlan is invalid: ${result.errors.join('; ')}',
      );
    }
    return patchedPlan;
  }

  /// Validates business invariants locally in Dart (never trusting external
  /// JSON Schema enforcement alone).
  SearchPlanValidationResult validate() {
    final errors = <String>[];

    if (schemaVersion != currentSchemaVersion) {
      errors.add(
        'Unsupported schema_version $schemaVersion '
        '(expected $currentSchemaVersion)',
      );
    }

    if (filters.yearFrom != null &&
        filters.yearTo != null &&
        filters.yearFrom! > filters.yearTo!) {
      errors.add(
        'filters.year_from (${filters.yearFrom}) cannot exceed '
        'filters.year_to (${filters.yearTo})',
      );
    }

    if (filters.minimumRating != null &&
        (filters.minimumRating! < 0.0 || filters.minimumRating! > 10.0)) {
      errors.add(
        'filters.minimum_rating (${filters.minimumRating}) '
        'must be within 0.0..10.0',
      );
    }

    if (filters.minimumVoteCount != null && filters.minimumVoteCount! < 0) {
      errors.add(
        'filters.minimum_vote_count (${filters.minimumVoteCount}) '
        'cannot be negative',
      );
    }

    if (filters.genreConcepts.length > maxGenreConcepts) {
      errors.add('filters.genre_concepts exceeds max of $maxGenreConcepts');
    }

    if (recommendation.keywordConcepts.length > maxKeywordConcepts) {
      errors.add(
        'recommendation.keyword_concepts exceeds max of $maxKeywordConcepts',
      );
    }

    if (recommendation.moodConcepts.length > maxMoodConcepts) {
      errors.add(
        'recommendation.mood_concepts exceeds max of $maxMoodConcepts',
      );
    }

    if (recommendation.seedEntities.length > maxSeedEntities) {
      errors.add(
        'recommendation.seed_entities exceeds max of $maxSeedEntities',
      );
    }

    if (excludedIds.any((id) => id.tmdbId <= 0)) {
      errors.add('excluded_ids must contain only positive TMDB IDs');
    }

    errors.addAll(_validateIntentPayload());

    return SearchPlanValidationResult(List.unmodifiable(errors));
  }

  /// True when [filters] specifies at least one concrete constraint.
  bool get hasAnyFilter =>
      filters.genreConcepts.isNotEmpty ||
      filters.yearFrom != null ||
      filters.yearTo != null ||
      filters.minimumRating != null ||
      filters.minimumVoteCount != null ||
      filters.originalLanguage != null ||
      filters.region != null ||
      filters.sortPreference != null;

  /// True when [recommendation] carries at least one semantic preference cue.
  bool get hasRecommendationCues =>
      recommendation.seedEntities.isNotEmpty ||
      recommendation.moodConcepts.isNotEmpty ||
      recommendation.keywordConcepts.isNotEmpty;

  /// Validates that [intent] has the minimum semantic payload required to
  /// execute. Skipped when [needsClarification] is `true` because execution is
  /// explicitly gated on user clarification.
  List<String> _validateIntentPayload() {
    if (needsClarification) return const [];
    final errors = <String>[];
    switch (intent) {
      case SearchIntent.titleSearch:
        if (entity.title == null || entity.title!.isEmpty) {
          errors.add('title_search requires entity.title');
        }
      case SearchIntent.personSearch:
        if (entity.personName == null || entity.personName!.isEmpty) {
          errors.add('person_search requires entity.person_name');
        }
      case SearchIntent.franchiseSearch:
        if (entity.franchiseName == null || entity.franchiseName!.isEmpty) {
          errors.add('franchise_search requires entity.franchise_name');
        }
      case SearchIntent.collectionSearch:
        if (entity.collectionQuery == null || entity.collectionQuery!.isEmpty) {
          errors.add('collection_search requires entity.collection_query');
        }
      case SearchIntent.filterSearch:
        if (!hasAnyFilter && recommendation.keywordConcepts.isEmpty) {
          errors.add('filter_search requires at least one filter constraint');
        }
      case SearchIntent.recommendation:
        if (!hasRecommendationCues && !hasAnyFilter) {
          errors.add(
            'recommendation requires mood_concepts, keyword_concepts, '
            'seed_entities, or filters',
          );
        }
      case SearchIntent.followUp:
        // Session presence is verified via validateAgainstSession().
        break;
    }
    return errors;
  }

  /// Validates this plan against [hasActiveSession] to enforce session-level
  /// semantics such as prohibiting standalone `follow_up` execution.
  SearchPlanValidationResult validateAgainstSession({
    required bool hasActiveSession,
  }) {
    final base = validate();
    final errors = List<String>.from(base.errors);
    if (intent == SearchIntent.followUp && !hasActiveSession) {
      errors.add('follow_up requires an active discovery session');
    }
    if (sessionOperation == SessionOperation.patch && !hasActiveSession) {
      errors.add('session_operation "patch" requires an active session');
    }
    return SearchPlanValidationResult(List.unmodifiable(errors));
  }

  /// True when execution must halt and ask the user to clarify before running
  /// an ambiguous catalog operation.
  bool get blocksExecution => needsClarification;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MediaSearchPlan &&
        other.schemaVersion == schemaVersion &&
        other.intent == intent &&
        other.target == target &&
        other.sessionOperation == sessionOperation &&
        other.entity == entity &&
        other.filters == filters &&
        other.recommendation == recommendation &&
        listEquals(other.excludedIds, excludedIds) &&
        other.needsClarification == needsClarification &&
        other.clarificationReason == clarificationReason;
  }

  @override
  int get hashCode => Object.hash(
    schemaVersion,
    intent,
    target,
    sessionOperation,
    entity,
    filters,
    recommendation,
    Object.hashAll(excludedIds),
    needsClarification,
    clarificationReason,
  );
}

/// Three-state PATCH payload applied to an existing [MediaSearchPlan].
@immutable
class MediaSearchPlanPatch {
  final int? schemaVersion;
  final PatchValue<SearchIntent> intent;
  final PatchValue<MediaTarget> target;
  final PatchValue<SessionOperation> sessionOperation;
  final PlanEntityPatch? entity;
  final PlanFiltersPatch? filters;
  final PlanRecommendationPatch? recommendation;
  final PatchValue<List<MediaIdentity>> excludedIds;
  final PatchValue<bool> needsClarification;
  final PatchValue<String> clarificationReason;

  const MediaSearchPlanPatch({
    this.schemaVersion,
    this.intent = const PatchValue.absent(),
    this.target = const PatchValue.absent(),
    this.sessionOperation = const PatchValue.absent(),
    this.entity,
    this.filters,
    this.recommendation,
    this.excludedIds = const PatchValue.absent(),
    this.needsClarification = const PatchValue.absent(),
    this.clarificationReason = const PatchValue.absent(),
  });

  factory MediaSearchPlanPatch.fromJson(Map<String, dynamic> json) {
    return MediaSearchPlanPatch(
      schemaVersion: _parseOptionalInt(
        json['schema_version'],
        field: 'schema_version',
      ),
      intent: json.containsKey('intent') && json['intent'] != null
          ? PatchValue.value(SearchIntent.parse(json['intent']))
          : const PatchValue.absent(),
      target: json.containsKey('target') && json['target'] != null
          ? PatchValue.value(MediaTarget.parse(json['target']))
          : const PatchValue.absent(),
      sessionOperation: json.containsKey('session_operation')
          ? _parsePatchSessionOperation(json['session_operation'])
          : const PatchValue.absent(),
      entity: json['entity'] == null
          ? null
          : PlanEntityPatch.fromJson(_requireMap(json['entity'], 'entity')),
      filters: json['filters'] == null
          ? null
          : PlanFiltersPatch.fromJson(_requireMap(json['filters'], 'filters')),
      recommendation: json['recommendation'] == null
          ? null
          : PlanRecommendationPatch.fromJson(
              _requireMap(json['recommendation'], 'recommendation'),
            ),
      excludedIds: json.containsKey('excluded_ids')
          ? PatchValue.value(
              json['excluded_ids'] == null
                  ? const <MediaIdentity>[]
                  : _parseIdentityList(
                      json['excluded_ids'],
                      field: 'excluded_ids',
                    ),
            )
          : const PatchValue.absent(),
      needsClarification: json.containsKey('needs_clarification')
          ? PatchValue.value(_parseOptionalBool(json['needs_clarification']))
          : const PatchValue.absent(),
      clarificationReason: json.containsKey('clarification_reason')
          ? PatchValue.value(_parseOptionalString(json['clarification_reason']))
          : const PatchValue.absent(),
    );
  }

  /// Validates patch-level invariants (C1-02): a patch must never carry
  /// incompatible lifecycle operations (`new`, `replace`, `reset`) or an
  /// unsupported `schema_version`.
  SearchPlanValidationResult validate() {
    final errors = <String>[];
    if (schemaVersion != null &&
        schemaVersion != MediaSearchPlan.currentSchemaVersion) {
      errors.add(
        'Unsupported patch schema_version $schemaVersion '
        '(expected ${MediaSearchPlan.currentSchemaVersion})',
      );
    }
    if (sessionOperation.isPresent &&
        sessionOperation.value != SessionOperation.patch) {
      errors.add(
        'MediaSearchPlanPatch only permits session_operation "patch", '
        'got "${sessionOperation.value?.wireValue}"',
      );
    }
    return SearchPlanValidationResult(List.unmodifiable(errors));
  }

  Map<String, dynamic> toJson() => {
    if (schemaVersion != null) 'schema_version': schemaVersion,
    if (intent.isPresent) 'intent': intent.value?.wireValue,
    if (target.isPresent) 'target': target.value?.wireValue,
    if (sessionOperation.isPresent)
      'session_operation': sessionOperation.value?.wireValue,
    if (entity != null) 'entity': entity!.toJson(),
    if (filters != null) 'filters': filters!.toJson(),
    if (recommendation != null) 'recommendation': recommendation!.toJson(),
    if (excludedIds.isPresent)
      'excluded_ids': excludedIds.value?.map((e) => e.toJson()).toList(),
    if (needsClarification.isPresent)
      'needs_clarification': needsClarification.value,
    if (clarificationReason.isPresent)
      'clarification_reason': clarificationReason.value,
  };
}

PatchValue<SessionOperation> _parsePatchSessionOperation(Object? raw) {
  final op = SessionOperation.parse(raw);
  if (op != SessionOperation.patch) {
    throw FormatException(
      'MediaSearchPlanPatch only allows session_operation "patch", '
      'got "${op.wireValue}"',
    );
  }
  return PatchValue.value(op);
}

Map<String, dynamic> _requireMap(Object? raw, String field) {
  if (raw is! Map) {
    throw FormatException('"$field" must be a JSON object');
  }
  return Map<String, dynamic>.from(raw);
}

String? _parseOptionalString(Object? raw) {
  if (raw == null) return null;
  if (raw is! String) {
    throw FormatException('Expected String or null, got ${raw.runtimeType}');
  }
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _parseOptionalInt(Object? raw, {required String field}) {
  if (raw == null) return null;
  if (raw is int) return raw;
  throw FormatException('"$field" must be an integer, got ${raw.runtimeType}');
}

double? _parseOptionalDouble(Object? raw, {required String field}) {
  if (raw == null) return null;
  if (raw is num) return raw.toDouble();
  throw FormatException('"$field" must be a number, got ${raw.runtimeType}');
}

bool? _parseOptionalBool(Object? raw) {
  if (raw == null) return null;
  if (raw is bool) return raw;
  throw FormatException('Expected bool or null, got ${raw.runtimeType}');
}

List<String> _parseStringList(Object? raw, {required String field}) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FormatException('"$field" must be a JSON array');
  }
  final result = <String>[];
  for (final item in raw) {
    if (item is! String) {
      throw FormatException('"$field" entries must be strings');
    }
    final trimmed = item.trim();
    if (trimmed.isNotEmpty) result.add(trimmed);
  }
  return List.unmodifiable(result);
}

List<MediaIdentity> _parseIdentityList(Object? raw, {required String field}) {
  if (raw == null) return const [];
  if (raw is! List) {
    throw FormatException('"$field" must be a JSON array');
  }
  final result = <MediaIdentity>[];
  for (final item in raw) {
    if (item is! Map) {
      throw FormatException('"$field" entries must be MediaIdentity objects');
    }
    result.add(MediaIdentity.fromJson(Map<String, dynamic>.from(item)));
  }
  return List.unmodifiable(result);
}
