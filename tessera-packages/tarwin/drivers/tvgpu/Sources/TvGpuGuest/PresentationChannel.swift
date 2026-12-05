public enum TvGpuCompletionPoll: Equatable {
  case empty
  case completed
  case rejected
}

/// One consumed completion with the exact frame it concerns.
public enum TvGpuCompletionEvent: Equatable {
  case empty
  case rendered(MetalSurfaceCommand)
  case released(MetalSurfaceCommand)
  case failed(MetalSurfaceCommand)
  case rejected
}

/// One bound presentation lane using the shared-memory transport. The lane
/// remains the serial and ownership authority; the rings are only a copied
/// transport. Scratch memory is caller-owned, used only for the duration of
/// one copy, and must not overlap ring storage. Keeping it outside this type
/// lets an Embedded driver preallocate all memory before the channel is
/// published and keeps submission and completion polling allocation-free.
public struct TvGpuPresentationChannel: ~Copyable {
  private var lane: MetalPresentationLane
  private var endpoint: TvGpuGuestEndpoint
  private let commandScratch: UnsafeMutableRawBufferPointer
  private let receiptScratch: UnsafeMutableRawBufferPointer

  public init?(
    grant: MosaicGrant,
    endpoint: consuming TvGpuGuestEndpoint,
    commandScratch: UnsafeMutableRawBufferPointer,
    receiptScratch: UnsafeMutableRawBufferPointer
  ) {
    guard commandScratch.count == TvGpuTransportLayout.commandSlotBytes,
      receiptScratch.count == TvGpuTransportLayout.receiptSlotBytes,
      commandScratch.baseAddress != nil, receiptScratch.baseAddress != nil,
      endpoint.negotiation.binds(grant: grant)
    else { return nil }
    lane = MetalPresentationLane(grant)
    self.endpoint = endpoint
    self.commandScratch = commandScratch
    self.receiptScratch = receiptScratch
  }

  public var reusable: Bool { lane.reusable }
  public var outstanding: MetalSurfaceCommand? { lane.outstanding }
  public var isRetired: Bool { lane.isRetired }

  /// Bind submission to a fresh surface registration of this same transport
  /// lane. The rings and monotonic serial state survive; rebind is refused
  /// while an old-registration frame is outstanding or when the registration
  /// does not belong to this endpoint's client, context and lane epoch.
  @discardableResult
  public mutating func rebindSurface(grant: MosaicGrant) -> Bool {
    guard endpoint.negotiation.binds(grant: grant) else { return false }
    return lane.rebind(grant: grant)
  }

  /// Encode one frame into private scratch, copy it to the command ring and
  /// admit it only when the ring accepted the copy. A full ring is definite
  /// non-submission; serial gaps are permitted by the wire contract.
  public mutating func present(
    by client: UInt64,
    epoch: UInt64,
    now: UInt64,
    deadline: UInt64,
    operation: MetalSurfaceOp,
    canRead: (UInt64) -> Bool
  ) -> MetalSurfaceCommand? {
    lane.present(
      by: client, epoch: epoch, now: now, deadline: deadline, operation: operation,
      into: commandScratch, canRead: canRead
    ) { bytes in
      switch endpoint.submitCommand(bytes) {
      case .written: return .accepted
      case .full: return .notSubmitted
      case .malformed, .violation:
        // An overlapping scratch binding or corrupt shared positions cannot
        // become valid later. Conservatively quarantine the serial lane while
        // retaining the ticket for resource drain.
        return .indeterminate
      }
    }
  }

  /// Present and ring the exact caller-bound doorbell only when the command
  /// was copied and release-published. Definite non-submission and transport
  /// corruption produce no edge. The hook supplies the platform's exact
  /// granted-range write; this method provides only the post-publication order.
  public mutating func present<D: TvGpuDoorbellHook & ~Copyable>(
    by client: UInt64,
    epoch: UInt64,
    now: UInt64,
    deadline: UInt64,
    operation: MetalSurfaceOp,
    canRead: (UInt64) -> Bool,
    doorbell: inout D
  ) -> MetalSurfaceCommand? {
    let command = present(
      by: client, epoch: epoch, now: now, deadline: deadline, operation: operation,
      canRead: canRead)
    if command != nil { doorbell.ring() }
    return command
  }

  /// Consume at most one completion slot and report which ownership
  /// transition of which exact frame it was. GPU completion (`rendered`)
  /// hands the frame to the compositor; only `released` makes the surface
  /// reusable. A malformed or nonmatching authenticated receipt is not left
  /// in the ring to be retried forever. It is a transport violation:
  /// quarantine the lane while retaining the exact outstanding frame for
  /// resource drain rather than guessing at missing fields.
  public mutating func pollEvent() -> TvGpuCompletionEvent {
    switch endpoint.pollReceipt(into: receiptScratch) {
    case .empty: return .empty
    case .malformed, .violation:
      lane.revoke()
      return .rejected
    case .copied: break
    }
    let bytes = UnsafeRawBufferPointer(
      start: receiptScratch.baseAddress, count: receiptScratch.count)
    guard let frame = lane.outstanding, let receipt = MosaicReceipt(slotBuffer: bytes),
      lane.completeSlot(bytes)
    else {
      lane.revoke()
      return .rejected
    }
    switch receipt.phase {
    case .rendered: return .rendered(frame)
    case .released: return .released(frame)
    case .failed: return .failed(frame)
    }
  }

  /// Consume at most one completion slot without distinguishing the phase.
  public mutating func pollCompletion() -> TvGpuCompletionPoll {
    switch pollEvent() {
    case .empty: return .empty
    case .rejected: return .rejected
    case .rendered, .released, .failed: return .completed
    }
  }

  /// Teardown owns outstanding resources until GPU, CPU and scanout access
  /// have all drained. No further command may use this epoch.
  public mutating func revoke() {
    lane.revoke()
  }
}
