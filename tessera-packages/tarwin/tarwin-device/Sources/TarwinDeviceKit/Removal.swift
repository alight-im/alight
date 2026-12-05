// Removal and hot-unplug sequencing (DeviceKit.md section 8.7). Pure
// sequencing logic: the manager shell performs driver calls, kernel removal
// completion and registry mutation in the order this script prescribes.

/// One driver-lifecycle operation in provider-plane removal order.
public enum RemovalStep: Equatable, Sendable {
  /// Orderly removal only: ask the driver to quiesce and release its client
  /// sessions before the device disappears.
  case prepareForRemoval(node: UInt64)
  /// Stop the driver with `StopReason.removed`. Surprise removal reaches this
  /// step directly; orderly removal reaches it after every prepare phase.
  case stopRemoved(node: UInt64)
}

extension DeviceKitRegistry {
  /// Section 8.7 removal order. The provider plane is always leaf-to-root.
  /// Orderly removal is two phases — every `prepareForRemoval` leaf-to-root,
  /// then every `stop(.Removed)` in the same order — so no provider is
  /// prepared while its children still depend on it, and no child is left
  /// running after its provider has stopped. Surprise removal skips
  /// `prepareForRemoval` entirely; the kernel independently completes
  /// outstanding requests with `DeviceRemoved` before the manager executes
  /// these stops (DV-020).
  public func removalScript(root: UInt64, ordering: RemovalOrdering) -> [RemovalStep] {
    let order = removalOrder(root: root)
    guard !order.isEmpty else { return [] }
    switch ordering {
    case .orderly:
      return order.map { .prepareForRemoval(node: $0) }
        + order.map { .stopRemoved(node: $0) }
    case .surprise:
      return order.map { .stopRemoved(node: $0) }
    }
  }
}


/// One exact asynchronous driver call issued by removal execution. The
/// generation distinguishes a retried transport attempt from every earlier
/// answer for the same step; it is never caller-chosen.
public struct RemovalDriverCall: Equatable, Sendable {
  public let generation: UInt64
  public let step: RemovalStep

  public init(generation: UInt64, step: RemovalStep) {
    self.generation = generation
    self.step = step
  }

  public var node: UInt64 {
    switch step {
    case .prepareForRemoval(let node), .stopRemoved(let node): return node
    }
  }
}

/// A driver answer that did not complete its removal step. Removal has no
/// cancel or unprepare operation in section 8.7, so neither a preparation
/// failure nor a stop failure vetoes the hardware removal: the exact node,
/// operation and bounded error are recorded and the script proceeds rather
/// than leaving part of the provider plane quiesced or served forever. The
/// shell uses these records for diagnostics and its process-death policy.
public struct HardwareRemovalFailure: Equatable, Sendable {
  public let step: RemovalStep
  public let error: DriverError

  public init(step: RemovalStep, error: DriverError) {
    self.step = step
    self.error = error
  }
}

public enum RemovalCompletionRejection: Equatable, Sendable {
  /// An answer to an older transport attempt of the current step.
  case staleCall
  /// An answer for no outstanding call of this execution.
  case unknownCall
}

public enum RemovalAdvance: Equatable, Sendable {
  case rejected(RemovalCompletionRejection)
  case issued(RemovalDriverCall)
  case finished
}

/// Serialized execution of one `HardwareRemovalPlan`. The plan already has
/// section 8.7's two-phase leaf-to-root order; this value makes its
/// asynchronous ownership exact. At most one driver call is outstanding,
/// each transport retry receives a fresh generation, only the exact current
/// generation may complete a step, and an empty or completed script never
/// mints more work. Executions of independent subtrees may run concurrently;
/// nodes inside one subtree may not.
public struct HardwareRemovalExecution: Equatable, Sendable {
  public let root: UInt64
  public let ordering: RemovalOrdering
  private var steps: [RemovalStep]
  private var nextIndex = 0
  private var nextGeneration: UInt64 = 0
  public private(set) var current: RemovalDriverCall?
  public private(set) var completedCount = 0
  public private(set) var failures: [HardwareRemovalFailure] = []

  public init(plan: HardwareRemovalPlan) {
    root = plan.root
    ordering = plan.ordering
    steps = plan.script
  }

  public var finished: Bool {
    current == nil && nextIndex == steps.count
  }

  private static func bounded(_ text: String) -> String {
    text.count > 256 ? String(text.prefix(256)) : text
  }

  private static func bounded(_ error: DriverError) -> DriverError {
    switch error {
    case .deviceNotResponding, .deviceRemoved, .outOfMemory: return error
    case .firmwareMissing(let text): return .firmwareMissing(bounded(text))
    case .firmwareRejected(let text): return .firmwareRejected(bounded(text))
    case .unsupported(let text): return .unsupported(bounded(text))
    case .invalidRequest(let text): return .invalidRequest(bounded(text))
    case .hardware(let code, let text): return .hardware(code, bounded(text))
    }
  }

  private mutating func issue() -> RemovalDriverCall? {
    guard current == nil, nextIndex < steps.count else { return nil }
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    let call = RemovalDriverCall(generation: nextGeneration, step: steps[nextIndex])
    nextIndex += 1
    current = call
    return call
  }

  /// Start the script, or answer the call already outstanding. Idempotent:
  /// the shell can call it after a crash of its own bookkeeping without
  /// issuing a second overlapping driver operation.
  public mutating func start() -> RemovalDriverCall? {
    current ?? issue()
  }

  /// Retry the current step after the transport lost the call before any
  /// answer could have been generated. The fresh generation makes a late
  /// answer to the lost attempt stale instead of ambiguous. A driver-visible
  /// `Result` is not a transport loss and is completed normally.
  public mutating func retryCurrent() -> RemovalDriverCall? {
    guard let outstanding = current else { return nil }
    nextGeneration &+= 1
    if nextGeneration == 0 { nextGeneration = 1 }
    let retry = RemovalDriverCall(generation: nextGeneration, step: outstanding.step)
    current = retry
    return retry
  }

  /// Complete the exact outstanding call. Successful and failed driver
  /// answers both end that step: failure is owned in `failures`, never
  /// silently retried as a different logical operation, and never blocks
  /// the mandatory removal order. A stale or foreign answer changes nothing.
  public mutating func complete(
    _ call: RemovalDriverCall, result: Result<Void, DriverError>
  ) -> RemovalAdvance {
    guard let outstanding = current else { return .rejected(.unknownCall) }
    guard call == outstanding else {
      if call.step == outstanding.step, call.generation < outstanding.generation {
        return .rejected(.staleCall)
      }
      return .rejected(.unknownCall)
    }
    if case .failure(let error) = result {
      failures.append(HardwareRemovalFailure(step: call.step, error: Self.bounded(error)))
    }
    completedCount += 1
    current = nil
    guard let next = issue() else { return .finished }
    return .issued(next)
  }
}
