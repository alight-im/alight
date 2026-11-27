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
}
