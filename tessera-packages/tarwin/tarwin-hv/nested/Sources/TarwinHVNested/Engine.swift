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
/// width in bits 8...15, the transfer register in bits 16...23, the
/// permission-fault bit in bit 24 and the translation fault kind in bits
/// 25...28. Fault kinds are 1 unaligned, 2 non-canonical, 3 stage-one
/// missing, 4 stage-one reserved, 5 stage-one permission, 6 stage-one access
/// state, 7 stage-one malformed, 8 stage-two missing, 9 stage-two permission,
/// 10 backing-memory missing, 11 invalid state, 12 unsupported and 13 limit.
/// Port I/O carries width in bits 0...7, direction in bit 8 and the
/// port in bits 16...31. System-register exits carry direction in bit 0.
/// Hypercalls carry their immediate in bits 0...15 and exceptions carry
/// their kind in bits 0...1 (1 undefined instruction, 2 misaligned program
/// counter, 3 unprotected access). These fields are the handling facts the
/// hypervisor cannot reconstruct reliably after the vCPU has advanced;
/// transfer values remain in the architectural register they use.
public func nestedTVISAExitQualification(_ exit: TVISAExit) -> UInt64 {
  switch exit {
  case .memoryFault(let fault):
    let operation: UInt64
    switch fault.operation {
    case .read: operation = 0
    case .write: operation = 1
    case .execute: operation = 2
    }
    let faultKind: UInt64
    switch fault.cause {
    case .unalignedAddress(_): faultKind = 1
    case .nonCanonical(_): faultKind = 2
    case .stage1Missing(_): faultKind = 3
    case .stage1Reserved(_): faultKind = 4
    case .stage1Permission(_, _): faultKind = 5
    case .stage1AccessState(_, _): faultKind = 6
    case .stage1Malformed(_): faultKind = 7
    case .stage2Missing(_): faultKind = 8
    case .stage2Permission(_, _): faultKind = 9
    case .memoryMissing(_): faultKind = 10
    case .invalidState: faultKind = 11
    case .unsupported: faultKind = 12
    case .limit: faultKind = 13
    }
    return operation | (UInt64(fault.width) << 8) | (UInt64(fault.register) << 16)
      | (fault.isPermission ? 1 << 24 : 0) | (faultKind << 25)
  case .portIO(let access):
    return UInt64(access.width) | (access.isWrite ? 1 << 8 : 0) | UInt64(access.port) << 16
  case .systemRegister(_, let isWrite, _):
    return isWrite ? 1 : 0
  case .hypercall(let immediate):
    return UInt64(immediate)
  case .exception(let exception):
    switch exception {
    case .undefinedInstruction: return 1
    case .misalignedProgramCounter: return 2
    case .unprotectedAccess: return 3
    }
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

/// The speculation principal one inner vCPU is on the machine it runs.
///
/// A guest's taken branches and its load and store data stay in the physical
/// CPU's predictor and buffers, and the `samplePredictor` and `sampleBuffers`
/// instructions report what a guest finds there that it did not put there
/// itself. The machine keys that ownership by guest identity, so the identity
/// one run carries decides which residue is foreign to it. An inner guest is
/// a different security principal from the outer guest hypervisor and from
/// every other inner vCPU: attributing inner writes to the outer identity
/// would make an inner guest's residue invisible to its siblings and to the
/// hypervisor, and would show the inner guest its host's residue as its own,
/// neither of which the machine it is nested under can produce.
///
/// The derivation is keyed by the inner address space — translation mode,
/// stage-one configuration and stage-one root, including the independent
/// aarch64 high-half bank when present — because that is the principal
/// boundary the residue question has. The register page cannot
/// key it: one outer vCPU has exactly one window page, which its hypervisor
/// reuses for every inner vCPU it ever runs, so page keying would conflate
/// every sibling inner guest into one principal. Two vCPUs of one inner
/// guest share one stage-one root and correctly share one principal across
/// entries and across outer vCPUs; two guests with different roots are
/// different principals. Guests a hypervisor deliberately runs in one
/// address space share memory outright, so residue visibility between them
/// is moot, and editing a root only ever makes old residue foreign — the
/// direction that cannot hide a leak. Bit 63 is always set; machine guest
/// identities are small numbers with the bit clear, so no inner principal
/// is ever an outer one.
public func nestedInnerGuestIdentity(
  outer: UInt64, translationMode: UInt64, stage1Configuration: UInt64, stage1Root: UInt64,
  stage1HighHalfConfiguration: UInt64 = 0, stage1HighHalfRoot: UInt64 = 0
) -> UInt64 {
  // Direct translation has no stage one: every direct-mode inner guest of
  // one outer guest shares the outer address space, so the ignored control
  // words must not manufacture distinct principals out of leftover writes.
  let keyingRoot = translationMode == 0 ? 0 : stage1Root
  let keyingConfiguration = translationMode == 0 ? 0 : stage1Configuration
  let keyingHighRoot = translationMode == 0 ? 0 : stage1HighHalfRoot
  let keyingHighConfiguration = translationMode == 0 ? 0 : stage1HighHalfConfiguration
  var z = outer ^ (keyingRoot &+ 0x9E37_79B9_7F4A_7C15)
  z = z &+ translationMode &* 0xBF58_476D_1CE4_E5B9
  z = z ^ keyingConfiguration &* 0x94D0_49BB_1331_11EB
  // Zero high-half words are the low-only encoding and therefore leave the
  // established principal unchanged. Once enabled the high bank is address-
  // space state exactly like TTBR0: two inner guests that differ only there
  // must not see one another's buffer or predictor residue.
  z = z &+ keyingHighRoot &* 0x9E37_79B9_7F4A_7C15
  z = z ^ keyingHighConfiguration &* 0xBF58_476D_1CE4_E5B9
  z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
  z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
  z = z ^ (z >> 31)
  return z | (UInt64(1) << 63)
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
  /// this call runs. `guestIdentity` is the outer guest's machine principal;
  /// the inner run never carries it, since the inner vCPU is a different
  /// principal (`nestedInnerGuestIdentity`).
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
          reason: .unadmittedFeature)))
    }
    if !supportsCounterScaling, control.state.counterScale != 1 << 32 {
      return .controlFailure(
        .control(NestedControlError(
          slot: NestedRegisterLayout.counterScale,
          value: control.state.counterScale,
          reason: .unadmittedFeature)))
    }

    let mode: NestedTranslationMode
    if control.translationMode == 0 {
      mode = .direct
    } else {
      guard NestedStageOneDescription.hasValidRoot(
        mode: control.translationMode,
        packedConfiguration: control.stage1Configuration,
        rootIntermediateAddress: control.stage1Root)
      else {
        return .controlFailure(
          .control(NestedControlError(
            slot: NestedRegisterLayout.stage1Root,
            value: control.stage1Root,
            reason: .badStageOneRoot)))
      }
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
      if control.stage1HighHalfEnabled {
        // Control validation has already proven both descriptions. Construct
        // them through the same public validator anyway: the run must fail as
        // malformed control rather than trusting a bit pattern because it was
        // read once, since the serialized lane is the only mutation exclusion.
        guard let highDescription = NestedStageOneDescription(
          mode: 1,
          packedConfiguration: control.stage1HighHalfConfiguration,
          rootIntermediateAddress: control.stage1HighHalfRoot),
          let bank = ArmStageOneBank(low: description, high: highDescription)
        else {
          return .controlFailure(
            .control(NestedControlError(
              slot: NestedRegisterLayout.stage1HighHalfConfiguration,
              value: control.stage1HighHalfConfiguration,
              reason: .badStageOneConfiguration)))
        }
        mode = .armStage1Bank(bank)
      } else {
        mode = .stage1(description)
      }
    }

    let bus = NestedTranslatedMemoryBus(
      mode: mode, memory: memory, stage2: stage2, privilege: control.privilege,
      protectionKey: UInt32(truncatingIfNeeded: control.x64ProtectionKey))
    var interpreter = TVISAInterpreter(
      hasPortIO: control.portIOEnabled,
      nestedVirtualizationEnabled: control.nestedExposed)
    var state = control.state
    let enteredExecuted = state.executed
    let exit = interpreter.run(
      state: &state, memory: bus, hardware: &hardware,
      instructionBudget: instructionBudget,
      guestIdentity: nestedInnerGuestIdentity(
        outer: guestIdentity, translationMode: control.translationMode,
        stage1Configuration: control.stage1Configuration, stage1Root: control.stage1Root,
        stage1HighHalfConfiguration: control.stage1HighHalfConfiguration,
        stage1HighHalfRoot: control.stage1HighHalfRoot))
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
