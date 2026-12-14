/// Canonical semantic intent of a user's discovery query.
///
/// Intents are language-independent operations that determine which domain
/// executor handles the request. Unknown wire values must never silently
/// default to [SearchIntent.recommendation].
enum SearchIntent {
  titleSearch('title_search'),
  personSearch('person_search'),
  franchiseSearch('franchise_search'),
  collectionSearch('collection_search'),
  filterSearch('filter_search'),
  recommendation('recommendation'),
  followUp('follow_up');

  const SearchIntent(this.wireValue);

  final String wireValue;

  /// Parses [raw] strictly against known [wireValue] strings.
  ///
  /// Returns `null` for unknown or empty values so callers can handle invalid
  /// intents explicitly without falling back to [recommendation].
  static SearchIntent? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  /// Parses [raw] strictly, throwing a [FormatException] on unknown values.
  static SearchIntent parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown SearchIntent value: "$raw"');
    }
    return parsed;
  }
}

/// Target media kind requested by the user.
enum MediaTarget {
  movie('movie'),
  tv('tv'),
  both('both');

  const MediaTarget(this.wireValue);

  final String wireValue;

  static MediaTarget? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  static MediaTarget parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown MediaTarget value: "$raw"');
    }
    return parsed;
  }
}

/// Credit role filter for [SearchIntent.personSearch].
enum PersonRole {
  actor('actor'),
  director('director'),
  writer('writer'),
  creator('creator'),
  any('any');

  const PersonRole(this.wireValue);

  final String wireValue;

  static PersonRole? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  static PersonRole parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown PersonRole value: "$raw"');
    }
    return parsed;
  }
}

/// Boolean combination mode for genre concept filters (`AND` vs `OR`).
enum FilterCombination {
  all('all'),
  any('any');

  const FilterCombination(this.wireValue);

  final String wireValue;

  static FilterCombination? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  static FilterCombination parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown FilterCombination value: "$raw"');
    }
    return parsed;
  }
}

/// Explicit resolution outcome when matching a named entity against a catalog.
///
/// Preferred over uncalibrated LLM confidence scores.
enum EntityResolutionStatus {
  resolved('resolved'),
  ambiguous('ambiguous'),
  unresolved('unresolved');

  const EntityResolutionStatus(this.wireValue);

  final String wireValue;

  static EntityResolutionStatus? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  static EntityResolutionStatus parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown EntityResolutionStatus value: "$raw"');
    }
    return parsed;
  }
}

/// Application-owned session state transition requested by a plan turn.
///
/// - [newSession] (`"new"`): starts a fresh independent session, clearing prior
///   plan and history state.
/// - [patch] (`"patch"`): updates the active plan in place using 3-state field
///   semantics while preserving session history/exclusions.
/// - [replace] (`"replace"`): starts a new search task inside the same ongoing
///   conversational session (retains session continuity/exclusions, replaces
///   the active plan).
/// - [reset] (`"reset"`): clears the current session completely.
enum SessionOperation {
  newSession('new'),
  patch('patch'),
  replace('replace'),
  reset('reset');

  const SessionOperation(this.wireValue);

  final String wireValue;

  static SessionOperation? tryParse(Object? raw) {
    if (raw is! String) return null;
    final normalized = raw.trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }

  static SessionOperation parse(Object? raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('Unknown SessionOperation value: "$raw"');
    }
    return parsed;
  }
}
