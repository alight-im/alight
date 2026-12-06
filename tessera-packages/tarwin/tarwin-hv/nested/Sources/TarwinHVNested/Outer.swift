/// The first system-register identifier backed by a nested register page.
/// This is the common TVISA nested-virtualization control window; architecture
/// adapters map their own virtualization registers onto these slots.
public let nestedTVISASystemRegisterBase: UInt32 = 0x8000_0000

public enum NestedOuterRunResult: Equatable, Sendable {
  /// The run stopped at an outer-guest exit, or at an inner-guest exit the
  /// outer VMM intercepts. The inner exit's detail is already in the register
  /// page as well; the reflection decision is not reclassified here.
  case exit(TVISAExit)
  /// Entering the inner guest could not even form its control state.
  case controlFailure(EitherFault)
  /// The inner guest ran but its register page could not be written back.
  case writebackFailure(NestedFault, exit: TVISAExit)
  /// The register page address or bytes are not a valid aligned guest page.
  case unsupported
}

func nestedFaultAddress(_ fault: NestedFault, fallback: UInt64) -> UInt64 {
  switch fault {
  case .unalignedAddress(let address), .nonCanonical(let address),
    .stage1Missing(let address), .stage1Reserved(let address),
    .stage1Permission(let address, _), .stage1AccessState(let address, _),
    .stage1Malformed(let address),
    .stage2Missing(let address), .stage2Permission(let address, _),
    .memoryMissing(let address):
    return address
  case .invalidState, .unsupported, .limit:
    return fallback
  }
}

func nestedFaultIsPermission(_ fault: NestedFault) -> Bool {
  switch fault {
  case .stage1Permission, .stage2Permission: return true
  default: return false
  }
}

/// The outer-guest memory fault caused by reading a nested control page.
/// Forming an inner CPU is not a virtualization-control error when the page
/// itself cannot be read: the access is an ordinary outer data read with no
/// guest destination register or transfer width.
func nestedOuterControlReadFault(_ fault: NestedFault, registerPageBase: UInt64) -> TVISAMemoryFault {
  TVISAMemoryFault(
    address: nestedFaultAddress(fault, fallback: registerPageBase), operation: .read,
    isPermission: nestedFaultIsPermission(fault), width: 0,
    register: 0, value: 0, cause: fault)
}

/// The hardware port an inner vCPU observes. Every fact is the machine's own
/// except the counter: a guest hypervisor programs the inner counter scale
/// and offset against the time it itself observes, which is the outer vCPU's
/// virtual counter, never the raw machine counter. Scaling the machine count
/// only by the inner control would bypass the outer virtualization of time
/// for every guest the hypervisor runs, so the two layers compose exactly as
/// the outer vCPU's own `readCounter` defines them. The base port is copied
/// in and written back around the inner run, so cancellation, interrupt and
/// buffer state the inner run mutates are never lost.
struct NestedCounterComposingHardware<H: TVISAHardware>: TVISAHardware {
  var base: H
  let outerScale: UInt64
  let outerOffset: UInt64

  mutating func machineCounter() -> UInt64 {
    TVISAInterpreter.scaledCounter(base.machineCounter(), multiplier: outerScale)
      &- outerOffset
  }
  mutating func trainPredictor(guest: UInt64, target: UInt64) {
    base.trainPredictor(guest: guest, target: target)
  }
  mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64) {
    base.leaveDataInBuffers(value, guest: guest)
  }
  mutating func sampleBuffers(guest: UInt64) -> UInt64 { base.sampleBuffers(guest: guest) }
  mutating func samplePredictor(guest: UInt64) -> UInt64 { base.samplePredictor(guest: guest) }
  mutating func physicalInterruptPending() -> Bool { base.physicalInterruptPending() }
  mutating func consumeCancelRequest() -> Bool { base.consumeCancelRequest() }
  mutating func hasFileInterrupt() -> Bool { base.hasFileInterrupt() }
  mutating func claimFileInterrupt() -> UInt32? { base.claimFileInterrupt() }

  /// Confidential evidence is machine evidence of the underlying port, not
  /// counter state. The composition must forward both admission and report
  /// generation, or nesting would silently strip the confidential capability.
  mutating func supportsConfidentialAttestation(guest: UInt64) -> Bool {
    base.supportsConfidentialAttestation(guest: guest)
  }
  mutating func attestationReport(
    guest: UInt64, challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    base.attestationReport(guest: guest, challenge: challenge)
  }
}

/// Publish one exit from a nested outer run under the same cancellation
/// contract as the TVISA interpreter itself. The interpreter checks while it
/// runs and when an instruction exit first forms; this final check closes the
/// window in which the coordinator services a register-page access, reflects
/// an inner exit or reaches a budget boundary it synthesized itself. A cancel
/// already consumed inside the interpreter is not polled again.
func publishedNestedExit<H: TVISAHardware>(
  _ exit: TVISAExit, hardware: inout H
) -> TVISAExit {
  guard exit != .canceled else { return exit }
  return hardware.consumeCancelRequest() ? .canceled : exit
}

/// Runs one outer TVISA vCPU with nested virtualization enabled. The
/// coordinator implements the two pieces of nested semantics the hardware
/// leaves to Tarwin: system registers in the control window are ordinary
/// little-endian memory accesses to the guest hypervisor's register page, and
/// `enterGuest` transfers control to the nested engine. Both are invisible to
/// the outer VMM unless the memory access itself faults or the inner exit is
/// one the outer VMM intercepts.
public struct NestedOuterCoordinator: Sendable {
  public let architecture: NestedArchitecture
  public let registerPageBase: UInt64
  public let registerPageBytes: UInt64
  public let engine: NestedVirtualizationEngine

  public init(
    architecture: NestedArchitecture,
    registerPageBase: UInt64,
    registerPageBytes: UInt64 = 4096,
    outerInterceptMask: UInt64 = 0,
    supportsPortIO: Bool = false,
    supportsCounterScaling: Bool = true
  ) {
    self.architecture = architecture
    self.registerPageBase = registerPageBase
    self.registerPageBytes = registerPageBytes
    engine = NestedVirtualizationEngine(
      architecture: architecture, outerInterceptMask: outerInterceptMask,
      supportsPortIO: supportsPortIO, supportsCounterScaling: supportsCounterScaling)
  }

  private func registerPage() -> NestedRegisterPage? {
    NestedRegisterPage(
      baseIntermediateAddress: registerPageBase, pageBytes: registerPageBytes)
  }

  private func nestedSlot(_ id: UInt32, page: NestedRegisterPage) -> UInt64? {
    guard id >= nestedTVISASystemRegisterBase else { return nil }
    let slot = UInt64(id - nestedTVISASystemRegisterBase)
    return slot < page.slotCount ? slot : nil
  }

  private func memoryFault(
    _ fault: NestedFault, address: UInt64, operation: NestedMemoryOperation,
    width: Int, register: Int, value: UInt64
  ) -> TVISAMemoryFault {
    TVISAMemoryFault(
      address: nestedFaultAddress(fault, fallback: address), operation: operation,
      isPermission: nestedFaultIsPermission(fault), width: width,
      register: register, value: value, cause: fault)
  }

  /// Services one nested-window system-register instruction. True means the
  /// instruction completed and the caller skips it; false means it is not in
  /// the window. A memory fault is returned in the exact shape of the data
  /// access the instruction made.
  private func serviceSystemRegister<M: NestedPhysicalMemory, S: NestedStageTwoSpace>(
    id: UInt32, isWrite: Bool, register: Int,
    state: inout TVISAGuestState,
    page: NestedRegisterPage, stage2: S, memory: M
  ) -> Result<Bool, TVISAMemoryFault> {
    guard let slot = nestedSlot(id, page: page) else { return .success(false) }
    let address = registerPageBase + slot * 8
    if isWrite {
      let value = state.registers[register]
      if let fault = page.store(slot: slot, value: value, stage2: stage2, memory: memory) {
        return .failure(memoryFault(
          fault, address: address, operation: .write, width: 8,
          register: register, value: value))
      }
    } else {
      switch page.load(slot: slot, stage2: stage2, memory: memory) {
      case .failure(let fault):
        return .failure(memoryFault(
          fault, address: address, operation: .read, width: 8,
          register: register, value: 0))
      case .success(let value):
        state.registers[register] = value
      }
    }
    return .success(true)
  }

  /// Runs the outer vCPU. Nested register-page operations and reflected inner
  /// exits are consumed inside the run; every other exit is reported exactly
  /// as TVISA produces it. Cancellation is checked again at this wrapper's
  /// publication boundary, so work done inside the wrapper cannot reopen a
  /// race against the run contract.
  public func run<M: NestedPhysicalMemory & NestedByteMemory, S: NestedStageTwoSpace, H: TVISAHardware>(
    state: inout TVISAGuestState,
    stage2: S,
    memory: M,
    hardware: inout H,
    instructionBudget: UInt64 = .max,
    guestIdentity: UInt64 = 0
  ) -> NestedOuterRunResult {
    guard let page = registerPage() else { return .unsupported }
    let outerBus = NestedTranslatedMemoryBus(
      mode: .direct, memory: memory, stage2: stage2, privilege: .supervisor)
    var interpreter = TVISAInterpreter(
      hasPortIO: engine.supportsPortIO, nestedVirtualizationEnabled: true)
    var remaining = instructionBudget

    while true {
      let before = state.executed
      let exit = interpreter.run(
        state: &state, memory: outerBus, hardware: &hardware,
        instructionBudget: remaining, guestIdentity: guestIdentity)
      let executed = state.executed &- before
      remaining = executed >= remaining ? 0 : remaining - executed

      switch exit {
      case .systemRegister(let id, let isWrite, let register):
        switch serviceSystemRegister(
          id: id, isWrite: isWrite, register: register,
          state: &state, page: page, stage2: stage2, memory: memory)
        {
        case .failure(let fault):
          return .exit(publishedNestedExit(.memoryFault(fault), hardware: &hardware))
        case .success(false):
          return .exit(publishedNestedExit(exit, hardware: &hardware))
        case .success(true):
          state.skipInstruction()
          state.executed &+= 1
          remaining = remaining == 0 ? 0 : remaining - 1
          if remaining == 0 {
            return .exit(publishedNestedExit(.budget, hardware: &hardware))
          }
          continue
        }

      case .nestedEntry:
        // The nested-entry instruction is itself machine work. Reserve its
        // quantum before giving the rest of the budget to the inner vCPU:
        // counting only reflected completions would let one enterGuest plus
        // its inner instructions consume more than the caller's budget. The
        // outer instruction count below is separate and still advances only
        // when a reflected exit completes the instruction.
        remaining &-= 1
        var composing = NestedCounterComposingHardware(
          base: hardware, outerScale: state.counterScale, outerOffset: state.counterOffset)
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
            // Reading the register page is part of the outer guest's own
            // memory access footprint. Its stage-two failure is the read
            // fault the outer VMM must service, with no fabricated guest
            // destination register; only malformed control is a nested-entry
            // failure.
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
          // A reflected exit completes the outer guest hypervisor's
          // enterGuest. The hypervisor reads the cause and the inner state
          // from its register page and resumes after the instruction. Its
          // budget quantum was reserved before the inner run; instructions
          // the inner vCPU executed are budgeted machine work but are not
          // instructions of the outer vCPU.
          state.skipInstruction()
          state.executed &+= 1
          remaining = innerInstructions >= remaining ? 0 : remaining - innerInstructions
          if remaining == 0 {
            return .exit(publishedNestedExit(.budget, hardware: &hardware))
          }
          continue
        }

      default:
        return .exit(publishedNestedExit(exit, hardware: &hardware))
      }
    }
  }
}
