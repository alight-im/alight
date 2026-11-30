/// §19.6 kernel-side driver-restart sequencer.
///
/// The data-path implementations own the requests themselves: the block
/// layer keeps its tickets ordered and replayable, and the network stack
/// keeps transmit queues. This sequencer owns the kernel ordering boundary
/// around them. Every platform method must be idempotent: returning false
/// means completion is uncertain, nothing is forgotten, and the same method
/// is retried before the machine advances.
public protocol DriverRestartPlatform: ~Copyable {
  /// Capture or convert every request already issued to the dying instance.
  /// New requests may remain queued behind them; none may complete with an
  /// error merely because the driver failed.
  mutating func preserveOutstandingRequests() -> Bool
  mutating func quiesceInterrupts() -> Bool
  mutating func revokeMmio() -> Bool
  mutating func retireDma() -> Bool
  mutating func resetDevice() -> Bool
  /// Resubmit the preserved block work in its original order. The method is
  /// called again after an uncertain result, so replay issuance itself must
  /// be idempotent at the logical block request identifier.
  mutating func replayBlockRequests() -> Bool
  /// Re-enable kept network transmit queues. TCP-owned in-flight loss is
  /// recovered by TCP retransmission, never by failing the endpoint here.
  mutating func resumeNetworkQueues() -> Bool
  /// Report the discontinuity once to user-space stream clients.
  mutating func signalStreamOverrun() -> Bool
  /// Complete every pending operation with DeviceRemoved. This must be
  /// infallible once the kernel has declared the device gone.
  mutating func completeDeviceRemoved()
}

public enum DriverFailure: Equatable {
  case terminated
  case hung
  /// The IOMMU reported DMA outside the device's domain. TARWIN-D0003 is
  /// the diagnostic for the restart; there is no narrower penalty because a
  /// requester that escaped its driver protocol can no longer be trusted.
  case dmaFault
}

/// Device-area diagnostics of Tarwin.md §35. The trace/logging composition
/// turns these values into its binary event records; this package does not
/// allocate strings or depend on a logger in the device hot path.
public enum DeviceDiagnosticCode: UInt16, Equatable {
  case deviceWithoutIommuCoverage = 1
  case driverRestart = 2
  case dmaFault = 3
}

public struct DeviceDiagnostic: Equatable {
  public let code: DeviceDiagnosticCode
  public let group: UInt64
  public let epoch: UInt64
  /// The registry node the event is about. A coverage refusal has no group
  /// or epoch — the node is the event's whole identity — so both are zero
  /// there and this carries the boot-local node identifier instead.
  public let node: UInt64
  public let failure: DriverFailure?

  public init(
    code: DeviceDiagnosticCode, group: UInt64, epoch: UInt64, node: UInt64 = 0,
    failure: DriverFailure? = nil
  ) {
    self.code = code
    self.group = group
    self.epoch = epoch
    self.node = node
    self.failure = failure
  }

  /// The same event attributed to `node` (zero keeps the attribution it
  /// already has). The restart coordinators key their events by group and
  /// epoch; the table that knows the node attaches it where it reports.
  public func withNode(_ node: UInt64) -> DeviceDiagnostic {
    guard node != 0, self.node == 0 else { return self }
    return DeviceDiagnostic(
      code: code, group: group, epoch: epoch, node: node, failure: failure)
  }
}

public enum DeviceRestartBudget: Equatable {
  case storage
  case network
  case display
  case audio
  case input
  case other(UInt64)

  public var milliseconds: UInt64 {
    switch self {
    case .storage: 500
    case .network: 1_000
    case .display: 250
    case .audio, .input: 100
    case .other(let milliseconds): milliseconds
    }
  }
}

public enum DeviceStopStep: UInt8, Equatable {
  case preserveRequests = 1
  case interrupts
  case mmio
  case dma
  case reset
}

public enum DeviceResumeStep: UInt8, Equatable {
  case block = 1
  case network
  case streamGap
}

public enum DeviceRestartPhase: Equatable {
  case running
  case stopping(DeviceStopStep)
  case awaitingReplacement
  case resuming(DeviceResumeStep)
  case removed
}

public struct DeviceRestartReport: Equatable {
  public let failure: DriverFailure
  public let startedAt: UInt64
  public let resumedAt: UInt64
  public let elapsedMilliseconds: UInt64
  public let missedBudget: Bool

  public init(
    failure: DriverFailure, startedAt: UInt64, resumedAt: UInt64,
    elapsedMilliseconds: UInt64, missedBudget: Bool
  ) {
    self.failure = failure
    self.startedAt = startedAt
    self.resumedAt = resumedAt
    self.elapsedMilliseconds = elapsedMilliseconds
    self.missedBudget = missedBudget
  }
}

/// One serialized coordinator per device or inseparable IOMMU group.
///
/// The group identity never changes across replacement instances. The slot
/// epoch strictly increases, so a stale driver, an old interrupt binding or
/// a stale DMA lease cannot be mistaken for the replacement. A replacement is
/// never accepted before teardown finishes; an uncertain teardown step stays
/// occupied and is retried rather than being reset or reassigned optimistically.
public struct DeviceRestartCoordinator: Equatable {
  public let group: UInt64
  public let budget: DeviceRestartBudget
  public private(set) var epoch: UInt64
  public private(set) var phase: DeviceRestartPhase = .running
  public private(set) var restartCount: UInt32 = 0
  private var failure: DriverFailure?
  private var startedAt: UInt64 = 0

  public init?(group: UInt64, epoch: UInt64, budget: DeviceRestartBudget) {
    guard group != 0, epoch != 0 else { return nil }
    self.group = group
    self.epoch = epoch
    self.budget = budget
  }

  /// Begin the kernel part of a transparent restart. If teardown work cannot
  /// finish synchronously, call `advanceStop` again; it resumes at the first
  /// uncertain step rather than repeating a completed destructive operation.
  /// `through` is the last teardown step this call may run: an owner whose
  /// teardown is sequenced by the registry (one call per step) passes the
  /// step it was asked for, and the answer is then whether teardown has
  /// passed that step.
  @discardableResult
  public mutating func begin<P: DriverRestartPlatform & ~Copyable>(
    failure: DriverFailure, at now: UInt64, through limit: DeviceStopStep = .reset,
    platform: inout P, reportDiagnostic: (DeviceDiagnostic) -> Void = { _ in }
  ) -> Bool {
    switch phase {
    case .running: startedAt = now
    // The replacement failed before the data paths were moving again: what
    // it was already given is captured afresh and the downtime is still
    // counted from the first failure.
    case .resuming: break
    default: return false
    }
    self.failure = failure
    phase = .stopping(.preserveRequests)
    reportDiagnostic(
      DeviceDiagnostic(
        code: failure == .dmaFault ? .dmaFault : .driverRestart,
        group: group, epoch: epoch, failure: failure))
    return advanceStop(through: limit, platform: &platform)
  }

  /// Advance teardown as far as the platform can prove. `false` means the
  /// device remains fenced and the same instance must be retried later.
  /// With `through`, teardown runs no further than that step and the answer
  /// is whether it has passed it.
  @discardableResult
  public mutating func advanceStop<P: DriverRestartPlatform & ~Copyable>(
    through limit: DeviceStopStep = .reset, platform: inout P
  ) -> Bool {
    while true {
      guard case .stopping(let step) = phase else { return phase == .awaitingReplacement }
      guard step.rawValue <= limit.rawValue else { return true }
      let complete: Bool
      switch step {
      case .preserveRequests:
        complete = platform.preserveOutstandingRequests()
      case .interrupts:
        complete = platform.quiesceInterrupts()
      case .mmio:
        complete = platform.revokeMmio()
      case .dma:
        complete = platform.retireDma()
      case .reset:
        complete = platform.resetDevice()
      }
      guard complete else { return false }
      switch step {
      case .preserveRequests: phase = .stopping(.interrupts)
      case .interrupts: phase = .stopping(.mmio)
      case .mmio: phase = .stopping(.dma)
      case .dma: phase = .stopping(.reset)
      case .reset: phase = .awaitingReplacement
      }
    }
  }

  /// Grant the same group to the replacement and resume kernel data paths.
  /// Block ordering is restored before network queues are re-enabled, and the
  /// stream gap is reported only after both kernel data paths are moving.
  /// A nil result means the grant was stale, for another group, premature, or
  /// resume completion remained uncertain.
  public mutating func resume<P: DriverRestartPlatform & ~Copyable>(
    group: UInt64, epoch: UInt64, at now: UInt64, platform: inout P
  ) -> DeviceRestartReport? {
    if phase == .awaitingReplacement {
      guard group == self.group, epoch > self.epoch, failure != nil else { return nil }
      phase = .resuming(.block)
      self.epoch = epoch
    } else {
      guard case .resuming = phase, group == self.group, epoch == self.epoch,
        failure != nil
      else { return nil }
    }

    while true {
      guard case .resuming(let step) = phase else { break }
      let complete: Bool
      switch step {
      case .block:
        complete = platform.replayBlockRequests()
      case .network:
        complete = platform.resumeNetworkQueues()
      case .streamGap:
        complete = platform.signalStreamOverrun()
      }
      guard complete else { return nil }
      switch step {
      case .block: phase = .resuming(.network)
      case .network: phase = .resuming(.streamGap)
      case .streamGap: phase = .running
      }
    }

    guard phase == .running, let failure else { return nil }
    let elapsed = now >= startedAt ? now - startedAt : UInt64.max
    let report = DeviceRestartReport(
      failure: failure, startedAt: startedAt, resumedAt: now,
      elapsedMilliseconds: elapsed, missedBudget: elapsed > budget.milliseconds)
    restartCount &+= 1
    self.failure = nil
    return report
  }

  /// The device is gone. Outstanding block, network and stream operations are
  /// terminated with DeviceRemoved; they are never left queued for a slot that
  /// cannot return. Platform device operations are best-effort here because a
  /// surprise-removed device may no longer acknowledge control transactions.
  public mutating func remove<P: DriverRestartPlatform & ~Copyable>(platform: inout P) {
    guard phase != .removed else { return }
    _ = platform.preserveOutstandingRequests()
    _ = platform.quiesceInterrupts()
    _ = platform.revokeMmio()
    _ = platform.retireDma()
    platform.completeDeviceRemoved()
    failure = nil
    phase = .removed
  }

  /// A replacement grant is admissible only after the device is quiesced and
  /// reset, only for the same isolation group, and only with a fresh epoch.
  public func admitsReplacement(group: UInt64, epoch: UInt64) -> Bool {
    phase == .awaitingReplacement && group == self.group && epoch > self.epoch
  }
}
