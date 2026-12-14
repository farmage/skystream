import 'dart:async';

import 'package:dio/dio.dart';

import '../domain/domain.dart';
import '../execution/discovery_orchestrator.dart';

/// Application-owned session holder with concurrency & cancellation control.
///
/// Guarantees that:
/// - Starting a new query in the same session cancels any prior in-flight
///   request's [CancelToken].
/// - Stale/superseded requests never overwrite newer [DiscoverySessionState].
class DiscoverySessionManager {
  DiscoverySessionManager({required DiscoveryOrchestrator orchestrator})
    : _orchestrator = orchestrator;

  final DiscoveryOrchestrator _orchestrator;
  DiscoverySessionState _state = DiscoverySessionState.empty;
  CancelToken? _inFlightToken;
  int _generation = 0;

  DiscoverySessionState get state => _state;

  int get turnCount => _state.turnCount;

  bool get hasActiveSession => _state.hasActiveSession;

  /// Executes [query] against the current session, cancelling any earlier
  /// in-flight request owned by this session manager.
  Future<DiscoveryOrchestrationResult> runQuery({
    required String query,
    required DiscoveryLocale locale,
    TitleSearchPolicy titleSearchPolicy = TitleSearchPolicy.execute,
    CancelToken? externalCancelToken,
  }) async {
    // Cancel any previous in-flight request in this session.
    final prev = _inFlightToken;
    if (prev != null && !prev.isCancelled) {
      prev.cancel('Superseded by newer discovery query');
    }

    final gen = ++_generation;
    final token = CancelToken();
    _inFlightToken = token;

    if (externalCancelToken != null) {
      if (externalCancelToken.isCancelled) {
        token.cancel(externalCancelToken.cancelError?.error ?? 'Cancelled');
      } else {
        unawaited(
          externalCancelToken.whenCancel.then((err) {
            if (!token.isCancelled) {
              token.cancel(err.error ?? 'Cancelled');
            }
          }),
        );
      }
    }

    try {
      final result = await _orchestrator.execute(
        query: query,
        session: _state,
        locale: locale,
        titleSearchPolicy: titleSearchPolicy,
        cancelToken: token,
      );

      // Only commit session state if this request is still the latest run.
      if (gen == _generation && !token.isCancelled) {
        _state = result.session;
      }
      return result;
    } finally {
      if (identical(_inFlightToken, token)) {
        _inFlightToken = null;
      }
    }
  }

  /// Marks an item opened/selected by the user.
  void recordSelection(MediaIdentity identity) {
    if (_state.hasActiveSession) {
      _state = _state.recordSelectedResult(identity);
    }
  }

  /// Marks items explicitly excluded by the user (e.g. "already seen").
  void excludeIdentities(Iterable<MediaIdentity> identities) {
    if (_state.hasActiveSession) {
      _state = _state.excludeResults(identities);
    }
  }

  /// Cancels any active request and resets the session state cleanly.
  void reset() {
    _generation++;
    final prev = _inFlightToken;
    if (prev != null && !prev.isCancelled) {
      prev.cancel('Session reset');
    }
    _inFlightToken = null;
    _state = DiscoverySessionState.empty;
  }
}
