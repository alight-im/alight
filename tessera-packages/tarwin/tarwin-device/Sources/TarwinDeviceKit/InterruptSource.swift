// InterruptSource and MSI/MSI-X vector allocation (DeviceKit.md section
// 9.2). The kernel masks a delivered interrupt until `complete`; this wrapper
// pairs exactly one delivery with exactly one completion so a driver cannot
// accidentally unmask an interrupt it has not handled.

import Synchronization

public struct InterruptHandle: Equatable, Hashable, Sendable {
  public let rawValue: UInt64
  public init?(rawValue: UInt64) {
    guard rawValue != 0 else { return nil }
    self.rawValue = rawValue
  }
}

/// Interrupt moderation hint for hardware that supports it. `disabled` is the
/// only portable initial state. Coalescing requires both a nonzero time and a
/// nonzero burst limit; a partial hint is never passed to hardware because its
/// meaning depends on implementation-specific zero values.
public enum InterruptModeration: Equatable, Sendable {
  case disabled
  case coalesce(intervalNanoseconds: UInt64, maximumBurst: UInt32)

  public static func coalescing(
    intervalNanoseconds: UInt64, maximumBurst: UInt32
  ) -> InterruptModeration? {
    guard intervalNanoseconds != 0, maximumBurst != 0 else { return nil }
    return .coalesce(intervalNanoseconds: intervalNanoseconds, maximumBurst: maximumBurst)
  }
}

/// Operations on one interrupt handle. Implementations are thin kernel
/// object calls: they must not retry a completed operation, must not consume
/// device registers themselves, and must not call back into InterruptSource
/// while it holds its state lock.
public protocol InterruptSourceBackend: Sendable {
  func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError>
  func complete() -> Result<Void, DriverError>
  func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError>
}

private enum InterruptOwnershipState: Equatable, Sendable {
  case unbound
  case bound(pending: Bool)
}

public enum InterruptDelivery: Equatable, Sendable {
  /// The first pending notification since the previous complete. The driver
  /// must now handle the device and call complete.
  case pending
  /// A notification arrived while one was already pending. Because the kernel
  /// masks the interrupt after posting, this can only be a platform/protocol
  /// anomaly; it is explicit rather than silently creating a second pending
  /// completion.
  case coalesced
  /// No port binding exists, so the notification is not part of this source's
  /// protocol sequence.
  case unbound
}

/// Typed state for one wired interrupt or MSI/MSI-X vector. `noteDelivery` is
/// called by the driver's port demultiplexer for this source's key. Backend
/// operations are serialized with that state so an interrupt becoming
/// deliverable can never race the publication of the bound state.
public final class InterruptSource: Sendable {
  public let interrupt: InterruptHandle
  private let backend: any InterruptSourceBackend
  private let state: Mutex<InterruptOwnershipState>

  public init(interrupt: InterruptHandle, backend: any InterruptSourceBackend) {
    self.interrupt = interrupt
    self.backend = backend
    state = Mutex(.unbound)
  }

  /// Bind once to the driver's completion port. Rebinding is refused even
  /// after a successful bind because the pending-completion sequence belongs
  /// to the original port key.
  public func bind(port: UInt64, key: UInt64) -> Result<Void, DriverError> {
    guard port != 0 else { return .failure(.invalidRequest("interrupt port is zero")) }
    return state.withLock { owner in
      guard owner == .unbound else {
        return .failure(.invalidRequest("interrupt is already bound"))
      }
      switch backend.bind(port: port, key: key) {
      case .success:
        owner = .bound(pending: false)
        return .success(())
      case .failure(let error):
        return .failure(error)
      }
    }
  }

  /// Record the completion-port notification for this interrupt. The first
  /// notification is the one the driver handles; further notifications before
  /// `complete` violate the kernel masking contract and are reported as
  /// coalesced protocol anomalies.
  public func noteDelivery() -> InterruptDelivery {
    state.withLock { owner in
      guard case .bound(let pending) = owner else { return .unbound }
      if pending { return .coalesced }
      owner = .bound(pending: true)
      return .pending
    }
  }

  /// Complete after the driver has handled the device. Success unmasks the
  /// interrupt in the kernel. Failure leaves it pending so the driver may
  /// retry the exact completion; it is never forgotten or completed twice.
  public func complete() -> Result<Void, DriverError> {
    state.withLock { owner in
      guard case .bound(let pending) = owner else {
        return .failure(.invalidRequest("interrupt is not bound"))
      }
      guard pending else {
        return .failure(.invalidRequest("interrupt has no pending delivery"))
      }
      switch backend.complete() {
      case .success:
        owner = .bound(pending: false)
        return .success(())
      case .failure(let error):
        return .failure(error)
      }
    }
  }

  /// Apply hardware interrupt moderation. This is independent of the binding
  /// state: MSI-capable hardware may require the configuration before the
  /// vector is first enabled.
  public func setModeration(_ moderation: InterruptModeration) -> Result<Void, DriverError> {
    backend.setModeration(moderation)
  }
}

/// Backend for DeviceSlot.allocateVectors. The returned handles must already
/// be routed toward CPUs of the driver process and interrupt-remapped by the
/// platform (Tarwin.md section 18.2).
public protocol InterruptVectorBackend: Sendable {
  func allocateVectors(count: UInt32) -> Result<[InterruptHandle], DriverError>
}

/// Validate and allocate a batch of MSI/MSI-X vectors. The batch is exact:
/// 1...2048 vectors (the architectural MSI-X table maximum) and every returned
/// handle must be distinct. A malformed backend answer is refused; rollback
/// of vectors it returned is the kernel/provider's transactional allocation
/// responsibility (DV-015), not a driver-visible partial success.
public func allocateInterruptVectors(
  count: UInt32, backend: any InterruptVectorBackend
) -> Result<[InterruptHandle], DriverError> {
  guard (1...2048).contains(count) else {
    return .failure(.invalidRequest("MSI vector count outside 1...2048"))
  }
  switch backend.allocateVectors(count: count) {
  case .failure(let error):
    return .failure(error)
  case .success(let handles):
    guard handles.count == count, Set(handles).count == handles.count else {
      return .failure(.invalidRequest("interrupt backend returned malformed vector batch"))
    }
    return .success(handles)
  }
}
