import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV
import TarwinHVNested

// Nested virtualization validation (Tarwin.md section 23.6 item 1, decisions
// AH-056 and HV-034). The evidence is intentionally end to end rather than a
// register-page snapshot alone: real outer instructions run on hosted
// virtualization hardware, the production architecture-neutral engine runs
// the inner guest and both sides use the same bytes, stage-two table, dirty
// log, counter and cancellation edge.

private func nestedValidationWord(
  _ memory: UnsafeMutableRawPointer, at address: UInt64
) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    value |= UInt64(memory.load(fromByteOffset: Int(address) + index, as: UInt8.self))
      << UInt64(index * 8)
  }
  return value
}

private func nestedValidationWrite(
  _ memory: UnsafeMutableRawPointer, at address: UInt64, _ value: UInt64
) {
  for index in 0..<8 {
    memory.storeBytes(
      of: UInt8(truncatingIfNeeded: value >> UInt64(index * 8)),
      toByteOffset: Int(address) + index, as: UInt8.self)
  }
}

private func nestedValidationControl() -> UInt64 {
  NestedRegisterLayout.version
    | (UInt64(NestedArchitecture.x64VMX.rawValue) + 1) << NestedRegisterLayout.architectureShift
    | NestedRegisterLayout.interruptsMasked
}

/// `hv.nested-virtualization`: the production nested hardware outer runs an
/// inner guest through the same stage-two memory as the outer guest.
func makeHypervisorNestedVirtualizationCase() -> HostedCase {
  HostedCase(
    key: "hv.nested-virtualization", suite: HostedSuiteName.hypervisor,
    title: "hosted nested hardware outer and production inner engine",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard let unit = HostedVirtualizationUnit(machine: machine, nested: true, portIO: false)
    else {
      return .failed(
        "the machine refused nested virtualization",
        rows: ["hypervisor-behavior\tnested-virtualization\tcompleted-failed"])
    }
    let memoryBytes = 1 << 20
    let memory = UnsafeMutableRawPointer.allocate(byteCount: memoryBytes, alignment: 16384)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: memoryBytes)

    let registerPage: UInt64 = 0x8000
    let innerPC: UInt64 = 0x1_0000
    let space = unit.makeSpace()
    let mapped = space.map(
      0, host: memory, pageCount: memoryBytes / unit.pageBytes,
      access: [.read, .write, .execute])
    let pcSlot = UInt32(NestedRegisterLayout.programCounter) + HostedGuestCPU.nestedRegisterBase
    HostedGuestInstruction.assemble(
      [.readSystemRegister(id: pcSlot, register: 7), .enterGuest, .hypercall(9)], into: memory)
    HostedGuestInstruction.assemble([.hypercall(3)], into: memory + Int(innerPC))
    nestedValidationWrite(
      memory, at: registerPage + NestedRegisterLayout.formatControl * 8,
      nestedValidationControl())
    nestedValidationWrite(
      memory, at: registerPage + NestedRegisterLayout.interceptMask * 8,
      UInt64(1) << NestedExitCause.hypercall)
    nestedValidationWrite(
      memory, at: registerPage + NestedRegisterLayout.programCounter * 8, innerPC)
    nestedValidationWrite(
      memory, at: registerPage + NestedRegisterLayout.counterScale * 8, 1 << 32)

    let guest = HostedGuestCPU()
    let configured = mapped && guest.setProgramCounter(0)
      && unit.setNestedVirtualization(guest, registerPage: registerPage)
    guard configured else {
      return .failed(
        "the nested composition could not be built",
        rows: ["hypervisor-behavior\tnested-virtualization\tcompleted-failed"])
    }

    var outer = HostedNestedOuterCPU(
      machineCPU: 0, unit: unit, space: space, cpu: guest, identifier: 1)
    var hardware = HostedNestedHardware(machine: machine, outerCPU: guest)
    let stage2 = HostedNestedStageTwo(space: space)
    let nestedMemory = HostedNestedMemory(memory: memory, byteCount: memoryBytes)
    guard let coordinator = unit.hostedNestedCoordinator(for: .x64, registerPageBase: registerPage)
    else {
      return .failed(
        "the machine had no nested control architecture",
        rows: ["hypervisor-behavior\tnested-virtualization\tcompleted-failed"])
    }
    let result = machine.run(cpu: 0) {
      coordinator.run(
        cpu: &outer, stage2: stage2, memory: nestedMemory, hardware: &hardware,
        instructionBudget: .max, guestIdentity: 0x51)
    }

    let exitCause = nestedValidationWord(
      memory, at: registerPage + NestedRegisterLayout.exitCause * 8)
    let innerProgramCounter = nestedValidationWord(
      memory, at: registerPage + NestedRegisterLayout.programCounter * 8)
    let innerExecuted = nestedValidationWord(
      memory, at: registerPage + NestedRegisterLayout.executed * 8)
    let reflected = result == .exit(.hypercall(9))
    let innerRan = exitCause == NestedExitCause.hypercall && innerExecuted == 1
      && innerProgramCounter == innerPC + UInt64(HostedGuestInstruction.byteCount)
    let outerCompleted = guest.programCounter == 48
    let redirectObserved = guest.register(7) == innerPC
    let dirty = space.dirtyPageCount != 0

    let passed = reflected && innerRan && outerCompleted && redirectObserved && dirty
      && machine.frameFaultCount == 0
    if !reflected { failures.append("reflection") }
    if !innerRan { failures.append("inner-execution") }
    if !outerCompleted { failures.append("nested-entry-completion") }
    if !redirectObserved { failures.append("register-redirection") }
    if !dirty { failures.append("dirty-writeback") }
    rows.append("inner-execution\t\(innerRan ? "exact" : "wrong")")
    rows.append("reflection-completion\t\(reflected && outerCompleted ? "exact" : "wrong")")
    rows.append("stage-two-writeback\t\(dirty ? "shared" : "missing")")
    let evidence = rows + [
      "hypervisor-behavior\tnested-virtualization\t\(passed ? "completed-passed" : "completed-failed")"
    ]
    return passed
      ? .passed(
        "outer hardware and production nested engine composed over one stage-two memory",
        rows: evidence)
      : .failed(failures.joined(separator: ","), rows: evidence)
  }
}
