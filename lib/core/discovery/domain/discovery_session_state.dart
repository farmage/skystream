import 'package:flutter/foundation.dart';

import 'discovery_enums.dart';
import 'discovery_locale.dart';
import 'media_identity.dart';
import 'media_search_plan.dart';

/// Application-owned multi-turn discovery session state using strongly-typed
/// [MediaIdentity] tracking so Movie and TV TMDB IDs never collide.
@immutable
class DiscoverySessionState {
  final MediaSearchPlan? activePlan;
  final DiscoveryLocale? locale;
  final List<MediaIdentity> previousResultIds;
  final List<MediaIdentity> selectedResultIds;
  final List<MediaIdentity> excludedResultIds;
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

  /// Effective typed identities excluded when executing [activePlan]: the
  /// union of accumulated user exclusions ([excludedResultIds]) and the
  /// current plan's scoped exclusions ([MediaSearchPlan.excludedIds]).
  Set<MediaIdentity> get effectiveExcludedIds =>
      Set<MediaIdentity>.unmodifiable({
        ...excludedResultIds,
        ...(activePlan?.excludedIds ?? const <MediaIdentity>[]),
      });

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
      previousResultIds: _parseIdentityList(json['previous_result_ids']),
      selectedResultIds: _parseIdentityList(json['selected_result_ids']),
      excludedResultIds: _parseIdentityList(json['excluded_result_ids']),
      turnCount: rawTurnCount as int? ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
    'active_plan': activePlan?.toJson(),
    'locale': locale?.toJson(),
    'previous_result_ids': previousResultIds.map((e) => e.toJson()).toList(),
    'selected_result_ids': selectedResultIds.map((e) => e.toJson()).toList(),
    'excluded_result_ids': excludedResultIds.map((e) => e.toJson()).toList(),
    'turn_count': turnCount,
  };

  /// Validates session invariants locally in Dart.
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

    _validateIdentityList(previousResultIds, 'previous_result_ids', errors);
    _validateIdentityList(selectedResultIds, 'selected_result_ids', errors);
    _validateIdentityList(excludedResultIds, 'excluded_result_ids', errors);

    if (activePlan != null) {
      final planValidation = activePlan!.validate();
      for (final err in planValidation.errors) {
        errors.add('active_plan: $err');
      }
    }

    return SearchPlanValidationResult(List.unmodifiable(errors));
  }

  /// Starts a brand-new independent session (`NEW`), discarding prior history,
  /// exclusions, and previous session locale.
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
  /// (`REPLACE`), preserving continuity (`turnCount`, `locale`, history).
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

  /// Applies a 3-state [MediaSearchPlanPatch] atomically (`PATCH`).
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

  /// Dispatches full lifecycle transitions (`NEW`, `REPLACE`, `RESET`).
  /// Rejects `PATCH` with a [StateError].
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

  DiscoverySessionState recordShownResults(Iterable<MediaIdentity> ids) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: List.unmodifiable(
        _dedupeIdentities([...previousResultIds, ...ids]),
      ),
      selectedResultIds: selectedResultIds,
      excludedResultIds: excludedResultIds,
      turnCount: turnCount,
    );
  }

  DiscoverySessionState recordSelectedResult(MediaIdentity identity) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: previousResultIds,
      selectedResultIds: List.unmodifiable(
        _dedupeIdentities([...selectedResultIds, identity]),
      ),
      excludedResultIds: excludedResultIds,
      turnCount: turnCount,
    );
  }

  DiscoverySessionState excludeResults(Iterable<MediaIdentity> ids) {
    return DiscoverySessionState(
      activePlan: activePlan,
      locale: locale,
      previousResultIds: previousResultIds,
      selectedResultIds: selectedResultIds,
      excludedResultIds: List.unmodifiable(
        _dedupeIdentities([...excludedResultIds, ...ids]),
      ),
      turnCount: turnCount,
    );
  }

  static void _validateIdentityList(
    List<MediaIdentity> ids,
    String field,
    List<String> errors,
  ) {
    final seen = <MediaIdentity>{};
    for (final id in ids) {
      if (id.tmdbId <= 0) {
        errors.add('$field contains non-positive TMDB ID: ${id.tmdbId}');
      } else if (!seen.add(id)) {
        errors.add('$field contains duplicate MediaIdentity: ${id.wireKey}');
      }
    }
  }

  static List<MediaIdentity> _parseIdentityList(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('Expected JSON array of MediaIdentity');
    }
    return List.unmodifiable([
      for (final item in raw)
        if (item is Map)
          MediaIdentity.fromJson(Map<String, dynamic>.from(item))
        else
          throw const FormatException(
            'Identity entries must be MediaIdentity JSON objects',
          ),
    ]);
  }

  static List<MediaIdentity> _dedupeIdentities(Iterable<MediaIdentity> ids) {
    final seen = <MediaIdentity>{};
    final out = <MediaIdentity>[];
    for (final id in ids) {
      if (id.tmdbId > 0 && seen.add(id)) out.add(id);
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
