import TarwinBlockWire
import TarwinIPC

/// Notification obligations created by one ring step. `requestPeer` means the
/// request producer had declared itself idle when this pump published the
/// space it consumed; `completionPeer` means the completion consumer was idle
/// when a completion was published. tarwind owns how those wakes are sent.
public struct HostedBlockRingSignals: Equatable {
  public let requestPeer: Bool
  public let completionPeer: Bool

  public init(requestPeer: Bool, completionPeer: Bool) {
    self.requestPeer = requestPeer
    self.completionPeer = completionPeer
  }
}

/// The result of one hosted service pump. A malformed request has no trusted
/// identity to complete and is a driver-protocol fault for the composition;
/// ring failure means the peer or endpoint roles no longer satisfy A.4.
public enum HostedBlockServiceStep {
  case idle
  case completed(BlockCompletion, signals: HostedBlockRingSignals)
  case completionBackpressure(BlockCompletion, signals: HostedBlockRingSignals)
  case malformedRequest(signals: HostedBlockRingSignals)
  case ringFailure
}

/// One synchronous hosted disk worker behind a Tarwin A.4 block ring pair.
/// The worker pops one private request record, validates and serves it, then
/// publishes exactly one completion. If the completion ring is full after the
/// media operation finished, the completion is retained inside the worker and
/// retried before any further request is popped, so backpressure cannot drop
/// or duplicate a terminal reply.
///
/// The service is deliberately small: tarwind owns the ring mapping, DMA-pin
/// lookup, locking and notification policy. `map` is the same evidence hook
/// as `HostedBlockDriver.serve`: it turns a granted wire range, including the
/// vector list, into pinned host memory for exactly that direction, or nil.
public final class HostedBlockService: @unchecked Sendable {
  public let driver: HostedBlockDriver
  private var pendingCompletion: BlockCompletion?

  public init(driver: HostedBlockDriver) {
    self.driver = driver
  }

  /// Poll at most one request. The caller serializes the consumer endpoint
  /// and this service; the completion producer remains its own serialized
  /// endpoint. A retained completion is retried first, even when more
  /// requests are already available. The returned signals preserve both ring
  /// wake obligations: consuming a full request ring can wake its producer at
  /// the same time as publishing a completion can wake its consumer.
  public func pump(
    epoch: UInt64, queue: UInt32,
    requests: inout RingEndpoint, replies: inout RingEndpoint,
    map: HostedBlockDriver.Map
  ) -> HostedBlockServiceStep {
    if let pending = pendingCompletion {
      switch replies.push(pending.record()) {
      case .transferred(let notifyPeer):
        pendingCompletion = nil
        return .completed(
          pending, signals: HostedBlockRingSignals(requestPeer: false, completionPeer: notifyPeer))
      case .wait:
        return .completionBackpressure(
          pending, signals: HostedBlockRingSignals(requestPeer: false, completionPeer: false))
      case .wrongSide, .invalidPeer, .exhausted:
        return .ringFailure
      }
    }

    var record = RingRecord()
    let requestSignal: Bool
    switch requests.pop(into: &record) {
    case .transferred(let notifyPeer):
      requestSignal = notifyPeer
    case .wait:
      return .idle
    case .wrongSide, .invalidPeer, .exhausted:
      return .ringFailure
    }

    guard let completion = driver.serveRecord(
      record, epoch: epoch, queue: queue, map: map)
    else {
      return .malformedRequest(
        signals: HostedBlockRingSignals(requestPeer: requestSignal, completionPeer: false))
    }
    switch replies.push(completion.record()) {
    case .transferred(let notifyPeer):
      return .completed(
        completion,
        signals: HostedBlockRingSignals(requestPeer: requestSignal, completionPeer: notifyPeer))
    case .wait:
      pendingCompletion = completion
      return .completionBackpressure(
        completion,
        signals: HostedBlockRingSignals(requestPeer: requestSignal, completionPeer: false))
    case .wrongSide, .invalidPeer, .exhausted:
      return .ringFailure
    }
  }
}
