import KCore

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

/// The mask a long kernel section holds: every interrupt except stop is held
/// back and the hart can still be stopped. The interrupt file's threshold
/// holds back the external interrupts ranked below stop; the timer and
/// software interrupts do not pass through the file, so their sie bits are
/// cleared. sstatus.SIE and sie.SEIE stay as they are.
public enum RvOrdinaryInterruptMask {
  /// The sie bits the mask clears.
  public static let heldSources: UInt64 = Rv64InterruptEnable.software | Rv64InterruptEnable.timer

  /// The threshold the file has while masked, given the one it had. A file
  /// that already delivers nothing, or stop alone, is left as it is, so the
  /// mask never lets through what an outer mask holds.
  @_semantics("tarwin.context.any")
  public static func threshold(whileMasked current: UInt64) -> UInt64 {
    current != 0 && current < RvKernelIPI.ordinaryMaskThreshold
      ? current : RvKernelIPI.ordinaryMaskThreshold
  }

  /// What `restore` needs: the threshold in the low half, the held sources
  /// that were enabled in the high half, and sstatus.SIE in bit 63. The
  /// global bit is part of the token because the KernelInterruptMask contract
  /// is nestable: an ordinary mask taken inside a raw hard mask must restore
  /// to hard-masked, not reopen even the pseudo-NMI band.
  @_semantics("tarwin.context.any")
  public static func token(
    threshold: UInt64, enabledSources: UInt64, globalInterrupts: UInt64 = 0
  ) -> UInt64 {
    threshold & 0xffff_ffff | (enabledSources & heldSources) << 32
      | (globalInterrupts & Rv64SStatus.sie) << 62
  }

  @_semantics("tarwin.context.any")
  public static func threshold(restoring token: UInt64) -> UInt64 { token & 0xffff_ffff }

  @_semantics("tarwin.context.any")
  public static func sources(restoring token: UInt64) -> UInt64 { token >> 32 & heldSources }

  @_semantics("tarwin.context.any")
  public static func globalInterrupts(restoring token: UInt64) -> UInt64 { token >> 62 & Rv64SStatus.sie }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_imsic_claim") private func claimAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_rv64_take_sie") private func takeInterruptEnable(_ bits: UInt64) -> UInt64

  /// Claim the highest-priority external interrupt the running hart's
  /// supervisor interrupt file delivers: its pending bit is cleared and its
  /// identity returned. Nil when the file has nothing to deliver. The trap
  /// dispatcher calls it for a supervisor external interrupt until it
  /// returns nil; `RvKernelIPI(acknowledged:)` tells the kernel's own
  /// identities from a device's.
  @_semantics("tarwin.context.any")
  public func rvClaimExternalInterrupt() -> UInt32? {
    RvIMSIC.topeiIdentity(claimAssembly())
  }

  /// `KernelInterruptMask` that holds back everything except stop
  /// (`RvOrdinaryInterruptMask`). The threshold is read and written with
  /// sstatus.SIE clear, so no handler runs between the two.
  public struct Rv64OrdinaryInterruptMask: KernelInterruptMask {
    @_semantics("tarwin.context.any")
    public init() {}

    @_semantics("tarwin.context.any")
    public func maskInterrupts() -> UInt64 {
      let enable = rv64MaskInterrupts()
      let sources = takeInterruptEnable(RvOrdinaryInterruptMask.heldSources)
      // The select is a constant that names a register of every file.
      let threshold = rvIMSICReadIndirect(select: RvIMSIC.thresholdSelect) ?? 0
      let masked = RvOrdinaryInterruptMask.threshold(whileMasked: threshold)
      if masked != threshold {
        _ = rvIMSICWriteIndirect(select: RvIMSIC.thresholdSelect, value: masked)
      }
      rv64RestoreInterrupts(enable)
      return RvOrdinaryInterruptMask.token(
        threshold: threshold, enabledSources: sources, globalInterrupts: enable)
    }

    @_semantics("tarwin.context.any")
    public func restoreInterrupts(_ token: UInt64) {
      // Threshold, sie and sstatus are three registers. Hold delivery closed
      // while they move so an interrupt cannot arrive with one register new
      // and another still masked.
      _ = rv64MaskInterrupts()
      _ = rvIMSICWriteIndirect(
        select: RvIMSIC.thresholdSelect,
        value: RvOrdinaryInterruptMask.threshold(restoring: token))
      rv64EnableInterruptSources(RvOrdinaryInterruptMask.sources(restoring: token))
      rv64RestoreInterrupts(RvOrdinaryInterruptMask.globalInterrupts(restoring: token))
    }
  }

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
