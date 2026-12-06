import TarwinBlockDriver
import TarwinBlockWire
import TarwinDevice

/// A hosted media backend bound to the canonical driver-owned block ring
/// pair. Unlike `HostedBlockService`, whose endpoints are supplied one pump at
/// a time for endpoint-injection tests and custom compositions, this type owns
/// the endpoint binding for one epoch and queue through `BlockDriverRingPair`.
/// That makes the wire invariants structural: completion identity is built
/// from the decoded request by the ring owner, a full completion ring retains
/// exactly one terminal reply, and malformed records are consumed without
/// trusting their identity.
///
/// The service remains deliberately synchronous and allocation-free after
/// construction except for the hosted driver's bounded vector-list snapshot.
/// tarwind still owns locking, run-loop/wakeup policy and mapping lifetime.
/// One pump retries prior completion work before admitting new media work and
/// never starts more than one new media operation.
public struct HostedBlockRingService: ~Copyable {
  public let driver: HostedBlockDriver
  private var ring: BlockDriverRingPair

  /// Attach a fresh driver ring pair for `queue` and nonzero `epoch` behind
  /// `driver`. The mapping must remain pinned by the caller until this service
  /// is destroyed. Nil means the ring itself fails the A.4 attach contract;
  /// media geometry is already represented by the hosted driver.
  public init?(
    driver: HostedBlockDriver, queue: UInt32, epoch: UInt64, mapping: borrowing IoRingMapping
  ) {
    guard let ring = BlockDriverRingPair(queue: queue, epoch: epoch, mapping: mapping) else {
      return nil
    }
    self.driver = driver
    self.ring = ring
  }

  /// Whether a media operation finished exactly once but its completion is
  /// not yet on the wire because the kernel completion consumer was full.
  public var hasPendingCompletion: Bool { ring.hasPendingCompletion }

  /// Whether either endpoint latched terminal wire-contract evidence.
  public var isFailed: Bool { ring.isFailed }

  /// Set both ring endpoints to polling or notification-driven operation.
  public mutating func setBusy(_ value: Bool) { ring.setBusy(value) }

  /// Drain a caller-bounded batch and return the canonical ring accounting.
  /// This is the API for a hosted worker that can serve several independent
  /// requests in one scheduling turn. Unlike `pump`, it does not stop after
  /// publishing a previously retained completion; `BlockDriverRingPair` still
  /// retries that completion before admitting new media work and caps new
  /// request consumption at `budget`. All malformed-request, backpressure,
  /// notification and endpoint-fault evidence is preserved exactly rather
  /// than compressed into the single-step hosted compatibility enum.
  public mutating func drain(budget: UInt32, map: HostedBlockDriver.Map) -> BlockDriverRingDrain {
    let driver = self.driver
    return ring.drain(budget: budget) { request in
      driver.serveValidRequest(request, map: map)
    }
  }

  /// Pump at most one new request. A retained completion is retried first and
  /// returned as its own step, preserving the legacy hosted service's wakeup
  /// shape: callers can act on the completion-ring wake before doing more
  /// media work. `map` is evidence for exactly the granted range and direction
  /// requested by the driver; it is never treated as ownership of client
  /// memory.
  public mutating func pump(map: HostedBlockDriver.Map) -> HostedBlockServiceStep {
    if let pending = ring.pendingCompletion {
      let outcome = ring.publishPendingCompletion()
      let signals = HostedBlockRingSignals(
        requestPeer: outcome.notifyRequestPeer, completionPeer: outcome.notifyCompletionPeer)
      if outcome.completions == 1 { return .completed(pending, signals: signals) }
      if case .endpointFault = outcome.stop { return .ringFailure }
      return .completionBackpressure(pending, signals: signals)
    }

    var servedCompletion: BlockCompletion?
    let driver = self.driver
    let outcome = ring.drain(budget: 1) { request in
      let status = driver.serveValidRequest(request, map: map)
      let completion = BlockCompletion(
        id: request.id, epoch: request.epoch, queue: request.queue, status: status)
      servedCompletion = completion
      return status
    }
    let signals = HostedBlockRingSignals(
      requestPeer: outcome.notifyRequestPeer, completionPeer: outcome.notifyCompletionPeer)

    if case .endpointFault = outcome.stop { return .ringFailure }
    if outcome.malformed != 0 { return .malformedRequest(signals: signals) }
    if let completion = servedCompletion {
      if outcome.hasPendingCompletion {
        return .completionBackpressure(completion, signals: signals)
      }
      return .completed(completion, signals: signals)
    }
    if outcome.requests == 0, outcome.completions == 0, outcome.stop == .idle { return .idle }
    return .ringFailure
  }
}
