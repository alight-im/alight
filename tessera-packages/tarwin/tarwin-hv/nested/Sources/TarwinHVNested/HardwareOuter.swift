/// One run of an outer vCPU on hardware or a hardware model. The exit is in
/// the same architecture-neutral TVISA shape the nested engine uses, and the
/// instruction count is only outer-guest instructions completed during this
/// entry. A trapping instruction, including `enterGuest` when it stops as
/// `nestedEntry`, is not counted until the virtualization composition
/// completes it.
public struct NestedOuterHardwareRun: Equatable, Sendable {
  public let exit: TVISAExit
  public let outerInstructionsExecuted: UInt64

  public init(exit: TVISAExit, outerInstructionsExecuted: UInt64) {
    self.exit = exit
    self.outerInstructionsExecuted = outerInstructionsExecuted
  }
}

/// The outer half of a hardware nested-virtualization port. Implementations
/// run one already admitted outer vCPU whose nested register-window accesses
/// the hardware itself redirects; when `enterGuest` stops the vCPU they hand
/// control to `NestedOuterHardwareCoordinator`. The serialized-vCPU rule is
/// the same as for the interpreted coordinator: no other actor may mutate the
/// CPU, its register page or its inner stage-one tables across one `enter`.
///
/// `enter` obeys the ordinary run contract itself: cancellation, physical
/// interrupts and the supplied budget are outer run-control events, and a
/// cancellation already latched when an exit is published wins over that
/// exit. `completeNestedEntry` is defined only after `enter` reports
/// `.nestedEntry`; it completes that instruction in the outer architectural
/// state, so the next entry starts behind it.
public protocol NestedOuterHardwareCPU {
  mutating func enter(instructionBudget: UInt64) -> NestedOuterHardwareRun
  mutating func completeNestedEntry()
}

/// Runs nested virtualization when the outer vCPU itself is executed by
/// hardware. The interpreted `NestedOuterCoordinator` is the conformance
/// oracle for the whole instruction stream; this coordinator is the same
/// trap-and-redirect composition around a hardware outer CPU. Hardware keeps
/// the outer architectural behavior and accelerates register-window accesses,
/// while the exact nested engine validates the control page, translates the
/// inner memory accesses, writes state and exit record back together and
/// applies the outer-first reflection rule.
public struct NestedOuterHardwareCoordinator: Sendable {
  public let architecture: NestedArchitecture
  public let registerPageBase: UInt64
  public let registerPageBytes: UInt64
  public let engine: NestedVirtualizationEngine
  /// The counter transformation the outer hardware applies to this outer
  /// vCPU. Inner scaling composes on top of it; using the raw machine counter
  /// here would let an inner guest observe time the outer guest never had.
  public let outerCounterScale: UInt64
  public let outerCounterOffset: UInt64

  public init(
    architecture: NestedArchitecture,
    registerPageBase: UInt64,
    registerPageBytes: UInt64 = 4096,
    outerInterceptMask: UInt64 = 0,
    supportsPortIO: Bool = false,
    supportsCounterScaling: Bool = true,
    outerCounterScale: UInt64 = 1 << 32,
    outerCounterOffset: UInt64 = 0
  ) {
    self.architecture = architecture
    self.registerPageBase = registerPageBase
    self.registerPageBytes = registerPageBytes
    engine = NestedVirtualizationEngine(
      architecture: architecture, outerInterceptMask: outerInterceptMask,
      supportsPortIO: supportsPortIO, supportsCounterScaling: supportsCounterScaling)
    self.outerCounterScale = outerCounterScale
    self.outerCounterOffset = outerCounterOffset
  }

  /// Runs the outer CPU until an exit the outer VMM consumes. A reflected
  /// inner exit never leaves the composition: it completes the outer
  /// `enterGuest`, the inner state and exit record are already in the
  /// register page, and the outer CPU is entered again. Outer instructions
  /// consume budget as the hardware reports them; the nested-entry instruction
  /// and inner instructions consume budget as machine work exactly as they do
  /// in the interpreted coordinator.
  public func run<CPU: NestedOuterHardwareCPU, M: NestedPhysicalMemory & NestedByteMemory, S: NestedStageTwoSpace, H: TVISAHardware>(
    cpu: inout CPU,
    stage2: S,
    memory: M,
    hardware: inout H,
    instructionBudget: UInt64 = .max,
    guestIdentity: UInt64 = 0
  ) -> NestedOuterRunResult {
    guard NestedRegisterPage(
      baseIntermediateAddress: registerPageBase, pageBytes: registerPageBytes) != nil
    else { return .unsupported }
    var remaining = instructionBudget

    while true {
      let outer = cpu.enter(instructionBudget: remaining)
      remaining = outer.outerInstructionsExecuted >= remaining
        ? 0 : remaining - outer.outerInstructionsExecuted
      guard outer.exit == .nestedEntry else {
        return .exit(publishedNestedExit(outer.exit, hardware: &hardware))
      }

      // The nested-entry instruction is machine work even though the hardware
      // left it incomplete. Reserve its quantum before giving the rest to the
      // inner vCPU; without this reservation one hardware entry and its inner
      // instruction stream could exceed the caller's budget.
      if remaining == 0 {
        return .exit(publishedNestedExit(.budget, hardware: &hardware))
      }
      remaining &-= 1

      var composing = NestedCounterComposingHardware(
        base: hardware, outerScale: outerCounterScale, outerOffset: outerCounterOffset)
      let inner = engine.enterAndRun(
        registerPageBase: registerPageBase,
        registerPageBytes: registerPageBytes,
        stage2: stage2, memory: memory, hardware: &composing,
        instructionBudget: remaining, guestIdentity: guestIdentity)
      hardware = composing.base

      switch inner {
      case .unsupported:
        return .unsupported
      case .controlFailure(let failure):
        switch failure {
        case .memory(let fault):
          // As in the interpreted composition, the control-page read is part
          // of the outer guest's memory footprint. A translation or backing
          // failure is that read's ordinary fault, not malformed control.
          return .exit(
            publishedNestedExit(
              .memoryFault(
                nestedOuterControlReadFault(fault, registerPageBase: registerPageBase)),
              hardware: &hardware))
        case .control:
          return .controlFailure(failure)
        }
      case .writebackFailure(let fault, let innerExit):
        return .writebackFailure(fault, exit: innerExit)
      case .exit(let innerExit, let reflection, _, let innerInstructions):
        if reflection.consumer == .outerVMM {
          return .exit(publishedNestedExit(innerExit, hardware: &hardware))
        }

        // Reflection is the architectural result of the outer `enterGuest`.
        // Complete it before the budget boundary is published: as in the
        // interpreted composition, a vCPU that used its final quantum inside
        // the inner guest still resumes behind the completed instruction when
        // entered again after the budget refill.
        cpu.completeNestedEntry()
        remaining = innerInstructions >= remaining ? 0 : remaining - innerInstructions
        if remaining == 0 {
          return .exit(publishedNestedExit(.budget, hardware: &hardware))
        }
      }
    }
  }
}
