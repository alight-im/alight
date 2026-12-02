// Production composition between one vCPU's architectural virtual timer and
// its vGIC PPI line. ArmVirtualTimer owns the architectural counter/compare
// transition and VGicv3 owns interrupt state; this binding is the narrow,
// explicit wire between them. It performs no allocation and keeps failure
// atomic because the timer publishes a transition only after the line accepts
// the exact level.

/// One admitted binding of the architectural virtual-timer PPI on a vCPU.
/// Admission programs that PPI as level-triggered before any live line state
/// exists. The binding is a value rather than a second interrupt controller:
/// every operation mutates the caller's timer and caller's vGIC under their
/// existing vCPU/VM serialization.
public struct ArmVirtualTimerVgicBinding: Sendable {
  public let cpu: Int

  public init?(cpu: Int, vgic: inout VGicv3) {
    guard cpu >= 0, cpu < vgic.cpuCount,
      vgic.configurePPI(cpu, ArmVirtualTimer.interruptID, edgeTriggered: false)
    else { return nil }
    self.cpu = cpu
  }

  private func signal(_ level: Bool, vgic: inout VGicv3) -> Bool {
    vgic.signalPPI(cpu, ArmVirtualTimer.interruptID, asserted: level)
  }

  /// Advance the timer after physical time may have crossed its compare.
  @discardableResult
  public func update(
    _ timer: inout ArmVirtualTimer, at physical: UInt64, vgic: inout VGicv3
  ) -> Bool {
    timer.update(at: physical) { signal($0, vgic: &vgic) }
  }

  /// Write CNTV_CTL through the same atomic timer-line transition.
  @discardableResult
  public func writeControl(
    _ timer: inout ArmVirtualTimer, _ value: UInt64, at physical: UInt64,
    vgic: inout VGicv3
  ) -> Bool {
    timer.writeControl(value, at: physical) { signal($0, vgic: &vgic) }
  }

  /// Write CNTV_CVAL through the same atomic timer-line transition.
  @discardableResult
  public func writeCompare(
    _ timer: inout ArmVirtualTimer, _ value: UInt64, at physical: UInt64,
    vgic: inout VGicv3
  ) -> Bool {
    timer.writeCompare(value, at: physical) { signal($0, vgic: &vgic) }
  }

  /// Write CNTV_TVAL through the same atomic timer-line transition.
  @discardableResult
  public func writeTimerValue(
    _ timer: inout ArmVirtualTimer, _ value: UInt32, at physical: UInt64,
    vgic: inout VGicv3
  ) -> Bool {
    timer.writeTimerValue(value, at: physical) { signal($0, vgic: &vgic) }
  }

  /// Write CNTVOFF through the same atomic timer-line transition.
  @discardableResult
  public func writeOffset(
    _ timer: inout ArmVirtualTimer, _ value: UInt64, at physical: UInt64,
    vgic: inout VGicv3
  ) -> Bool {
    timer.writeOffset(value, at: physical) { signal($0, vgic: &vgic) }
  }
}
