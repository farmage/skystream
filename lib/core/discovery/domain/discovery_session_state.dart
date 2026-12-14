import 'package:flutter/foundation.dart';

import 'discovery_enums.dart';
import 'discovery_locale.dart';
import 'media_search_plan.dart';

/// Application-owned multi-turn discovery session state.
///
/// The app — never the LLM — owns active filters, shown/selected/excluded
/// TMDB IDs, and session lifecycle transitions (`NEW`, `PATCH`, `REPLACE`,
/// `RESET`).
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

  /// Starts a brand-new independent session (`NEW`), discarding all prior
  /// history, shown items, and exclusions.
  DiscoverySessionState startNew(
    MediaSearchPlan plan, {
    DiscoveryLocale? locale,
  }) {
    return DiscoverySessionState(
      activePlan: plan,
      locale: locale ?? this.locale,
      previousResultIds: const [],
      selectedResultIds: const [],
      excludedResultIds: List.unmodifiable(_dedupeIds(plan.excludedIds)),
      turnCount: 1,
    );
  }

  /// Replaces the active search task within the same conversational session
  /// (`REPLACE`), preserving session continuity (`turnCount`, `locale`, and
  /// prior exclusions/selections).
  DiscoverySessionState replacePlan(
    MediaSearchPlan plan, {
    DiscoveryLocale? locale,
  }) {
    return DiscoverySessionState(
      activePlan: plan,
      locale: locale ?? this.locale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: List.unmodifiable(
        _dedupeIds([...excludedResultIds, ...plan.excludedIds]),
      ),
      turnCount: turnCount + 1,
    );
  }

  /// Applies a 3-state [MediaSearchPlanPatch] to the active plan (`PATCH`).
  ///
  /// Throws a [StateError] if called when no active plan exists.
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
    final nextExcluded = patch.excludedIds.isPresent
        ? List<int>.unmodifiable(
            _dedupeIds([
              ...excludedResultIds,
              ...(patch.excludedIds.value ?? const <int>[]),
            ]),
          )
        : excludedResultIds;
    return DiscoverySessionState(
      activePlan: patchedPlan,
      locale: locale ?? this.locale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: nextExcluded,
      turnCount: turnCount + 1,
    );
  }

  /// Clears the entire session (`RESET`).
  DiscoverySessionState reset() => DiscoverySessionState.empty;

  /// Dispatches a full [MediaSearchPlan] transition according to its
  /// [MediaSearchPlan.sessionOperation].
  ///
  /// For [SessionOperation.patch], prefer [applyPatch] with a
  /// [MediaSearchPlanPatch] so omitted fields are preserved accurately.
  DiscoverySessionState applyPlan(
    MediaSearchPlan plan, {
    DiscoveryLocale? locale,
  }) {
    return switch (plan.sessionOperation) {
      SessionOperation.newSession => startNew(plan, locale: locale),
      SessionOperation.replace => replacePlan(plan, locale: locale),
      SessionOperation.reset => reset(),
      SessionOperation.patch =>
        activePlan == null
            ? startNew(plan, locale: locale)
            : replacePlan(plan, locale: locale),
    };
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

  /// Adds TMDB IDs to the session exclusion list (e.g. "already seen these").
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
