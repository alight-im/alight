import TarwinArchHostedMachine
import TarwinHVNested

// Nested virtualization's hardware port (Tarwin.md section 23.6 item 1,
// decisions AH-056 and HV-034). The hosted machine executes the outer guest
// and redirects the guest hypervisor's register-window accesses itself;
// tarwin-hv's nested engine executes the inner guest. The adapters here are
// only translations between those two real edges: they keep no shadow CPU,
// no shadow stage-two table and no copy of the nested contract.

/// Converts one hosted outer-guest exit into the architecture-neutral TVISA
/// exit the nested hardware coordinator consumes.
///
/// The conversion is total and mechanical. Width, register, value, access
/// direction and permission evidence remain the instruction's own evidence;
/// a missing stage-two page and a permission fault stay distinct, and x64
/// port-I/O data direction is never inverted. Host run-control exits remain
/// run-control exits rather than becoming architectural inner-guest events.
public func hostedNestedTVISAExit(_ exit: HostedGuestExit) -> TVISAExit {
  switch exit {
  case .stageTwoFault(let fault):
    let operation: NestedMemoryOperation
    if fault.access == .read {
      operation = .read
    } else if fault.access == .write {
      operation = .write
    } else {
      operation = .execute
    }
    return .memoryFault(
      TVISAMemoryFault(
        address: fault.address, operation: operation, isPermission: fault.isPermission,
        width: fault.width, register: fault.register, value: fault.value,
        cause: fault.isPermission
          ? .stage2Permission(fault.address, operation) : .stage2Missing(fault.address)))
  case .hypercall(let immediate):
    return .hypercall(immediate)
  case .systemRegister(let id, let isWrite, let register):
    return .systemRegister(id: id, isWrite: isWrite, register: register)
  case .portIO(let access):
    return .portIO(
      TVISAPortAccess(
        port: access.port, isWrite: access.isWrite, width: access.width,
        register: access.register, value: access.value))
  case .waitForInterrupt: return .waitForInterrupt
  case .hostInterrupt: return .hostInterrupt
  case .maintenance: return .maintenance
  case .exception(let exception):
    switch exception {
    case .undefinedInstruction: return .exception(.undefinedInstruction)
    case .misalignedProgramCounter: return .exception(.misalignedProgramCounter)
    case .unprotectedAccess: return .exception(.unprotectedAccess)
    }
  case .breakpoint: return .breakpoint
  case .shutdown: return .shutdown
  case .reset: return .reset
  case .budget: return .budget
  case .canceled: return .canceled
  case .nestedEntry: return .nestedEntry
  }
}

/// The outer vCPU half of `NestedOuterHardwareCPU` over hosted
/// virtualization hardware.
///
/// A composition using this adapter must already be executing on
/// `machineCPU` for the whole `NestedOuterHardwareCoordinator.run` call, for
/// example inside `HostedMachine.run(cpu:)`. Keeping that CPU context across
/// the whole composition is required rather than incidental: after the outer
/// hardware reports `nestedEntry`, the inner engine still needs the same
/// CPU's counter, predictor, interrupt and cancellation state. Reentering
/// the machine for each outer entry would drop exactly that context.
///
/// The adapter counts only outer instructions the hardware completed. In
/// particular `enterGuest` is not counted while it stands incomplete at
/// `.nestedEntry`; `completeNestedEntry` finishes it in the real outer CPU
/// state, after which the next hardware entry resumes behind it.
public struct HostedNestedOuterCPU: NestedOuterHardwareCPU {
  public let machineCPU: Int
  public let unit: HostedVirtualizationUnit
  public let space: HostedGuestSpace
  public let cpu: HostedGuestCPU
  public let identifier: UInt16

  public init(
    machineCPU: Int,
    unit: HostedVirtualizationUnit,
    space: HostedGuestSpace,
    cpu: HostedGuestCPU,
    identifier: UInt16
  ) {
    self.machineCPU = machineCPU
    self.unit = unit
    self.space = space
    self.cpu = cpu
    self.identifier = identifier
  }

  public mutating func enter(instructionBudget: UInt64) -> NestedOuterHardwareRun {
    precondition(
      unit.machine.currentCPU == machineCPU,
      "nested outer entry must execute on its hosted machine CPU")
    let before = cpu.instructionCount ?? 0
    guard let exit = unit.enter(
      cpu, space: space, identifier: identifier, instructionBudget: instructionBudget)
    else {
      preconditionFailure("the hosted machine refused a serialized nested outer entry")
    }
    let after = cpu.instructionCount ?? before
    return NestedOuterHardwareRun(
      exit: hostedNestedTVISAExit(exit), outerInstructionsExecuted: after &- before)
  }

  public mutating func completeNestedEntry() {
    precondition(
      unit.machine.currentCPU == machineCPU,
      "nested entry completion must execute on its hosted machine CPU")
    precondition(cpu.skipInstruction(), "nested entry did not leave a completable instruction")
  }
}

/// One caller-owned host memory window as the nested engine's physical
/// memory.
///
/// Hosted stage-two mappings store host addresses as the addresses of the
/// pages passed to `HostedGuestSpace.map`. This adapter uses the same
/// address namespace, so a translated nested access reaches exactly the
/// bytes the outer guest hardware used. The caller keeps the memory pinned
/// and outlives every mapping. Accesses are little-endian and naturally
/// aligned for word operations; byte-granularity operations are bounded
/// before their first byte moves.
public struct HostedNestedMemory: NestedPhysicalMemory, NestedByteMemory {
  public let baseHostAddress: UInt64
  public let byteCount: Int

  /// Makes a window whose first host address is the numeric address of
  /// `memory`, the same address a hosted stage-two map records.
  public init(memory: UnsafeMutableRawPointer, byteCount: Int) {
    baseHostAddress = UInt64(UInt(bitPattern: memory))
    self.byteCount = byteCount
  }

  private func pointer(_ hostAddress: UInt64, width: Int) -> UnsafeMutableRawPointer? {
    guard width >= 0, hostAddress >= baseHostAddress,
      UInt64(width) <= UInt64(byteCount),
      hostAddress - baseHostAddress <= UInt64(byteCount) - UInt64(width),
      let scalar = UInt(exactly: hostAddress)
    else { return nil }
    return UnsafeMutableRawPointer(bitPattern: scalar)
  }

  public func load64(_ hostAddress: UInt64) -> UInt64? {
    guard hostAddress & 7 == 0, let pointer = pointer(hostAddress, width: 8) else { return nil }
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
    }
    return value
  }

  public func store64(_ hostAddress: UInt64, _ value: UInt64) -> Bool {
    guard hostAddress & 7 == 0, let pointer = pointer(hostAddress, width: 8) else { return false }
    for index in 0..<8 {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
    return true
  }

  public func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64? {
    guard width > 0, width <= 8, let pointer = pointer(hostAddress, width: width) else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(pointer.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
    }
    return value
  }

  public func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool {
    guard width > 0, width <= 8, let pointer = pointer(hostAddress, width: width) else { return false }
    for index in 0..<width {
      pointer.storeBytes(
        of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
        toByteOffset: index, as: UInt8.self)
    }
    return true
  }
}

/// The hosted machine's real stage-two table as the nested engine's
/// translation input.
///
/// Every operation is a fresh table lookup in the `HostedGuestSpace`; this
/// adapter deliberately does not use or maintain the CPU cache real outer
/// guest execution uses. A write lookup nevertheless marks the hosted table
/// dirty, because the inner access it precedes is a real guest write in the
/// composed machine. Missing and permission outcomes stay distinct.
public struct HostedNestedStageTwo: NestedStageTwoSpace {
  public let space: HostedGuestSpace

  public init(space: HostedGuestSpace) {
    self.space = space
  }

  public func translate(
    intermediateAddress: UInt64,
    operation: NestedMemoryOperation
  ) -> NestedStageTwoOutcome {
    let access: HostedGuestAccess
    switch operation {
    case .read: access = .read
    case .write: access = .write
    case .execute: access = .execute
    }
    switch space.translation(at: intermediateAddress, for: access) {
    case .missing:
      return .missing(intermediateAddress: intermediateAddress)
    case .permission:
      return .permission(intermediateAddress: intermediateAddress, operation: operation)
    case .translated(let hostAddress, let hostedAccess):
      var permissions: NestedPermissions = []
      if hostedAccess.contains(.read) { permissions.insert(.read) }
      if hostedAccess.contains(.write) { permissions.insert(.write) }
      if hostedAccess.contains(.execute) { permissions.insert(.execute) }
      return .translated(hostAddress: hostAddress, permissions: permissions)
    }
  }
}

/// The hosted machine facts behind TVISA execution of an inner guest.
///
/// The inner guest is interpreted by the production nested engine, but it is
/// not executed against a test clock or scripted predictor. This adapter
/// binds the engine to the calling hosted CPU's machine counter, predictor
/// and buffer model, physical interrupt state and to the outer vCPU's one
/// cancellation latch. An optional interrupt file supplies direct-injection
/// behavior for compositions that model it; without one, list registers are
/// the only inner interrupt source. Nested confidential attestation remains
/// absent because the hosted unit does not admit the nested/confidential
/// combination.
public struct HostedNestedHardware: TVISAHardware {
  public let machine: HostedMachine
  public let outerCPU: HostedGuestCPU
  public let interruptFile: HostedGuestInterruptFile?

  public init(
    machine: HostedMachine,
    outerCPU: HostedGuestCPU,
    interruptFile: HostedGuestInterruptFile? = nil
  ) {
    self.machine = machine
    self.outerCPU = outerCPU
    self.interruptFile = interruptFile
  }

  public mutating func supportsConfidentialAttestation(guest _: UInt64) -> Bool {
    false
  }

  public mutating func machineCounter() -> UInt64 {
    machine.counter()
  }

  public mutating func trainPredictor(guest: UInt64, target: UInt64) {
    machine.trainGuestPredictor(guest: UInt(truncatingIfNeeded: guest), target: target)
  }

  public mutating func leaveDataInBuffers(_ value: UInt64, guest: UInt64) {
    machine.leaveGuestDataInBuffers(value, guest: UInt(truncatingIfNeeded: guest))
  }

  public mutating func sampleBuffers(guest: UInt64) -> UInt64 {
    machine.sampleGuestBuffers(guest: UInt(truncatingIfNeeded: guest))
  }

  public mutating func samplePredictor(guest: UInt64) -> UInt64 {
    machine.sampleGuestPredictor(guest: UInt(truncatingIfNeeded: guest))
  }

  public mutating func physicalInterruptPending() -> Bool {
    machine.physicalInterruptPendingForCurrentCPU()
  }

  public mutating func consumeCancelRequest() -> Bool {
    outerCPU.consumeExitRequest()
  }

  public mutating func hasFileInterrupt() -> Bool {
    interruptFile?.hasDeliverable ?? false
  }

  public mutating func claimFileInterrupt() -> UInt32? {
    interruptFile?.claimDeliverable()
  }
}
