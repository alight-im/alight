import KCore
import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private struct ArmTrap {
  var esr: UInt64
  var far: UInt64 = 0
  var hpfar: UInt64 = 0
  var advanceCounter: UInt64 = 1
  var registers: [(Int, UInt64)] = []
}

/// A processor that replays architectural AArch64 traps. It models only the
/// hardware boundary: the entry consumes and produces the register image,
/// ELR/SPSR are the values the run path wrote, and the list-register empty
/// bits clear exactly when an LR is written.
private struct ReplayArmProcessor: ArmProcessor {
  var traps: [ArmTrap]
  var counter: UInt64 = 0
  var fields: [UInt32: UInt64] = [ArmEL2Field.emptyListRegisters: 0xffff]
  var deviceBase: UInt64 = .max
  var record: UnsafeMutableRawPointer?
  var recordAddress: UInt64 = 0
  var entries = 0
  var forcedResults: [ArmEntryResult] = []
  var vmidInvalidations = 0
  var vpeWrites: [(redistributor: UInt64, value: UInt64)] = []
  var vpeParks: [(redistributor: UInt64, blocking: Bool)] = []
  var vpeParkWrites: [(redistributor: UInt64, value: UInt64)] = []
  var vpeCurrentPendingBase: UInt64 = 0
  var vpeParkReadback: UInt64 = 0
  var vpeParkFails = false
  var scalableVector: [UInt64]?

  mutating func read(_ field: UInt32) -> UInt64 { fields[field] ?? 0 }

  mutating func write(_ field: UInt32, _ value: UInt64) {
    fields[field] = value
    if field >= 0x100 && field < 0x110 {
      fields[ArmEL2Field.emptyListRegisters, default: 0] &= ~(UInt64(1) << UInt64(field - 0x100))
    }
  }

  mutating func enter(
    registers: UnsafeMutablePointer<UInt64>, spEL1: UnsafeMutablePointer<UInt64>
  ) -> ArmEntryResult {
    entries += 1
    if !forcedResults.isEmpty { return forcedResults.removeFirst() }
    guard !traps.isEmpty else { return .failed }
    let trap = traps.removeFirst()
    for (index, value) in trap.registers where index >= 0 && index < 31 {
      registers[index] = value
    }
    counter &+= trap.advanceCounter
    fields[ArmEL2Field.esr] = trap.esr
    fields[ArmEL2Field.far] = trap.far
    fields[ArmEL2Field.hpfar] = trap.hpfar
    return .trap
  }

  func physicalCounter() -> UInt64 { counter }

  func readGuest(physical: UInt64, width: Int) -> UInt64? { nil }

  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? {
    physical == recordAddress && length == StealTimeAccount.recordSize ? record : nil
  }

  func isDevice(physical: UInt64, width: UInt64) -> Bool {
    physical >= deviceBase && width <= 8
  }

  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { false }

  mutating func invalidateVMIDTranslations() {
    vmidInvalidations += 1
  }

  mutating func writeVpePendingBase(redistributor: UInt64, value: UInt64) {
    vpeWrites.append((redistributor, value))
    vpeCurrentPendingBase = value
  }

  mutating func parkVpePendingBase(redistributor: UInt64, blocking: Bool) -> UInt64? {
    vpeParks.append((redistributor, blocking))
    guard !vpeParkFails,
      let transition = GICv4Vpe.putTransition(
        currentReadback: vpeCurrentPendingBase, blocking: blocking)
    else { return nil }
    vpeParkWrites.append((redistributor, transition))
    vpeCurrentPendingBase = transition
    // Dirty and PendingLast are outcomes of the writeout, not preserved
    // control bits. The fixture's readback value supplies those two status
    // bits over an otherwise architecturally preserved transition sample.
    return (transition & ~((UInt64(1) << 61) | (UInt64(1) << 60))) | vpeParkReadback
  }

  mutating func captureSystem(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    for index in 0...22 { words[index] = fields[UInt32(0x1000 + index)] ?? 0 }
    return true
  }

  mutating func loadSystem(from words: UnsafeBufferPointer<UInt64>) -> Bool {
    for index in 0...22 { fields[UInt32(0x1000 + index)] = words[index] }
    return true
  }

  mutating func captureVector(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    for index in words.indices { words[index] = fields[UInt32(0x2000 + index)] ?? 0 }
    return true
  }

  mutating func loadVector(from words: UnsafeBufferPointer<UInt64>) -> Bool {
    for index in words.indices { fields[UInt32(0x2000 + index)] = words[index] }
    return true
  }

  mutating func captureScalableVector(
    into words: UnsafeMutableBufferPointer<UInt64>,
    configuration: ArmScalableVectorConfiguration
  ) -> Bool {
    if scalableVector == nil {
      scalableVector = [UInt64](repeating: 0, count: words.count)
      scalableVector!.withUnsafeMutableBufferPointer {
        ArmScalableVectorState.reset(into: $0, configuration: configuration)
      }
    }
    guard let scalableVector, scalableVector.count == words.count else { return false }
    for index in words.indices { words[index] = scalableVector[index] }
    return true
  }

  mutating func loadScalableVector(
    from words: UnsafeBufferPointer<UInt64>, configuration: ArmScalableVectorConfiguration
  ) -> Bool {
    scalableVector = [UInt64](repeating: 0, count: words.count)
    for index in words.indices { scalableVector![index] = words[index] }
    return true
  }
}

private func oneCpuGic() -> VGicv3 {
  var gic = VGicv3(cpuCount: 1) { _ in 0x0001_01 }!
  _ = gic.setAffinityRouting(true)
  gic.setDistributorEnabled(true)
  _ = gic.setRedistributorEnabled(0, true)
  _ = gic.setGroupEnables(0, group0: true, group1: true)
  return gic
}

private func hvcESR(immediate: UInt64 = 0) -> UInt64 {
  0x16 << 26 | 1 << 25 | immediate
}

private func wfiESR() -> UInt64 {
  1 << 26 | 1 << 25
}

private func systemESR(
  op0: UInt64, op1: UInt64, crn: UInt64, crm: UInt64, op2: UInt64,
  register: UInt64, write: Bool
) -> UInt64 {
  0x18 << 26 | 1 << 25 | op0 << 20 | op2 << 17 | op1 << 14 | crn << 10
    | register << 5 | crm << 1 | (write ? 0 : 1)
}

private func abortESR(
  register: UInt64, widthShift: UInt64, write: Bool, signExtend: Bool = false,
  wide: Bool = true, dfsc: UInt64 = 6
) -> UInt64 {
  0x24 << 26 | 3 << 24 | widthShift << 22 | (signExtend ? 1 << 21 : 0)
    | register << 16 | (wide ? 1 << 15 : 0) | (write ? 0x40 : 0) | dfsc
}

private final class ArmFixture {
  let registers: UnsafeMutablePointer<UInt64>
  let sp: UnsafeMutablePointer<UInt64>
  let record: UnsafeMutableRawPointer
  var cpu: ArmGuestCpu
  var processor: ReplayArmProcessor
  var gic: VGicv3

  init(traps: [ArmTrap], deviceBase: UInt64 = .max, stealRecord: UInt64 = 0, vmid: Bool = false) {
    registers = UnsafeMutablePointer<UInt64>.allocate(capacity: ArmGuestCpu.registerWords)
    sp = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    record = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 64)
    registers.initialize(repeating: 0, count: ArmGuestCpu.registerWords)
    sp.initialize(to: 0)
    record.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
    let configuration = ArmGuestConfiguration(
      index: 0, cpuCount: 1, physicalBits: 40, listRegisterCount: 4,
      counterHz: 24_000_000, counterOffset: 0, clockOrigin: 0,
      stealTimeRecord: stealRecord, vmid: vmid,
      scalableVector: ArmScalableVectorConfiguration(
        maximumVectorLengthBits: 128, maximumStreamingVectorLengthBits: 128))
    cpu = ArmGuestCpu(configuration: configuration, registers: registers, spEL1: sp)!
    processor = ReplayArmProcessor(
      traps: traps, deviceBase: deviceBase, record: record, recordAddress: stealRecord)
    gic = oneCpuGic()
  }

  deinit {
    registers.deallocate()
    sp.deallocate()
    record.deallocate()
  }
}

private func armMachine(
  traps: [ArmTrap], deviceBase: UInt64 = .max, stealRecord: UInt64 = 0, vmid: Bool = false,
  body: (ArmFixture) -> Void
) {
  body(ArmFixture(traps: traps, deviceBase: deviceBase, stealRecord: stealRecord, vmid: vmid))
}

@Test func armHypercallsKernelHandledThenWaitUsesExactCompletionShape() {
  armMachine(traps: [ArmTrap(esr: hvcESR()), ArmTrap(esr: wfiESR())]) {
    fixture in
    fixture.registers[0] = ParavirtualABI.smcccVersion
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected a wait exit")
      return
    }
    #expect(record.reason == .wait)
    #expect(fixture.registers[0] == 0x1_0001)
    #expect(fixture.cpu.pc == 8)
    #expect(!fixture.cpu.completion.owed)
    #expect(fixture.processor.entries == 2)
  }
}

@Test func armForwardedHypercallStaysAtTheTrappedInstructionUntilResumed() {
  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.registers[0] = 0x8400_0003  // PSCI belongs to the VMM, not the kernel.
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected a hypercall exit")
      return
    }
    #expect(record.reason == .hypercall)
    #expect(record.hypercall?.kind == .hvc && record.hypercall?.aarch32 == false)
    #expect(fixture.cpu.pc == 0 && fixture.cpu.completion.owed)
  }
}

@Test func armArchitecturalDebugTrapsAreDebugExitsWithSyndromeEvidence() {
  // Hardware breakpoint, watchpoint, software step, AArch32 BKPT/vector
  // catch and AArch64 BRK all report through the one debug reason; unlike a
  // WFI or system register they do not complete automatically on re-entry.
  for ec: UInt64 in [0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x38, 0x3a, 0x3c] {
    let syndrome = ec << 26 | 1 << 25 | 0x1234
    armMachine(traps: [ArmTrap(esr: syndrome)]) { fixture in
      let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
      guard case .exit(let record) = outcome else {
        Issue.record("expected a debug exit")
        return
      }
      #expect(record.reason == .debug)
      #expect(record.address == ec && record.data == syndrome)
      #expect(record.width == 0 && !record.write && record.registerIndex == 0)
      #expect(fixture.cpu.pc == 0 && !fixture.cpu.completion.owed)
    }
  }
}

@Test func armTimerSystemRegistersAreConsumedInTheKernel() {
  let writeCompare = ArmTrap(
    esr: systemESR(
      op0: 3, op1: 3, crn: 14, crm: 3, op2: 2, register: 0, write: true),
    registers: [(0, 1_000)])
  let writeControl = ArmTrap(
    esr: systemESR(
      op0: 3, op1: 3, crn: 14, crm: 3, op2: 1, register: 0, write: true),
    registers: [(0, 1)])
  let readControl = ArmTrap(
    esr: systemESR(
      op0: 3, op1: 3, crn: 14, crm: 3, op2: 1, register: 1, write: false))
  armMachine(traps: [writeCompare, writeControl, readControl, ArmTrap(esr: wfiESR())]) {
    fixture in
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected a wait exit")
      return
    }
    #expect(record.reason == .wait)
    #expect(fixture.registers[1] == 1)
    #expect(fixture.cpu.pc == 16)
    #expect(fixture.processor.read(ArmEL2Field.timerCompare) == 1_000)
    #expect(fixture.processor.read(ArmEL2Field.timerControl) == 1)
  }
}

@Test func armTimerExpiryIsPublishedThroughTheVgicListRegisters() {
  let writeCompare = ArmTrap(
    esr: systemESR(
      op0: 3, op1: 3, crn: 14, crm: 3, op2: 2, register: 0, write: true),
    registers: [(0, 8)])
  let writeControl = ArmTrap(
    esr: systemESR(
      op0: 3, op1: 3, crn: 14, crm: 3, op2: 1, register: 0, write: true),
    advanceCounter: 10, registers: [(0, 1)])
  armMachine(traps: [writeCompare, writeControl, ArmTrap(esr: hvcESR())]) {
    fixture in
    _ = fixture.gic.configurePPI(0, ArmVirtualTimer.interruptID, edgeTriggered: false)
    _ = fixture.gic.setPrivateEnabled(0, ArmVirtualTimer.interruptID, true)
    _ = fixture.gic.setPrivatePriority(0, ArmVirtualTimer.interruptID, 0x20)
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected the final hypercall exit")
      return
    }
    #expect(record.reason == .hypercall)
    let list = fixture.processor.read(ArmEL2Field.listRegister(0))
    #expect(list & 0x3ff == UInt64(ArmVirtualTimer.interruptID))
    #expect(list >> 62 & 1 == 1)
    #expect(fixture.processor.read(ArmEL2Field.emptyListRegisters) & 1 == 0)
  }
}

@Test func armMmioLoadRequiresItsSuppliedValueAndCompletesTheExactRegister() {
  let esr = abortESR(register: 5, widthShift: 2, write: false)
  let first = ArmTrap(
    esr: esr, far: 0x20, hpfar: 0x8000_00, advanceCounter: 1)
  armMachine(traps: [first, ArmTrap(esr: wfiESR())], deviceBase: 0x8000_0000) {
    fixture in
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let exit) = outcome else {
      Issue.record("expected an MMIO exit")
      return
    }
    #expect(exit.reason == .mmio)
    #expect(exit.address == 0x8000_0020 && exit.width == 4 && !exit.write)
    #expect(exit.registerIndex == 5)
    #expect(fixture.cpu.pc == 0 && fixture.cpu.completion.owed)

    let incomplete = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .incomplete = incomplete else {
      Issue.record("an unsupplied load must not enter")
      return
    }
    #expect(fixture.processor.entries == 1)

    let supplied32 = fixture.cpu.completion.supply(0x1122_3344)
    #expect(supplied32)
    let completed = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let wait) = completed else {
      Issue.record("expected the following wait exit")
      return
    }
    #expect(wait.reason == .wait)
    #expect(fixture.registers[5] == 0x1122_3344)
    #expect(fixture.cpu.pc == 8)
  }
}

@Test func armMmioSignExtensionAndNarrowStoresFollowTheArchitecturalSyndrome() {
  let load = ArmTrap(
    esr: abortESR(register: 6, widthShift: 0, write: false, signExtend: true, wide: false),
    far: 1, hpfar: 0x8000_00)
  armMachine(traps: [load, ArmTrap(esr: wfiESR())], deviceBase: 0x8000_0000) {
    fixture in
    _ = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    let supplied8 = fixture.cpu.completion.supply(0x80)
    #expect(supplied8)
    _ = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    #expect(fixture.registers[6] == 0xffff_ff80)

    fixture.registers[7] = 0x1234_5678_9abc_def0
    fixture.cpu.completion.redirected()
    fixture.cpu.pc = 0x100
    fixture.processor.traps = [
      ArmTrap(
        esr: abortESR(register: 7, widthShift: 1, write: true), far: 2,
        hpfar: 0x8000_00)
    ]
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let store) = outcome else {
      Issue.record("expected the MMIO store exit")
      return
    }
    #expect(store.write && store.width == 2 && store.data == 0xdef0)
    #expect(store.registerIndex == 7 && fixture.cpu.pc == 0x100)
  }
}

@Test func armUnhandledSystemRegisterIsAnExactExitNotAKernelEffect() {
  let esr = systemESR(
    op0: 3, op1: 0, crn: 1, crm: 2, op2: 3, register: 9, write: false)
  armMachine(traps: [ArmTrap(esr: esr)]) { fixture in
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected a system-register exit")
      return
    }
    let selector = UInt64(3) << 14 | UInt64(0) << 11 | UInt64(1) << 7 | UInt64(2) << 3 | 3
    #expect(record.reason == .systemRegister)
    #expect(record.address == selector && record.registerIndex == 9 && !record.write)
    #expect(fixture.cpu.pc == 0 && fixture.cpu.completion.owed)
  }
}


@Test func armHostInterruptIsOuterPreemptionAndDoesNotConsumeTheTrap() {
  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.registers[0] = 0x8400_0003
    fixture.processor.forcedResults = [.hostInterrupt]
    let first = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .preempted = first else {
      Issue.record("expected outer preemption")
      return
    }
    #expect(fixture.processor.entries == 1)
    #expect(fixture.processor.traps.count == 1)
    #expect(fixture.cpu.pc == 0 && !fixture.cpu.completion.owed)

    let second = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = second else {
      Issue.record("expected the replayed trap after preemption")
      return
    }
    #expect(record.reason == .hypercall)
    #expect(fixture.processor.entries == 2)
  }
}

@Test func armCancellationIsReportedAsRunControlNeverAGuestException() {
  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.processor.forcedResults = [.canceled]
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected a canceled run exit")
      return
    }
    #expect(record.reason == .canceled)
    #expect(!fixture.cpu.completion.owed)
    #expect(fixture.processor.traps.count == 1)
  }
}

@Test func armKernelHandledEntriesScaleWithoutAccumulatingCompletionState() {
  let traps = (0..<513).map { _ in
      ArmTrap(esr: hvcESR(), registers: [(0, ParavirtualABI.smcccVersion)])
    }
  armMachine(traps: traps) { fixture in
    // Every entry is the SMCCC version call. The last one is made unknown by
    // the trap-time register write, ending the slice as a forwarded hypercall.
    fixture.processor.traps[512].registers = [(0, 0x8400_0003)]
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 1_000_000) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected the final forwarded hypercall")
      return
    }
    #expect(record.reason == .hypercall)
    #expect(fixture.processor.entries == 513)
    #expect(fixture.cpu.pc == 2_048)
    #expect(fixture.cpu.completion.owed)
  }
}

@Test func armVmidRunLeasesMachineContextAndPreservesItAcrossMigration() throws {
  let machine = try #require(VmidMachine(cpus: 2, wideVMIDs: false, leases: 1))
  armMachine(traps: [], vmid: true) { fixture in
    fixture.processor.forcedResults = [.hostInterrupt, .hostInterrupt, .hostInterrupt]
    let first = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vmidLease: machine.leases[0], allocator: machine.allocator.pointee, cpu: 0, pause: {}
    ) { _ in }
    guard case .preempted = first else {
      Issue.record("the first VMID run did not enter and reach a host interrupt")
      return
    }
    let vmid = fixture.processor.fields[ArmEL2Field.vmid] ?? 0
    #expect(vmid != 0)
    #expect(fixture.processor.vmidInvalidations == 0)

    _ = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vmidLease: machine.leases[0], allocator: machine.allocator.pointee, cpu: 1, pause: {}
    ) { _ in }
    #expect(fixture.processor.fields[ArmEL2Field.vmid] == vmid)
    #expect(machine.leases[0].assigned()?.vmid == UInt16(truncatingIfNeeded: vmid))
    #expect(fixture.processor.entries == 2)
  }
}

@Test func armVmidMachineRefusesEntryWithoutAllocatorAndFlushesGenerationWrap() throws {
  armMachine(traps: [], vmid: true) { fixture in
    let outcome = fixture.cpu.run(&fixture.processor, controller: &fixture.gic, slice: 100) { _ in }
    guard case .failed = outcome else {
      Issue.record("a VMID machine entered without generation evidence")
      return
    }
    #expect(fixture.processor.entries == 0 && fixture.cpu.failed)
  }

  let machine = try #require(VmidMachine(cpus: 1, wideVMIDs: false, leases: 256))
  _ = machine.assign(0, on: 0)
  for lease in 1..<255 { _ = machine.assign(lease, on: 0) }
  _ = machine.assign(0, on: 0)
  armMachine(traps: [], vmid: true) { fixture in
    fixture.processor.forcedResults = [.hostInterrupt]
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vmidLease: machine.leases[255], allocator: machine.allocator.pointee, cpu: 0, pause: {}
    ) { _ in }
    guard case .preempted = outcome else {
      Issue.record("the generation-wrap VMID run did not enter")
      return
    }
    #expect(machine.allocator.pointee.currentGeneration() == 2)
    #expect(fixture.processor.vmidInvalidations == 1)
    #expect((fixture.processor.fields[ArmEL2Field.vmid] ?? 0) != 0)
    #expect(fixture.processor.entries == 1)
  }
}

private func vpeTarget(cpu: UInt32, redistributor: UInt64) -> GICv4VpeTarget {
  GICv4VpeTarget(cpu: cpu, redistributor: redistributor, itsList: 1)
}

@Test func armDirectInjectionPublishesAndParksVpeAcrossRun() {
  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.registers[0] = 0x8400_0003
    var vpe = GICv4Vpe(id: 0x123, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    let group1Only = fixture.gic.setGroupEnables(0, group0: false, group1: true)
    #expect(group1Only)
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 0, redistributor: 0x1_0000),
      moveVpe: { _ in false }
    ) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected the direct-injection run to reach its hypercall exit")
      return
    }
    #expect(record.reason == .hypercall)
    let load = (UInt64(1) << 63) | (UInt64(1) << 58) | 0x123
    #expect(fixture.processor.vpeWrites.count == 1)
    #expect(fixture.processor.vpeWrites[0].redistributor == 0x1_0000)
    #expect(fixture.processor.vpeWrites[0].value == load)
    #expect(fixture.processor.vpeParks.count == 1)
    #expect(fixture.processor.vpeParks[0].redistributor == 0x1_0000)
    #expect(!fixture.processor.vpeParks[0].blocking)
    #expect(fixture.processor.vpeParkWrites.count == 1)
    #expect(fixture.processor.vpeParkWrites[0].value == (UInt64(1) << 61) | (UInt64(1) << 58) | 0x123)
    #expect(vpe.residency == .parked && !vpe.pendingWhileParked)
    #expect(fixture.processor.entries == 1)
  }
}

@Test func armDirectInjectionRequestsDoorbellOnlyForHaltedVcpuAndKeepsPendingEvidence() {
  armMachine(traps: [ArmTrap(esr: wfiESR())]) { fixture in
    var vpe = GICv4Vpe(id: 7, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    fixture.processor.vpeParkReadback = UInt64(1) << 61
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 0, redistributor: 0x1_0000),
      moveVpe: { _ in false }
    ) { _ in }
    guard case .exit(let record) = outcome else {
      Issue.record("expected the direct-injection run to reach WFI")
      return
    }
    #expect(record.reason == .wait)
    #expect(fixture.processor.vpeParks.count == 1)
    #expect(fixture.processor.vpeParks[0].blocking)
    #expect(fixture.processor.vpeParkWrites[0].value & (UInt64(1) << 62) != 0)
    #expect(fixture.processor.vpeParkWrites[0].value & (UInt64(1) << 61) == 0)
    #expect(vpe.residency == .parked && vpe.pendingWhileParked)
    #expect(!fixture.cpu.interruptPending(controller: fixture.gic))
    #expect(fixture.cpu.interruptPending(controller: fixture.gic, vpe: vpe))
  }
}

@Test func armDirectInjectionMovesVpeBeforeEntryOnMigration() {
  armMachine(traps: []) { fixture in
    fixture.processor.forcedResults = [.hostInterrupt, .hostInterrupt]
    var vpe = GICv4Vpe(id: 9, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    var moves: [ItsCommand] = []
    let move = { (command: ItsCommand) -> Bool in
      moves.append(command)
      return true
    }
    _ = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 0, redistributor: 0x1_0000), moveVpe: move
    ) { _ in }
    #expect(moves.isEmpty)
    _ = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 1, redistributor: 0x2_0000), moveVpe: move
    ) { _ in }
    #expect(moves.count == 1)
    #expect(moves[0][0] & 0xff == 0x22)
    #expect(moves[0][1] >> 32 == 9)
    #expect(fixture.processor.vpeWrites.count == 2)
    #expect(fixture.processor.vpeWrites[0].redistributor == 0x1_0000)
    #expect(fixture.processor.vpeWrites[1].redistributor == 0x2_0000)
    #expect(fixture.processor.vpeParks.count == 2)
    #expect(vpe.residency == .parked && vpe.cpu == 1)
    #expect(fixture.processor.entries == 2)
  }
}

@Test func armDirectInjectionFailedMoveOrDirtyParkFailsClosedWithoutEntryDivergence() {
  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.registers[0] = 0x8400_0003
    var vpe = GICv4Vpe(id: 9, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    let moved = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 1, redistributor: 0x2_0000),
      moveVpe: { _ in false }
    ) { _ in }
    guard case .failed = moved else {
      Issue.record("a failed vPE migration entered the guest")
      return
    }
    #expect(fixture.processor.entries == 0)
    #expect(fixture.processor.vpeWrites.isEmpty && fixture.processor.vpeParks.isEmpty)
    #expect(vpe.residency == .parked && vpe.cpu == 0)
  }

  armMachine(traps: [ArmTrap(esr: hvcESR())]) { fixture in
    fixture.registers[0] = 0x8400_0003
    fixture.processor.vpeParkFails = true
    var vpe = GICv4Vpe(id: 9, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 0, redistributor: 0x1_0000),
      moveVpe: { _ in false }
    ) { _ in }
    guard case .failed = outcome else {
      Issue.record("a dirty vPE park was reported as a normal guest exit")
      return
    }
    #expect(fixture.processor.entries == 1)
    #expect(fixture.processor.vpeParks.count == 1)
    #expect(fixture.cpu.failed)
    #expect(vpe.residency == .resident(cpu: 0))
  }
}

@Test func armDirectInjectionDoesNotMoveVpeForExpiredSlice() {
  armMachine(traps: []) { fixture in
    var vpe = GICv4Vpe(id: 4, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    var moved = false
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 0,
      vpe: &vpe, target: vpeTarget(cpu: 1, redistributor: 0x2_0000),
      moveVpe: { _ in moved = true; return true }
    ) { _ in }
    guard case .preempted = outcome else {
      Issue.record("expected an expired slice to preempt without entry")
      return
    }
    #expect(!moved)
    #expect(fixture.processor.entries == 0)
    #expect(fixture.processor.vpeWrites.isEmpty && fixture.processor.vpeParks.isEmpty)
    #expect(vpe.residency == .parked && vpe.cpu == 0)
  }
}

@Test func armDirectInjectionParksVpeOnHostPreemption() {
  armMachine(traps: []) { fixture in
    fixture.processor.forcedResults = [.hostInterrupt]
    var vpe = GICv4Vpe(id: 4, doorbell: 8192)
    let mappedVpe = vpe.mapped(cpu: 0)
    #expect(mappedVpe)
    let outcome = fixture.cpu.run(
      &fixture.processor, controller: &fixture.gic, slice: 100,
      vpe: &vpe, target: vpeTarget(cpu: 0, redistributor: 0x1_0000),
      moveVpe: { _ in false }
    ) { _ in }
    guard case .preempted = outcome else {
      Issue.record("expected host preemption")
      return
    }
    #expect(fixture.processor.vpeParks.count == 1)
    #expect(!fixture.processor.vpeParks[0].blocking)
    #expect(vpe.residency == .parked && !vpe.pendingWhileParked)
  }
}

@Test func armStoppedExtendedAndVectorContextsRoundTripTransactionally() {
  let fixture = ArmFixture(traps: [])
  var image = [UInt64](repeating: 0, count: ArmExtendedRegisters.wordCount)
  image.withUnsafeMutableBufferPointer { ArmExtendedRegisters.reset(into: $0) }
  typealias R = ArmExtendedRegisters
  // 48-bit input addresses on both sides, 4K/16K granules and the fixture's
  // 40-bit intermediate physical size.
  image[R.tcr] = 16 | 16 << 16 | 2 << 30 | 2 << 32
  image[R.sctlr] = 0x30d0_0800
  image[R.mair] = 0x44ff_0400
  image[R.vbar] = 0x8000
  image[R.cntpCtl] = 3
  image[R.cntpCval] = 0x1234_5678
  image[R.cntvCtl] = 1
  image[R.cntvCval] = 0x4000
  image[R.cntvoff] = 0x2000
  image[R.par] = 7
  image[R.spEL0] = 0x9000
  image[R.activity] = R.halted
  image[R.clockOrigin] = 77

  let installed = image.withUnsafeBufferPointer {
    fixture.cpu.loadExtended(&fixture.processor, from: $0)
  }
  #expect(installed)
  #expect((fixture.processor.fields[0x1000 + UInt32(R.tcr)] ?? 0) == image[R.tcr])

  var captured = [UInt64](repeating: 0, count: ArmExtendedRegisters.wordCount)
  let complete = captured.withUnsafeMutableBufferPointer {
    fixture.cpu.captureExtended(&fixture.processor, into: $0, atCounter: 0x100)
  }
  #expect(complete)
  #expect(captured[R.sctlr] == image[R.sctlr] && captured[R.spEL0] == image[R.spEL0])
  #expect(captured[R.cntvCval] == image[R.cntvCval] && captured[R.cntvoff] == image[R.cntvoff])
  #expect(captured[R.activity] == image[R.activity] && captured[R.clockOrigin] == 77)
  #expect(fixture.cpu.validExtended(captured.withUnsafeBufferPointer { $0 }))

  var moved = image
  moved[R.stealTime] = 1
  let before = captured
  let refused = moved.withUnsafeBufferPointer {
    fixture.cpu.loadExtended(&fixture.processor, from: $0)
  }
  #expect(!refused)
  var after = [UInt64](repeating: 0, count: ArmExtendedRegisters.wordCount)
  _ = after.withUnsafeMutableBufferPointer {
    fixture.cpu.captureExtended(&fixture.processor, into: $0, atCounter: 0x100)
  }
  #expect(after == before)

  var vector = [UInt64](repeating: 0, count: ArmVectorState.wordCount)
  vector[1] = 0xfeed
  vector[ArmVectorState.fpcr] = 1 << 24
  #expect(vector.withUnsafeBufferPointer { fixture.cpu.loadVector(&fixture.processor, from: $0) })
  var vectorOut = [UInt64](repeating: 0, count: ArmVectorState.wordCount)
  #expect(vectorOut.withUnsafeMutableBufferPointer {
    fixture.cpu.captureVector(&fixture.processor, into: $0)
  })
  #expect(vectorOut == vector)
}

@Test func armGuestConfigurationRequiresScalableEvidenceCoherentWithFeatures() {
  let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: ArmGuestCpu.registerWords)
  let sp = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  registers.initialize(repeating: 0, count: ArmGuestCpu.registerWords)
  sp.initialize(to: 0)
  defer {
    registers.deallocate()
    sp.deallocate()
  }
  let scalable = ArmScalableVectorConfiguration(
    maximumVectorLengthBits: 128, maximumStreamingVectorLengthBits: 128)
  func configuration(
    _ features: ArmGuestFeatures, _ vector: ArmScalableVectorConfiguration?
  ) -> ArmGuestConfiguration {
    ArmGuestConfiguration(
      index: 0, cpuCount: 1, physicalBits: 40, listRegisterCount: 4,
      counterHz: 24_000_000, counterOffset: 0, clockOrigin: 0,
      features: features, scalableVector: vector)
  }
  func cpu(
    _ features: ArmGuestFeatures, _ vector: ArmScalableVectorConfiguration?
  ) -> ArmGuestCpu? {
    ArmGuestCpu(configuration: configuration(features, vector), registers: registers, spEL1: sp)
  }

  #expect(cpu([], nil) != nil)
  #expect(cpu([.sve2, .sme2], scalable) != nil)
  #expect(cpu(.sve2, nil) == nil)
  #expect(cpu(.sve2, ArmScalableVectorConfiguration(maximumVectorLengthBits: 128)) != nil)
  #expect(
    cpu([.sve2, .sme2], ArmScalableVectorConfiguration(maximumVectorLengthBits: 128)) == nil)
  #expect(cpu(.sme2, scalable) == nil)
  #expect(cpu([], scalable) == nil)
}

@Test func armStoppedScalableVectorContextRoundTripsTransactionally() {
  let fixture = ArmFixture(traps: [])
  let configuration = fixture.cpu.configuration.scalableVector!
  let mode = ArmScalableVectorState.zaEnabled
  var image = [UInt64](
    repeating: 0,
    count: ArmScalableVectorState.wordCount(configuration: configuration))
  image[ArmScalableVectorState.svcr] = mode
  image[ArmScalableVectorState.zcr] = 0
  image[ArmScalableVectorState.smcr] = ArmScalableVectorState.smcrEZT0
  let vector = ArmScalableVectorState.activeVectorImageRange(
    configuration: configuration)
  let za = ArmScalableVectorState.zaImageRange(configuration: configuration)!
  image[vector.lowerBound / 8] = 16
  image[za.lowerBound / 8] = 16
  image.withUnsafeMutableBytes { bytes in
    bytes[vector.lowerBound + 64] = 0x31
    bytes[za.upperBound - 8] = 0x71
  }
  #expect(image.withUnsafeBufferPointer { fixture.cpu.validScalableVector($0) })
  #expect(
    image.withUnsafeBufferPointer {
      fixture.cpu.loadScalableVector(&fixture.processor, from: $0)
    })

  var captured = [UInt64](repeating: 0, count: image.count)
  #expect(
    captured.withUnsafeMutableBufferPointer {
      fixture.cpu.captureScalableVector(&fixture.processor, into: $0)
    })
  #expect(captured == image)

  // A malformed input changes none of the previously installed state.
  var malformed = image
  malformed[ArmScalableVectorState.svcr] = 4
  #expect(
    !malformed.withUnsafeBufferPointer {
      fixture.cpu.loadScalableVector(&fixture.processor, from: $0)
    })
  var after = [UInt64](repeating: 0, count: image.count)
  #expect(
    after.withUnsafeMutableBufferPointer {
      fixture.cpu.captureScalableVector(&fixture.processor, into: $0)
    })
  #expect(after == image)
}
