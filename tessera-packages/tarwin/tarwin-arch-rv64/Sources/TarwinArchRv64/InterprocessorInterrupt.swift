/// Tarwin section 18.3: the kernel uses IPIs for rescheduling, remote
/// function calls and stopping CPUs. On rv64 an IPI is an MSI written to the
/// target hart's supervisor IMSIC interrupt file. The kernel reserves the
/// three lowest identities, which an IMSIC ranks highest, so no device
/// interrupt is taken ahead of an IPI, and stop is ranked first of the three.
/// The interrupt composition allocates device identities above them.
public enum RvKernelIPI: UInt8, Equatable, Sendable {
  /// Stop the target: panic, power-off and hart offlining.
  case stop = 1
  /// Ask the target to drain its remote-function-call queue.
  case remoteCall = 2
  /// Ask the target to run its scheduler at the next preemption point.
  case reschedule = 3

  public static let count = 3

  /// The first identity the interrupt composition may give a device.
  public static let firstDeviceIdentity: UInt32 = UInt32(count) + 1

  /// The eithreshold value that holds back every interrupt except stop: an
  /// IMSIC delivers only identities below a nonzero threshold. Kernel code
  /// that masks ordinary interrupts for a long section writes this instead
  /// of clearing sstatus.SIE, so the hart can still be stopped. A hart that
  /// runs with sstatus.SIE clear takes no supervisor interrupt at all; the
  /// supervisor ISA has no non-maskable request to fall back on.
  public static let ordinaryMaskThreshold: UInt64 = UInt64(RvKernelIPI.stop.rawValue) + 1

  /// The IMSIC interrupt identity that carries this request.
  @_semantics("tarwin.context.any")
  public var identity: UInt32 { UInt32(rawValue) }

  /// Classify an identity claimed from `stopei`. Returns nil for every
  /// identity that is not one of the kernel's IPIs.
  @_semantics("tarwin.context.any")
  public init?(acknowledged identity: UInt32) {
    guard identity <= UInt32(Self.count), let value = Self(rawValue: UInt8(identity))
    else { return nil }
    self = value
  }

  /// Whether the request is delivered while the target holds back ordinary
  /// interrupts with `ordinaryMaskThreshold`.
  @_semantics("tarwin.context.any")
  public var deliveredWhileOrdinaryInterruptsMasked: Bool {
    UInt64(identity) < Self.ordinaryMaskThreshold
  }

  /// The word written, little-endian, to `seteipnum_le` at offset zero of
  /// the target hart's supervisor interrupt file. There is no broadcast
  /// form: stopping every hart is one write per hart, to file addresses the
  /// sender fixed at boot rather than derives from topology at panic time.
  @_semantics("tarwin.context.any")
  public var message: UInt32 { identity }

  /// All three kernel identities as bits of `eip0`/`eie0`.
  public static let registerMask: UInt64 = 0b1110
}

/// One indirect-register write to the running hart's supervisor interrupt
/// file.
public struct RvIMSICIndirectWrite: Equatable, Sendable {
  public let select: UInt32
  public let value: UInt64

  @_semantics("tarwin.context.any")
  public init(select: UInt32, value: UInt64) {
    self.select = select
    self.value = value
  }
}

/// The per-hart interrupt-file programming that makes the kernel IPIs
/// deliverable, in the order it must be written: stop delivery, drop any IPI
/// left pending by firmware or a previous kernel, enable the three
/// identities, open the threshold, start delivery. `currentPending` and
/// `currentEnable` are the hart's `eip0` and `eie0` as read with delivery
/// stopped; bits of other identities are written back unchanged.
public struct RvKernelIPIFilePlan: Equatable, Sendable {
  public static let writeCount = 5

  public let currentPending: UInt64
  public let currentEnable: UInt64

  @_semantics("tarwin.context.any")
  public init(currentPending: UInt64, currentEnable: UInt64) {
    self.currentPending = currentPending
    self.currentEnable = currentEnable
  }

  @_semantics("tarwin.context.any")
  public func write(at index: Int) -> RvIMSICIndirectWrite? {
    switch index {
    case 0:
      return RvIMSICIndirectWrite(
        select: RvIMSIC.deliverySelect, value: UInt64(RvIMSIC.deliveryDisable))
    case 1:
      return RvIMSICIndirectWrite(
        select: RvIMSIC.pendingSelectBase, value: currentPending & ~RvKernelIPI.registerMask)
    case 2:
      return RvIMSICIndirectWrite(
        select: RvIMSIC.enableSelectBase, value: currentEnable | RvKernelIPI.registerMask)
    case 3:
      return RvIMSICIndirectWrite(
        select: RvIMSIC.thresholdSelect, value: UInt64(RvIMSIC.thresholdEnable))
    case 4:
      return RvIMSICIndirectWrite(
        select: RvIMSIC.deliverySelect, value: UInt64(RvIMSIC.deliveryEnable))
    default:
      return nil
    }
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Make the kernel IPIs deliverable on the running hart. The caller holds
  /// local interrupts masked, as every user of the indirect window does.
  @_semantics("tarwin.context.any")
  public func rvInstallKernelIPIs() -> Bool {
    guard rvIMSICWriteIndirect(
      select: RvIMSIC.deliverySelect, value: UInt64(RvIMSIC.deliveryDisable)),
      let pending = rvIMSICReadIndirect(select: RvIMSIC.pendingSelectBase),
      let enable = rvIMSICReadIndirect(select: RvIMSIC.enableSelectBase)
    else { return false }
    let plan = RvKernelIPIFilePlan(currentPending: pending, currentEnable: enable)
    var index = 0
    while let write = plan.write(at: index) {
      guard rvIMSICWriteIndirect(select: write.select, value: write.value) else { return false }
      index += 1
    }
    return index == RvKernelIPIFilePlan.writeCount
  }

  /// Send one kernel IPI to the hart whose supervisor interrupt file is
  /// mapped at `mappedFileAddress`.
  @_semantics("tarwin.context.any")
  public func rvSendKernelIPI(
    _ ipi: RvKernelIPI, mappedFileAddress: UInt64, sv57: Bool = false
  ) -> Bool {
    rv64SendIMSICInterrupt(
      mappedFileAddress: mappedFileAddress, identity: ipi.identity, sv57: sv57)
  }
#endif
