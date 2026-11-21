/// Platform evidence for one paravirtual queue teardown. Each method is a
/// serialized, idempotent poll of one exact step: true means the step is
/// definitely complete and need never be retried; false means it is not yet
/// complete. A hook must never report completion merely because a request was
/// issued. The portable state machine supplies ordering and exactly-once
/// advancement; the platform supplies the MMIO, interrupt, consumption,
/// coherence, scanout and lifetime mechanisms themselves.
public protocol TvGpuQueueTeardownHooks: ~Copyable {
  mutating func stopDoorbells() -> Bool
  mutating func stopInterrupts() -> Bool
  mutating func stopDeviceConsumption() -> Bool
  mutating func drainGpuAccess() -> Bool
  mutating func drainCpuAccess() -> Bool
  mutating func drainScanoutAccess() -> Bool
  mutating func invalidateMappings() -> Bool
  mutating func releaseMemory() -> Bool
}

/// Exact teardown stage. The order is normative composition, not a hint:
/// notifications and consumption stop before access drain, every access drain
/// finishes before mapping invalidation, and memory release is last.
public enum TvGpuQueueTeardownStage: Equatable {
  case doorbells
  case interrupts
  case deviceConsumption
  case gpuAccess
  case cpuAccess
  case scanoutAccess
  case mappings
  case memory
}

public enum TvGpuQueueTeardownPoll: Equatable {
  case pending(TvGpuQueueTeardownStage)
  case complete
}

/// Allocation-free queue teardown sequencer. Construction is the start of
/// teardown: the caller must already have quarantined the queue from new
/// clients. `poll` advances through contiguously complete evidence but never
/// skips a stage, repeats one that succeeded, or exposes completion before the
/// memory-release hook succeeds. The same state machine covers unplug,
/// restart and ordinary queue destruction; only the hook behavior differs.
public struct TvGpuQueueTeardown: ~Copyable {
  private enum State: UInt8 {
    case doorbells
    case interrupts
    case deviceConsumption
    case gpuAccess
    case cpuAccess
    case scanoutAccess
    case mappings
    case memory
    case complete
  }

  private var state: State = .doorbells

  public init() {}

  public var isComplete: Bool { state == .complete }

  /// Poll or drive the current step. A false hook result leaves the exact
  /// stage in place for a later retry. A true result is latched by this
  /// object, so a transient hook cannot be asked to repeat an irreversible
  /// detach, invalidation or release after it has already reported success.
  public mutating func poll<H: TvGpuQueueTeardownHooks & ~Copyable>(
    hooks: inout H
  ) -> TvGpuQueueTeardownPoll {
    var progressed = true
    while progressed {
      progressed = false
      switch state {
      case .doorbells:
        if hooks.stopDoorbells() {
          state = .interrupts
          progressed = true
        }
      case .interrupts:
        if hooks.stopInterrupts() {
          state = .deviceConsumption
          progressed = true
        }
      case .deviceConsumption:
        if hooks.stopDeviceConsumption() {
          state = .gpuAccess
          progressed = true
        }
      case .gpuAccess:
        if hooks.drainGpuAccess() {
          state = .cpuAccess
          progressed = true
        }
      case .cpuAccess:
        if hooks.drainCpuAccess() {
          state = .scanoutAccess
          progressed = true
        }
      case .scanoutAccess:
        if hooks.drainScanoutAccess() {
          state = .mappings
          progressed = true
        }
      case .mappings:
        if hooks.invalidateMappings() {
          state = .memory
          progressed = true
        }
      case .memory:
        if hooks.releaseMemory() {
          state = .complete
          progressed = true
        }
      case .complete:
        break
      }
    }
    if state == .complete { return .complete }
    return .pending(stage)
  }

  private var stage: TvGpuQueueTeardownStage {
    switch state {
    case .doorbells: return .doorbells
    case .interrupts: return .interrupts
    case .deviceConsumption: return .deviceConsumption
    case .gpuAccess: return .gpuAccess
    case .cpuAccess: return .cpuAccess
    case .scanoutAccess: return .scanoutAccess
    case .mappings: return .mappings
    case .memory: return .memory
    case .complete: return .memory
    }
  }
}
