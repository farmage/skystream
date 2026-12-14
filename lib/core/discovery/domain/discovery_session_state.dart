import 'package:flutter/foundation.dart';

import 'discovery_enums.dart';
import 'discovery_locale.dart';
import 'media_search_plan.dart';

/// Application-owned multi-turn discovery session state.
///
/// The app — never the LLM — owns active filters, shown/selected/excluded
/// TMDB IDs, and session lifecycle transitions (`NEW`, `PATCH`, `REPLACE`,
/// `RESET`).
///
/// Exclusion semantics (C1-03):
/// - [MediaSearchPlan.excludedIds] represents exclusions scoped to the current
///   search plan (replaceable or clearable via `PATCH` with `excluded_ids: []`).
/// - [excludedResultIds] represents accumulated user-level session exclusions
///   (e.g. "already seen these").
/// - [effectiveExcludedIds] returns the deduplicated union used by executors.
@immutable
class DiscoverySessionState {
  final MediaSearchPlan? activePlan;
  final DiscoveryLocale? locale;
  final List<int> previousResultIds;
  final List<int> selectedResultIds;
  final List<int> excludedResultIds;
  final int turnCount;

  const DiscoverySessionState({
    this.activePlan,
    this.locale,
    this.previousResultIds = const [],
    this.selectedResultIds = const [],
    this.excludedResultIds = const [],
    this.turnCount = 0,
  });

  static const DiscoverySessionState empty = DiscoverySessionState();

  bool get hasActiveSession => activePlan != null;

  /// Effective TMDB IDs excluded when executing [activePlan]: the deduplicated
  /// union of accumulated session [excludedResultIds] and the current plan's
  /// [MediaSearchPlan.excludedIds].
  List<int> get effectiveExcludedIds => List.unmodifiable(
    _dedupeIds([
      ...excludedResultIds,
      ...(activePlan?.excludedIds ?? const <int>[]),
    ]),
  );

  factory DiscoverySessionState.fromJson(Map<String, dynamic> json) {
    final rawPlan = json['active_plan'];
    final rawLocale = json['locale'];
    final rawTurnCount = json['turn_count'];
    if (rawTurnCount != null && rawTurnCount is! int) {
      throw const FormatException('"turn_count" must be an integer');
    }
    return DiscoverySessionState(
      activePlan: rawPlan == null
          ? null
          : MediaSearchPlan.fromJson(Map<String, dynamic>.from(rawPlan as Map)),
      locale: rawLocale == null
          ? null
          : DiscoveryLocale.fromJson(
              Map<String, dynamic>.from(rawLocale as Map),
            ),
      previousResultIds: _parseIdList(json['previous_result_ids']),
      selectedResultIds: _parseIdList(json['selected_result_ids']),
      excludedResultIds: _parseIdList(json['excluded_result_ids']),
      turnCount: rawTurnCount as int? ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'active_plan': activePlan?.toJson(),
    'locale': locale?.toJson(),
    'previous_result_ids': previousResultIds,
    'selected_result_ids': selectedResultIds,
    'excluded_result_ids': excludedResultIds,
    'turn_count': turnCount,
  };

  /// Validates session invariants locally in Dart (C1-05).
  SearchPlanValidationResult validate() {
    final errors = <String>[];

    if (turnCount < 0) {
      errors.add('turn_count ($turnCount) cannot be negative');
    }
    if (activePlan == null && turnCount != 0) {
      errors.add('turn_count must be 0 when active_plan is null');
    }
    if (activePlan != null && turnCount < 1) {
      errors.add('turn_count must be >= 1 when active_plan is present');
    }
    if (activePlan != null && locale == null) {
      errors.add('locale is required when active_plan is present');
    }

    _validateIdList(previousResultIds, 'previous_result_ids', errors);
    _validateIdList(selectedResultIds, 'selected_result_ids', errors);
    _validateIdList(excludedResultIds, 'excluded_result_ids', errors);

    if (activePlan != null) {
      final planValidation = activePlan!.validate();
      for (final err in planValidation.errors) {
        errors.add('active_plan: $err');
      }
    }

    return SearchPlanValidationResult(List.unmodifiable(errors));
  }

  /// Starts a brand-new independent session (`NEW`), discarding all prior
  /// history, shown items, exclusions, and previous session locale (C1-04).
  ///
  /// Requires an explicit [locale] from the application/Session Manager so
  /// settings never leak from a previous independent session.
  DiscoverySessionState startNew(
    MediaSearchPlan plan, {
    required DiscoveryLocale locale,
  }) {
    if (plan.sessionOperation != SessionOperation.newSession) {
      throw ArgumentError(
        'startNew() requires SessionOperation.newSession, '
        'got "${plan.sessionOperation.wireValue}"',
      );
    }
    final validation = plan.validateAgainstSession(hasActiveSession: false);
    if (!validation.isValid) {
      throw ArgumentError(
        'Cannot start new session with invalid plan: '
        '${validation.errors.join('; ')}',
      );
    }
    return DiscoverySessionState(
      activePlan: plan,
      locale: locale,
      previousResultIds: const [],
      selectedResultIds: const [],
      excludedResultIds: const [],
      turnCount: 1,
    );
  }

  /// Replaces the active search task within the same conversational session
  /// (`REPLACE`), preserving session continuity (`turnCount`, `locale`, and
  /// accumulated user exclusions/selections).
  ///
  /// Requires an active session and an available locale (C1-08), and validates
  /// [plan] atomically before returning the new state (C1-07).
  DiscoverySessionState replacePlan(
    MediaSearchPlan plan, {
    DiscoveryLocale? locale,
  }) {
    if (plan.sessionOperation != SessionOperation.replace) {
      throw ArgumentError(
        'replacePlan() requires SessionOperation.replace, '
        'got "${plan.sessionOperation.wireValue}"',
      );
    }
    if (activePlan == null) {
      throw StateError(
        'Cannot apply SessionOperation.replace without an active session',
      );
    }
    final effectiveLocale = locale ?? this.locale;
    if (effectiveLocale == null) {
      throw StateError(
        'Cannot apply SessionOperation.replace without a session locale',
      );
    }
    final validation = plan.validateAgainstSession(hasActiveSession: true);
    if (!validation.isValid) {
      throw ArgumentError(
        'Cannot replace session with invalid plan: '
        '${validation.errors.join('; ')}',
      );
    }
    return DiscoverySessionState(
      activePlan: plan,
      locale: effectiveLocale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: excludedResultIds,
      turnCount: turnCount + 1,
    );
  }

  /// Applies a 3-state [MediaSearchPlanPatch] to the active plan (`PATCH`).
  ///
  /// - Throws [StateError] when no active plan exists (never silently starts
  ///   a `NEW` session).
  /// - Throws [ArgumentError] if [patch] specifies a non-patch lifecycle
  ///   operation (`new`, `replace`, `reset`) or unsupported `schema_version`.
  /// - Keeps [excludedResultIds] (user history) distinct from
  ///   [MediaSearchPlan.excludedIds] (plan-scoped exclusions), so patching
  ///   `excluded_ids: []` clears plan exclusions without erasing user history.
  DiscoverySessionState applyPatch(
    MediaSearchPlanPatch patch, {
    DiscoveryLocale? locale,
  }) {
    final current = activePlan;
    if (current == null) {
      throw StateError(
        'Cannot apply SessionOperation.patch without an active plan',
      );
    }
    final patchedPlan = current.applyPatch(patch);
    return DiscoverySessionState(
      activePlan: patchedPlan,
      locale: locale ?? this.locale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: excludedResultIds,
      turnCount: turnCount + 1,
    );
  }

  /// Clears the entire session (`RESET`).
  DiscoverySessionState reset() => DiscoverySessionState.empty;

  /// Dispatches a full [MediaSearchPlan] lifecycle transition (`NEW`,
  /// `REPLACE`, or `RESET`).
  ///
  /// Rejects [SessionOperation.patch] with a [StateError] (C1-01): partial
  /// updates must go through [applyPatch] with a [MediaSearchPlanPatch] so
  /// 3-state semantics are preserved and `PATCH` never degrades to `REPLACE`.
  DiscoverySessionState applyPlan(
    MediaSearchPlan plan, {
    DiscoveryLocale? locale,
  }) {
    switch (plan.sessionOperation) {
      case SessionOperation.newSession:
        if (locale == null) {
          throw ArgumentError.notNull('locale');
        }
        return startNew(plan, locale: locale);
      case SessionOperation.replace:
        return replacePlan(plan, locale: locale);
      case SessionOperation.reset:
        return reset();
      case SessionOperation.patch:
        throw StateError(
          'SessionOperation.patch requires applyPatch(MediaSearchPlanPatch); '
          'applyPlan() only accepts new, replace, or reset.',
        );
    }
  }

  /// Records newly displayed TMDB IDs so follow-up "show more" queries can
  /// exclude previously shown titles.
  DiscoverySessionState recordShownResults(Iterable<int> tmdbIds) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: List.unmodifiable(
        _dedupeIds([...previousResultIds, ...tmdbIds]),
      ),
      selectedResultIds: selectedResultIds,
      excludedResultIds: excludedResultIds,
      turnCount: turnCount,
    );
  }

  /// Records a TMDB ID opened/selected by the user during this session.
  DiscoverySessionState recordSelectedResult(int tmdbId) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: previousResultIds,
      selectedResultIds: List.unmodifiable(
        _dedupeIds([...selectedResultIds, tmdbId]),
      ),
      excludedResultIds: excludedResultIds,
      turnCount: turnCount,
    );
  }

  /// Adds TMDB IDs to the accumulated user-level exclusion history
  /// (e.g. "already seen these").
  DiscoverySessionState excludeResults(Iterable<int> tmdbIds) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: List.unmodifiable(
        _dedupeIds([...excludedResultIds, ...tmdbIds]),
      ),
      turnCount: turnCount,
    );
  }

  static void _validateIdList(
    List<int> ids,
    String field,
    List<String> errors,
  ) {
    final seen = <int>{};
    for (final id in ids) {
      if (id <= 0) {
        errors.add('$field contains non-positive TMDB ID: $id');
      } else if (!seen.add(id)) {
        errors.add('$field contains duplicate TMDB ID: $id');
      }
    }
  }

  static List<int> _parseIdList(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('Expected JSON array of integer IDs');
    }
    return List.unmodifiable([
      for (final item in raw)
        if (item is int)
          item
        else
          throw const FormatException('Result IDs must be integers'),
    ]);
  }

  static List<int> _dedupeIds(Iterable<int> ids) {
    final seen = <int>{};
    final out = <int>[];
    for (final id in ids) {
      if (id > 0 && seen.add(id)) out.add(id);
    }
    return out;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DiscoverySessionState &&
        other.activePlan == activePlan &&
        other.locale == locale &&
        listEquals(other.previousResultIds, previousResultIds) &&
        listEquals(other.selectedResultIds, selectedResultIds) &&
        listEquals(other.excludedResultIds, excludedResultIds) &&
        other.turnCount == turnCount;
  }

  @override
  int get hashCode => Object.hash(
    activePlan,
    locale,
    Object.hashAll(previousResultIds),
    Object.hashAll(selectedResultIds),
    Object.hashAll(excludedResultIds),
    turnCount,
  );
}
