import TarwinCallKernel
import TarwinObject

/// Scheduler and I/O projection of a process standing. These are exactly the
/// fields those consumers use; memory pressure and frozen-memory state are
/// applied by the registry before publication.
public struct LifecycleProcessPolicy: Equatable, Sendable {
  public let ioRank: UInt8
  public let cpuShare: UInt32
  public let maxQos: UInt8
  public let frozen: Bool

  public init(ioRank: UInt8, cpuShare: UInt32, maxQos: UInt8, frozen: Bool) {
    self.ioRank = ioRank
    self.cpuShare = cpuShare
    self.maxQos = maxQos
    self.frozen = frozen
  }

  public init(standing: ProcessStanding) {
    self.init(
      ioRank: standing.ioRank, cpuShare: standing.cpuShare, maxQos: standing.maxQos,
      frozen: standing.gate == .frozen)
  }
}

public protocol LifecyclePolicyConsumer {
  @_semantics("tarwin.context.any")
  mutating func apply(_ policy: LifecycleProcessPolicy, process: UInt64)
  @_semantics("tarwin.context.any")
  mutating func remove(process: UInt64)
}

extension TaskLifecycleRegistry {
  /// Apply the current task-space standing after a kick, then publish the
  /// scheduler/I/O projection if that standing changed it.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func synchronizeStanding<Consumer: LifecyclePolicyConsumer>(
    of process: UnsafeMutablePointer<ProcessCallState>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>, consumer: inout Consumer
  ) -> LifecycleStandingApplication? {
    guard let application = unsafe synchronizeStanding(of: process, tasks: tasks) else { return nil }
    if application.schedulingOrIOChanged || application.previous == nil {
      consumer.apply(LifecycleProcessPolicy(standing: application.current), process: application.process)
    }
    return application
  }

  /// Drain queued standing synchronizations and publish their scheduler/I/O
  /// projections. Publication happens only after the memory-pressure band and
  /// frozen-memory mark were accepted for the same standing, so consumers
  /// never run ahead of the memory state their policy implies.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func drainStandingKicks<Consumer: LifecyclePolicyConsumer>(
    tasks: UnsafeMutablePointer<KernelTaskSpace>, maximum: Int, consumer: inout Consumer
  ) -> LifecycleStandingDrain {
    var result = LifecycleStandingDrain()
    while result.popped < maximum {
      guard let kick = unsafe takeStandingKick() else { break }
      result.popped += 1
      guard let standing = unsafe tasks.pointee.standing(of: kick.process) else {
        result.missing += 1
        continue
      }
      guard let application = unsafe applyStanding(standing, of: kick.token) else {
        result.missing += 1
        continue
      }
      result.applied += 1
      if application.schedulingOrIOChanged || application.previous == nil {
        consumer.apply(
          LifecycleProcessPolicy(standing: application.current), process: application.process)
      }
    }
    result.remaining = hasStandingKicks()
    return result
  }

  /// Apply memory state first, then publish the scheduler/I/O projection. A
  /// retired process publishes nothing: a stale kick must not resurrect
  /// policy for a koid generation that no longer exists.
  @_semantics("tarwin.context.sleepable")
  @discardableResult
  public mutating func applyStanding<Consumer: LifecyclePolicyConsumer>(
    _ standing: ProcessStanding, of token: LifecycleProcessToken, consumer: inout Consumer
  ) -> LifecycleStandingApplication? {
    guard let application = applyStanding(standing, of: token) else { return nil }
    if application.schedulingOrIOChanged || application.previous == nil {
      consumer.apply(LifecycleProcessPolicy(standing: application.current), process: application.process)
    }
    return application
  }

  /// Remove scheduler/I/O policy only after lifecycle teardown accepts this
  /// generation. Duplicate termination cannot remove a future occupant's
  /// policy.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated<Consumer: LifecyclePolicyConsumer>(
    _ token: LifecycleProcessToken, consumer: inout Consumer
  ) -> Bool {
    gate.lock()
    let live = isLive(token)
    let process = live ? unsafe records[token.slot].koid : 0
    gate.unlock()
    guard live, terminated(token) else { return false }
    consumer.remove(process: process)
    return true
  }

  /// The process-pointer form used at `CallMachine.terminated(process:)`.
  /// Policy removal is generation-checked by the registry teardown itself;
  /// a repeated callback cannot remove a future process's projection.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func terminated<Consumer: LifecyclePolicyConsumer>(
    process: UnsafeMutablePointer<ProcessCallState>, consumer: inout Consumer
  ) -> Bool {
    guard let token = unsafe token(ofProcess: process) else { return false }
    return terminated(token, consumer: &consumer)
  }
}
