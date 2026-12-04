/// Exit causes used in nested interception masks. Values one through ten are
/// the hypervisor exit reasons of Tarwin's private syscall record; the later
/// values are run-control events that exist inside the nested engine but are
/// normally consumed by the outer kernel rather than published to a VMM.
public enum NestedExitCause {
  public static let memoryFault: UInt64 = 1
  public static let portIO: UInt64 = 2
  public static let hypercall: UInt64 = 3
  public static let systemRegister: UInt64 = 4
  public static let waitForInterrupt: UInt64 = 5
  public static let guestException: UInt64 = 6
  public static let debug: UInt64 = 7
  public static let shutdown: UInt64 = 8
  public static let reset: UInt64 = 9
  public static let canceled: UInt64 = 10
  public static let hostInterrupt: UInt64 = 11
  public static let budget: UInt64 = 12
  public static let nestedEntry: UInt64 = 13
  public static let maintenance: UInt64 = 14
}

public func nestedTVISAExitCause(_ exit: TVISAExit) -> UInt64 {
  switch exit {
  case .memoryFault: return NestedExitCause.memoryFault
  case .portIO: return NestedExitCause.portIO
  case .hypercall: return NestedExitCause.hypercall
  case .systemRegister: return NestedExitCause.systemRegister
  case .waitForInterrupt: return NestedExitCause.waitForInterrupt
  case .exception: return NestedExitCause.guestException
  case .breakpoint: return NestedExitCause.debug
  case .shutdown: return NestedExitCause.shutdown
  case .reset: return NestedExitCause.reset
  case .canceled: return NestedExitCause.canceled
  case .hostInterrupt: return NestedExitCause.hostInterrupt
  case .budget: return NestedExitCause.budget
  case .nestedEntry: return NestedExitCause.nestedEntry
  case .maintenance: return NestedExitCause.maintenance
  }
}

/// Packs exit detail into the architecture-neutral qualification word used
/// when reflecting an exit. Memory faults carry operation in bits 0...7,
/// width in bits 8...15 and the transfer register in bits 16...23. Port I/O
/// carries width in bits 0...7, direction in bit 8 and the port in bits
/// 16...31. System-register exits carry direction in bit 0. Other exits have
/// no qualification here; architectural adapters add machine-specific facts.
public func nestedTVISAExitQualification(_ exit: TVISAExit) -> UInt64 {
  switch exit {
  case .memoryFault(let fault):
    var operation: UInt64
    switch fault.operation {
    case .read: operation = 0
    case .write: operation = 1
    case .execute: operation = 2
    }
    return operation | UInt64(fault.width) << 8 | UInt64(fault.register) << 16
  case .portIO(let access):
    return UInt64(access.width) | (access.isWrite ? 1 << 8 : 0) | UInt64(access.port) << 16
  case .systemRegister(_, let isWrite, _):
    return isWrite ? 1 : 0
  default:
    return 0
  }
}

public enum NestedInnerRunResult: Equatable, Sendable {
  /// Nested virtualization is not admitted on this outer virtual machine or
  /// the register page address is not a valid guest page base.
  case unsupported
  /// Reading or validating the control page failed. A memory fault is the
  /// outer guest's ordinary stage-two fault; malformed control is a nested
  /// entry failure, never a partially initialized inner CPU.
  case controlFailure(EitherFault)
  /// The inner CPU ran but its architectural state could not be written back.
  /// The exit is retained so the kernel can quarantine the vCPU rather than
  /// silently rerunning it with stale state.
  case writebackFailure(NestedFault, exit: TVISAExit)
  /// The inner CPU stopped at `exit`. `reflection` says whether the outer
  /// VMM consumes it or it is reflected to the guest hypervisor; in the
  /// latter case `skipNestedEntry` is true and the outer TVISA CPU resumes
  /// after its `enterGuest` instruction.
  case exit(
    TVISAExit, reflection: NestedExitReflection, control: NestedControlState,
    instructionsExecuted: UInt64)
}

/// One nesting level of Tarwin virtualization. The engine is intentionally
/// independent of a host CPU port: hardware with FEAT_NV2, VMCS shadowing or
/// nested SVM, or nested H supplies the same outer stage-two translation,
/// physical-memory access and run-control events. That is the trap-and-
/// redirect common denominator of section 23.6; hardware acceleration can
/// replace individual exits without changing the architectural result.
public struct NestedVirtualizationEngine: Sendable {
  public let architecture: NestedArchitecture
  public let outerInterceptMask: UInt64
  public let supportsPortIO: Bool
  public let supportsCounterScaling: Bool

  public init(
    architecture: NestedArchitecture,
    outerInterceptMask: UInt64 = 0,
    supportsPortIO: Bool = false,
    supportsCounterScaling: Bool = true
  ) {
    self.architecture = architecture
    self.outerInterceptMask = outerInterceptMask
    self.supportsPortIO = supportsPortIO
    self.supportsCounterScaling = supportsCounterScaling
  }

  /// Loads the guest hypervisor's register page, runs the inner CPU it
  /// describes, writes the complete architectural state back, and classifies
  /// the stop. The serialized-vCPU rule of the outer hypervisor applies: no
  /// other actor may mutate the control page or inner stage-one tables while
  /// this call runs.
  public func enterAndRun<M: NestedPhysicalMemory & NestedByteMemory, S: NestedStageTwoSpace, H: TVISAHardware>(
    registerPageBase: UInt64,
    registerPageBytes: UInt64,
    stage2: S,
    memory: M,
    hardware: inout H,
    instructionBudget: UInt64 = .max,
    guestIdentity: UInt64 = 0
  ) -> NestedInnerRunResult {
    guard let page = NestedRegisterPage(
      baseIntermediateAddress: registerPageBase, pageBytes: registerPageBytes)
    else { return .unsupported }
    var control: NestedControlState
    switch NestedControlState.load(
      page: page, expectedArchitecture: architecture, stage2: stage2, memory: memory)
    {
    case .failure(let failure): return .controlFailure(failure)
    case .success(let loaded): control = loaded
    }

    if control.portIOEnabled, !supportsPortIO {
      return .controlFailure(
        .control(NestedControlError(
          slot: NestedRegisterLayout.formatControl,
          value: control.encoded(slot: NestedRegisterLayout.formatControl) ?? 0,
          reason: .reservedBits)))
    }
    if !supportsCounterScaling, control.state.counterScale != 1 << 32 {
      return .controlFailure(
        .control(NestedControlError(
          slot: NestedRegisterLayout.counterScale,
          value: control.state.counterScale,
          reason: .badCounterScale)))
    }

    let mode: NestedTranslationMode
    if control.translationMode == 0 {
      mode = .direct
    } else {
      guard let description = NestedStageOneDescription(
        mode: control.translationMode,
        packedConfiguration: control.stage1Configuration,
        rootIntermediateAddress: control.stage1Root)
      else {
        return .controlFailure(
          .control(NestedControlError(
            slot: NestedRegisterLayout.stage1Configuration,
            value: control.stage1Configuration,
            reason: .badStageOneConfiguration)))
      }
      mode = .stage1(description)
    }

    let bus = NestedTranslatedMemoryBus(
      mode: mode, memory: memory, stage2: stage2, privilege: control.privilege)
    var interpreter = TVISAInterpreter(
      hasPortIO: control.portIOEnabled,
      nestedVirtualizationEnabled: control.nestedExposed)
    var state = control.state
    let enteredExecuted = state.executed
    let exit = interpreter.run(
      state: &state, memory: bus, hardware: &hardware,
      instructionBudget: instructionBudget, guestIdentity: guestIdentity)
    control.state = state
    let instructionsExecuted = state.executed &- enteredExecuted

    let cause = nestedTVISAExitCause(exit)
    let qualification = nestedTVISAExitQualification(exit)
    let address: UInt64
    let instructionRegister: UInt64
    switch exit {
    case .memoryFault(let fault):
      address = fault.address
      instructionRegister = UInt64(fault.register)
    case .portIO(let access):
      address = UInt64(access.port)
      instructionRegister = UInt64(access.register)
    case .systemRegister(let id, _, let register):
      address = UInt64(id)
      instructionRegister = UInt64(register)
    default:
      address = 0
      instructionRegister = 0
    }
    let causeForPage = cause
    control.exitCause = causeForPage
    control.exitQualification = qualification
    control.exitAddress = address
    control.exitInstructionRegister = instructionRegister

    // Architectural state and the exit record are written as one writeback.
    // Because the control area is one aligned page, a translation failure is
    // proven before the first slot is stored on the serialized vCPU lane.
    if let fault = control.store(page: page, stage2: stage2, memory: memory) {
      return .writebackFailure(fault, exit: exit)
    }

    let reflection: NestedExitReflection
    if cause == NestedExitCause.canceled || cause == NestedExitCause.hostInterrupt
      || cause == NestedExitCause.budget
    {
      // Run-control events belong to the outer kernel and VMM. They are not
      // inner-guest architectural exits and are never reflected into a
      // hypervisor whose vCPU merely happened to be running when they arrived.
      reflection = NestedExitReflection(
        consumer: .outerVMM, cause: cause, qualification: qualification,
        address: address, instructionRegister: instructionRegister, skipNestedEntry: false)
    } else {
      reflection = nestedExitReflection(
        cause: cause, qualification: qualification, address: address,
        instructionRegister: instructionRegister,
        outerInterceptMask: outerInterceptMask,
        guestHypervisorInterceptMask: control.interceptMask)
    }
    return .exit(
      exit, reflection: reflection, control: control,
      instructionsExecuted: instructionsExecuted)
  }
}
