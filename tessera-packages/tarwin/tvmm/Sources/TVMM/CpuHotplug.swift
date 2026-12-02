// §24.4 CPU hot-plug. The controller is serialized with the machine's device
// loop. Callbacks are definite: false means the callback committed nothing;
// once a callback returns true the controller owns the resulting transition.
public enum CpuHotplugPhase {
  case absent  // no vCPU backing and no firmware visibility
  case present  // backing exists and firmware may see the CPU, but it is offline
  case online  // the guest may run on it
  case removing  // quiesced, but still firmware-visible; cancellation is possible
  case withdrawn  // quiesced and firmware-hidden; backing remains allocated
  case quarantined  // backing lifetime is uncertain; the index is never reused
}

public struct CpuHotplugController {
  public let limit: Int
  public let hostCount: Int
  public let epoch: UInt64
  public private(set) var onlineCount: Int
  private var phases: [CpuHotplugPhase]

  public init?(limit: Int, hostCount: Int, bootCpus: Int, epoch: UInt64) {
    guard limit > 0, limit <= 512, hostCount > 0, limit <= hostCount,
      bootCpus > 0, bootCpus <= limit
    else { return nil }
    self.limit = limit
    self.hostCount = hostCount
    self.epoch = epoch
    phases = [CpuHotplugPhase](repeating: .absent, count: limit)
    for index in 0..<bootCpus { phases[index] = .online }
    onlineCount = bootCpus
  }

  public func phase(_ index: Int) -> CpuHotplugPhase? {
    phases.indices.contains(index) ? phases[index] : nil
  }

  private func usable(_ index: Int, _ generation: UInt64) -> Bool {
    generation == epoch && phases.indices.contains(index) && phases[index] != .quarantined
  }

  /// Create backing first, then publish firmware visibility. If publication
  /// fails the backing is destroyed before the index becomes reusable; when
  /// destruction itself fails the index is quarantined rather than risking a
  /// second owner for the same vCPU state.
  public mutating func add(
    _ index: Int, generation: UInt64,
    create: () -> Bool, publish: () -> Bool, destroy: () -> Bool
  ) -> Bool {
    guard usable(index, generation), phases[index] == .absent, create() else { return false }
    if publish() {
      phases[index] = .present
      return true
    }
    phases[index] = destroy() ? .absent : .quarantined
    return false
  }

  public mutating func online(_ index: Int, generation: UInt64, start: () -> Bool) -> Bool {
    guard usable(index, generation), phases[index] == .present, start() else { return false }
    phases[index] = .online
    onlineCount += 1
    return true
  }

  /// CPU zero is the bootstrap processor anchor of this machine description.
  /// Hot-added and non-boot firmware CPUs may be removed, but removing the
  /// anchor would make topology restore ambiguous.
  public mutating func beginRemoval(
    _ index: Int, generation: UInt64, quiesce: () -> Bool
  ) -> Bool {
    guard index != 0, usable(index, generation), phases[index] == .online, quiesce()
    else { return false }
    phases[index] = .removing
    onlineCount -= 1
    return true
  }

  /// Resume a CPU whose withdrawal never committed. The CPU is still
  /// firmware-visible in `.removing`, so there is nothing to republish; a
  /// failed resume leaves it quiesced and either retryable or removable.
  public mutating func cancelRemoval(
    _ index: Int, generation: UInt64, resume: () -> Bool
  ) -> Bool {
    guard usable(index, generation), phases[index] == .removing, resume()
    else { return false }
    phases[index] = .online
    onlineCount += 1
    return true
  }

  /// Withdraw firmware visibility before destroying backing. A withdrawal or
  /// destruction failure is retryable: the CPU remains quiesced and cannot be
  /// observed partially removed by the guest.
  public mutating func completeRemoval(
    _ index: Int, generation: UInt64,
    withdraw: () -> Bool, destroy: () -> Bool
  ) -> Bool {
    guard usable(index, generation) else { return false }
    if phases[index] == .removing {
      guard withdraw() else { return false }
      phases[index] = .withdrawn
    }
    guard phases[index] == .withdrawn, destroy() else { return false }
    phases[index] = .absent
    return true
  }
}
