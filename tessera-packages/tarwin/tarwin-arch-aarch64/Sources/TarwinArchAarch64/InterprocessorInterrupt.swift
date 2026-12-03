/// Tarwin §18.3: the kernel uses IPIs for rescheduling, remote function
/// calls and stopping CPUs. On aarch64 an IPI is a GIC software-generated
/// interrupt; this file fixes which SGI carries which request, the priority
/// each one is delivered at, and the redistributor state that makes them
/// deliverable. SGIs 3...15 are not used by the kernel and stay disabled, so
/// an acknowledged SGI outside this set is evidence of a fault.
public enum ArmKernelIPI: UInt8, Equatable, Sendable {
  /// Ask the target to run its scheduler at the next preemption point.
  case reschedule = 0
  /// Ask the target to drain its remote-function-call queue.
  case remoteCall = 1
  /// Stop the target: panic, power-off and CPU offlining. Delivered in the
  /// pseudo-NMI band so a CPU holding an interrupt-masking lock still stops.
  case stop = 2

  public static let count = 3

  /// The SGI INTID that carries this request.
  @_semantics("tarwin.context.any")
  public var interruptID: UInt32 { UInt32(rawValue) }

  /// Classify an INTID returned by `armGICAcknowledgedGroup1Interrupt`.
  /// Returns nil for every INTID that is not one of the kernel's SGIs.
  @_semantics("tarwin.context.any")
  public init?(acknowledged interruptID: UInt32) {
    guard interruptID < UInt32(Self.count), let value = Self(rawValue: UInt8(interruptID))
    else { return nil }
    self = value
  }

  /// Whether the request must be delivered while the target has ordinary
  /// interrupts masked through ICC_PMR.
  @_semantics("tarwin.context.any")
  public var deliveredWhileOrdinaryInterruptsMasked: Bool { self == .stop }

  /// The GIC priority byte for this request under `policy`. Reschedule and
  /// remote calls are ordinary interrupts. Stop shares the watchdog's
  /// priority: both end normal execution on the CPU, and neither may wait
  /// behind a profiling sample.
  @_semantics("tarwin.context.any")
  public func priority(in policy: ArmGICPseudoNMIPolicy) -> UInt8 {
    self == .stop ? policy.watchdogPriority : policy.ordinaryPriority
  }

  /// ICC_SGI1R_EL1 value that sends this request to one CPU.
  @_semantics("tarwin.context.any")
  public func sendValue(to affinity: ArmGICAffinity, rangeSelectorsSupported: Bool) -> UInt64? {
    armGICSGI1RSingleTargetValue(
      interrupt: rawValue, affinity: affinity, rangeSelectorsSupported: rangeSelectorsSupported)
  }

  /// ICC_SGI1R_EL1 value that sends this request to several CPUs of one
  /// affinity cluster; see `armGICSGI1RTargetListValue` for the constraints.
  @_semantics("tarwin.context.any")
  public func sendValue(
    toCluster affinity: ArmGICAffinity, targetList: UInt16, rangeSelectorsSupported: Bool
  ) -> UInt64? {
    armGICSGI1RTargetListValue(
      interrupt: rawValue, affinity: affinity, targetList: targetList,
      rangeSelectorsSupported: rangeSelectorsSupported)
  }

  /// ICC_SGI1R_EL1 value that sends this request to every online CPU except
  /// the sender. Only stop is broadcast: a panic must not walk CPU topology
  /// that may be the thing that is corrupt. Reschedule and remote calls name
  /// their targets, so an idle CPU is never woken for another CPU's work.
  @_semantics("tarwin.context.any")
  public var broadcastValue: UInt64? {
    self == .stop ? armGICSGI1RBroadcastValue(interrupt: rawValue) : nil
  }
}

/// One register write in a CPU's redistributor SGI frame (`SGI_base`).
public struct ArmGICRedistributorWrite: Equatable, Sendable {
  public enum Width: UInt8, Sendable { case byte = 1, word = 4 }
  public let offset: UInt64
  public let value: UInt32
  public let width: Width

  @_semantics("tarwin.context.any")
  public init(offset: UInt64, value: UInt32, width: Width) {
    self.offset = offset
    self.value = value
    self.width = width
  }
}

/// The per-CPU redistributor programming that makes the kernel IPIs
/// deliverable, in the order it must be written: disable all sixteen SGIs,
/// place the kernel's three in non-secure Group 1, give each its priority,
/// clear anything left pending by firmware or a previous kernel, then enable
/// exactly the three. Every write targets the SGI frame of the CPU being
/// brought up; the caller waits for GICR_CTLR.RWP to clear after the first
/// write, as the architecture requires after disabling interrupts.
public struct ArmKernelIPIRedistributorPlan: Equatable, Sendable {
  public static let writeCount = 4 + ArmKernelIPI.count

  // SGI-frame register offsets.
  static let group0: UInt64 = 0x0080
  static let enableSet0: UInt64 = 0x0100
  static let enableClear0: UInt64 = 0x0180
  static let pendingClear0: UInt64 = 0x0280
  static let priority: UInt64 = 0x0400
  static let allSGIs: UInt32 = 0xffff
  static let kernelSGIs: UInt32 = (1 << UInt32(ArmKernelIPI.count)) - 1

  public let policy: ArmGICPseudoNMIPolicy
  /// The current GICR_IGROUPR0 value; bits 16...31 (PPIs) are preserved.
  public let currentGroup: UInt32

  @_semantics("tarwin.context.any")
  public init(policy: ArmGICPseudoNMIPolicy, currentGroup: UInt32) {
    self.policy = policy
    self.currentGroup = currentGroup
  }

  @_semantics("tarwin.context.any")
  public func write(at index: Int) -> ArmGICRedistributorWrite? {
    switch index {
    case 0:
      return ArmGICRedistributorWrite(offset: Self.enableClear0, value: Self.allSGIs, width: .word)
    case 1:
      return ArmGICRedistributorWrite(
        offset: Self.group0, value: currentGroup | Self.kernelSGIs, width: .word)
    case 2..<(2 + ArmKernelIPI.count):
      guard let ipi = ArmKernelIPI(rawValue: UInt8(index - 2)) else { return nil }
      return ArmGICRedistributorWrite(
        offset: Self.priority + UInt64(ipi.interruptID),
        value: UInt32(ipi.priority(in: policy)), width: .byte)
    case 2 + ArmKernelIPI.count:
      return ArmGICRedistributorWrite(offset: Self.pendingClear0, value: Self.allSGIs, width: .word)
    case 3 + ArmKernelIPI.count:
      return ArmGICRedistributorWrite(offset: Self.enableSet0, value: Self.kernelSGIs, width: .word)
    default:
      return nil
    }
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Send one kernel IPI to the CPU with `affinity` (its MPIDR affinity
  /// fields). The write is followed by a context synchronization so the
  /// request is generated before the sender goes on, in particular before a
  /// sender that waits for the target starts to. False means the target
  /// cannot be named on this machine (`rangeSelectorsSupported`).
  @_semantics("tarwin.context.any")
  public func armSendKernelIPI(
    _ ipi: ArmKernelIPI, to affinity: ArmGICAffinity, rangeSelectorsSupported: Bool
  ) -> Bool {
    guard let value = ipi.sendValue(to: affinity, rangeSelectorsSupported: rangeSelectorsSupported)
    else { return false }
    ArmGICCPUInterface.sendGroup1SGI(value)
    return true
  }

  /// Stop every other CPU (panic, power-off): one write, no topology walk.
  @_semantics("tarwin.context.any")
  public func armBroadcastStopIPI() {
    guard let value = ArmKernelIPI.stop.broadcastValue else { return }
    ArmGICCPUInterface.sendGroup1SGI(value)
  }
#endif
