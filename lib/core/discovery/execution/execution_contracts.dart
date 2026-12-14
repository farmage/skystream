import 'package:flutter/foundation.dart';

import '../domain/discovery_enums.dart';

/// Unified execution outcome status shared across all domain executors.
///
/// Strictly separates catalog absence (`empty`, `unresolved`) and ambiguity
/// (`ambiguous`) from technical/network failures (`failed`).
enum DiscoveryExecutionStatus {
  success,
  empty,
  ambiguous,
  unresolved,
  partial,
  failed,
}

/// Candidate catalog entity returned when resolution is ambiguous or when
/// inspecting resolution options.
@immutable
class EntityCandidate {
  final int id;
  final String entityType;
  final String name;
  final String? originalName;
  final int? year;
  final String? imageUrl;
  final String? department;

  /// Optional numeric ranking attribute kept strictly separate from
  /// [EntityResolutionStatus].
  final double? rankScore;

  const EntityCandidate({
    required this.id,
    required this.entityType,
    required this.name,
    this.originalName,
    this.year,
    this.imageUrl,
    this.department,
    this.rankScore,
  }) : assert(id > 0, 'EntityCandidate.id must be positive'),
       assert(entityType != '', 'EntityCandidate.entityType must be non-empty'),
       assert(name != '', 'EntityCandidate.name must be non-empty');

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is EntityCandidate &&
        other.id == id &&
        other.entityType == entityType &&
        other.name == name &&
        other.originalName == originalName &&
        other.year == year &&
        other.imageUrl == imageUrl &&
        other.department == department &&
        other.rankScore == rankScore;
  }

  @override
  int get hashCode => Object.hash(
    id,
    entityType,
    name,
    originalName,
    year,
    imageUrl,
    department,
    rankScore,
  );
}

/// Outcome of resolving a single named entity (e.g. a TMDB collection, person,
/// or seed work) against an authoritative catalog.
///
/// Enforces strict invariants:
/// - [EntityResolutionStatus.resolved]: exactly one non-null [resolved] value.
/// - [EntityResolutionStatus.ambiguous]: at least two [candidates] and no
///   single [resolved] value.
/// - [EntityResolutionStatus.unresolved]: `null` [resolved] and empty
///   [candidates].
@immutable
class EntityResolution<T extends Object> {
  final EntityResolutionStatus status;
  final T? resolved;
  final List<EntityCandidate> candidates;

  const EntityResolution._({
    required this.status,
    required this.resolved,
    required this.candidates,
  });

  factory EntityResolution.resolved(T value) {
    return EntityResolution._(
      status: EntityResolutionStatus.resolved,
      resolved: value,
      candidates: const [],
    );
  }

  factory EntityResolution.ambiguous(List<EntityCandidate> candidates) {
    if (candidates.length < 2) {
      throw ArgumentError(
        'EntityResolution.ambiguous requires at least 2 candidates, '
        'got ${candidates.length}',
      );
    }
    return EntityResolution._(
      status: EntityResolutionStatus.ambiguous,
      resolved: null,
      candidates: List.unmodifiable(candidates),
    );
  }

  factory EntityResolution.unresolved() {
    return const EntityResolution._(
      status: EntityResolutionStatus.unresolved,
      resolved: null,
      candidates: [],
    );
  }

  bool get isResolved => status == EntityResolutionStatus.resolved;
  bool get isAmbiguous => status == EntityResolutionStatus.ambiguous;
  bool get isUnresolved => status == EntityResolutionStatus.unresolved;
}

/// Generic result returned by all discovery executors.
@immutable
class DiscoveryExecutionResult<T> {
  final DiscoveryExecutionStatus status;
  final List<T> items;
  final List<EntityCandidate> candidates;
  final List<String> warnings;
  final String? errorCode;

  /// True when results come from a bounded inference fallback rather than an
  /// official catalog entity (e.g. a franchise lacking a TMDB Collection).
  final bool isInferred;

  /// Diagnostic and informational metadata (e.g. collapsed genre groups,
  /// unresolved genres, seed IDs, page counts). Never replaces [status],
  /// [warnings], or [errorCode].
  final Map<String, Object?> metadata;

  const DiscoveryExecutionResult._({
    required this.status,
    this.items = const [],
    this.candidates = const [],
    this.warnings = const [],
    this.errorCode,
    this.isInferred = false,
    this.metadata = const {},
  });

  factory DiscoveryExecutionResult.success(
    List<T> items, {
    List<String> warnings = const [],
    bool isInferred = false,
    Map<String, Object?> metadata = const {},
  }) {
    if (items.isEmpty) {
      throw ArgumentError(
        'DiscoveryExecutionResult.success requires non-empty items; '
        'use DiscoveryExecutionResult.empty() instead',
      );
    }
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.success,
      items: List.unmodifiable(items),
      warnings: List.unmodifiable(warnings),
      isInferred: isInferred,
      metadata: Map.unmodifiable(metadata),
    );
  }

  factory DiscoveryExecutionResult.empty({
    List<String> warnings = const [],
    Map<String, Object?> metadata = const {},
  }) {
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.empty,
      warnings: List.unmodifiable(warnings),
      metadata: Map.unmodifiable(metadata),
    );
  }

  factory DiscoveryExecutionResult.ambiguous(
    List<EntityCandidate> candidates, {
    List<String> warnings = const [],
    Map<String, Object?> metadata = const {},
  }) {
    if (candidates.length < 2) {
      throw ArgumentError(
        'DiscoveryExecutionResult.ambiguous requires at least 2 candidates',
      );
    }
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.ambiguous,
      candidates: List.unmodifiable(candidates),
      warnings: List.unmodifiable(warnings),
      metadata: Map.unmodifiable(metadata),
    );
  }

  factory DiscoveryExecutionResult.unresolved({
    List<String> warnings = const [],
    Map<String, Object?> metadata = const {},
  }) {
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.unresolved,
      warnings: List.unmodifiable(warnings),
      metadata: Map.unmodifiable(metadata),
    );
  }

  factory DiscoveryExecutionResult.partial(
    List<T> items, {
    List<EntityCandidate> candidates = const [],
    List<String> warnings = const [],
    bool isInferred = false,
    Map<String, Object?> metadata = const {},
  }) {
    if (items.isEmpty) {
      throw ArgumentError(
        'DiscoveryExecutionResult.partial requires non-empty items',
      );
    }
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.partial,
      items: List.unmodifiable(items),
      candidates: List.unmodifiable(candidates),
      warnings: List.unmodifiable(warnings),
      isInferred: isInferred,
      metadata: Map.unmodifiable(metadata),
    );
  }

  factory DiscoveryExecutionResult.failed(
    String errorCode, {
    List<String> warnings = const [],
    Map<String, Object?> metadata = const {},
  }) {
    if (errorCode.trim().isEmpty) {
      throw ArgumentError(
        'DiscoveryExecutionResult.failed requires a non-empty errorCode',
      );
    }
    return DiscoveryExecutionResult._(
      status: DiscoveryExecutionStatus.failed,
      warnings: List.unmodifiable(warnings),
      errorCode: errorCode.trim(),
      metadata: Map.unmodifiable(metadata),
    );
  }
}
