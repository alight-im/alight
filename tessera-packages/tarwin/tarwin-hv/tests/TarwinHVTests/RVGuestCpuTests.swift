import Testing

@testable import TarwinHV

private struct TestRVProcessor: RVProcessor {
  var fields: [UInt32: UInt64] = [:]
  var time: UInt64 = 0
  var entries = 0
  var trapEntries = 1
  var result: RVEntryResult = .trap
  var text: [UInt64: UInt16] = [:]
  var devices: [UInt64] = []
  var resolveResult = false

  mutating func read(_ field: UInt32) -> UInt64 { fields[field] ?? 0 }

  mutating func write(_ field: UInt32, _ value: UInt64) { fields[field] = value }

  mutating func enter(registers: UnsafeMutablePointer<UInt64>) -> RVEntryResult {
    entries += 1
    guard entries <= trapEntries else { return .hostInterrupt }
    return result
  }

  func machineTime() -> UInt64 { time }

  func fetchInstruction(pc: UInt64) -> UInt16? { text[pc] }

  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer? { nil }

  func isDevice(physical: UInt64, width: UInt64) -> Bool {
    devices.contains { physical >= $0 && physical + width <= $0 + 0x1000 }
  }

  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool { resolveResult }
}

private func csrInstruction(_ csr: UInt64, kind: UInt64, rd: UInt64, source: UInt64) -> UInt32 {
  let encoded = ((csr & 0xfff) << 20) | ((source & 31) << 15)
    | ((kind & 7) << 12) | ((rd & 31) << 7) | 0x73
  return UInt32(truncatingIfNeeded: encoded)
}

private func put32(_ instruction: UInt32, at pc: UInt64, into processor: inout TestRVProcessor) {
  processor.text[pc] = UInt16(truncatingIfNeeded: instruction)
  processor.text[pc + 2] = UInt16(truncatingIfNeeded: instruction >> 16)
}

private func fixture() -> (
  cpu: RVGuestCpu, processor: TestRVProcessor, file: GuestInterruptFile,
  registers: UnsafeMutablePointer<UInt64>
) {
  let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: RVGuestCpu.registerWords)
  registers.initialize(repeating: 0, count: RVGuestCpu.registerWords)
  let configuration = RVGuestConfiguration(
    index: 0, cpuCount: 2, physicalBits: 48, timeHz: 1_000_000_000,
    timeDelta: 0, clockOrigin: 0)
  let cpu = RVGuestCpu(configuration: configuration, registers: registers)!
  let processor = TestRVProcessor()
  let file = GuestInterruptFile(lastID: 2047)!
  return (cpu, processor, file, registers)
}

private func exitRecord(_ outcome: RVRunOutcome) -> ExitRecord? {
  if case .exit(let record) = outcome { return record }
  return nil
}

@Test func rvRunPathReportsStoreMMIOAndCompletesItExactlyOnce() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[5] = 0x0123_4567_89ab_cdef
  processor.fields[RVHypervisorField.cause] = 23
  processor.fields[RVHypervisorField.hstatus] = 0xc0
  processor.fields[RVHypervisorField.stval] = 0x1000
  processor.fields[RVHypervisorField.htval] = 0x400
  // sw x5, 0(x0), a scalar four-byte store in the device aperture.
  processor.fields[RVHypervisorField.htinst] = 0x0050_2023
  processor.devices = [0x1000]

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .mmio)
  #expect(record?.write == true && record?.width == 4 && record?.registerIndex == 5)
  #expect(record?.data == 0x89ab_cdef && record?.address == 0x1000)
  #expect(cpu.pc == 0)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(cpu.pc == 4)
}

@Test func rvRunPathCompletesSignedLoadUsingTheDecoderWidth() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[RVHypervisorField.cause] = 21
  processor.fields[RVHypervisorField.hstatus] = 0xc0
  processor.fields[RVHypervisorField.stval] = 0x2000
  processor.fields[RVHypervisorField.htval] = 0x800
  // lb x7, 0(x0).
  processor.fields[RVHypervisorField.htinst] = 0x0000_0383
  processor.devices = [0x2000]

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .mmio && record?.write == false)
  #expect(record?.width == 1 && record?.registerIndex == 7)
  let missingLoad = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in })
  if case .incomplete = missingLoad {
  } else {
    Issue.record("a missing load value must stop before guest entry")
  }
  let suppliedLoad = cpu.completion.supply(0x80)
  #expect(suppliedLoad)
  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[7] == UInt64.max - 127)
  #expect(cpu.pc == 4)
}

@Test func rvRunPathEmulatesStimecmpAtomicallyAndExportsIt() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[5] = 0x1234
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrw stimecmp, x5 (CSRRW with rd=x0).
  put32(csrInstruction(0x14d, kind: 1, rd: 0, source: 5), at: 0, into: &processor)

  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(cpu.timer.compare == 0x1234)
  #expect(processor.fields[RVHypervisorField.timeCompare] == 0x1234)
  #expect(cpu.pc == 4)
  #expect(processor.entries == 2)
}

@Test func rvRunPathReadsVirtualTimeAndPreservesX0Discipline() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.time = 77
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrs x0, time, x0: a pure read whose destination is x0.
  put32(csrInstruction(0xc01, kind: 2, rd: 0, source: 0), at: 0, into: &processor)
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[0] == 0 && cpu.pc == 4)

  processor = TestRVProcessor()
  processor.time = 77
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrs x8, time, x0 returns machine time plus htimedelta.
  put32(csrInstruction(0xc01, kind: 2, rd: 8, source: 0), at: 4, into: &processor)
  cpu.pc = 4
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[8] == 77 && cpu.pc == 8)
}

@Test func rvRunPathUsesIMSICIndirectWindowAndClaimAtomically() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[5] = IMSICIndirectRegister.eie0
  registers[6] = 1 << 9
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  processor.trapEntries = 3
  // At pc 0 select EIE0, at pc 4 write identity nine's enable bit through
  // SIREG, and at pc 8 write STOPEI while reading the claimed identity.
  put32(csrInstruction(0x150, kind: 1, rd: 0, source: 5), at: 0, into: &processor)
  put32(csrInstruction(0x151, kind: 1, rd: 0, source: 6), at: 4, into: &processor)
  put32(csrInstruction(0x15c, kind: 1, rd: 7, source: 0), at: 8, into: &processor)
  let posted = file.post(9)
  #expect(posted)
  file.delivery = true

  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[7] == UInt64(9) << 16 | 9)
  #expect(file.top() == 0)
  #expect(cpu.pc == 12)
}

@Test func rvRunPathReportsPureCSRWriteAndCompletesItWithoutAValue() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[9] = 0xfeed_face_cafe_beef
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrw 0x180, x9: not one of the timer/IMSIC registers the kernel owns.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 1, rd: 0, source: 9))

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .systemRegister)
  #expect(record?.address == 0x180 && record?.write == true)
  #expect(record?.data == 0xfeed_face_cafe_beef && record?.registerIndex == 9)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(cpu.pc == 4)
}

@Test func rvRunPathCompletesDelegatedCSRReadIntoItsDestination() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrs x8, 0x180, x0 is one pure read with no write side effect.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 2, rd: 8, source: 0))

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .systemRegister && record?.write == false)
  #expect(record?.address == 0x180 && record?.registerIndex == 8)
  let missingRegister = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in })
  if case .incomplete = missingRegister {
  } else {
    Issue.record("a missing system-register value must stop before guest entry")
  }
  let suppliedRegister = cpu.completion.supply(0x5a5a)
  #expect(suppliedRegister)
  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[8] == 0x5a5a && cpu.pc == 4)
}

@Test func rvRunPathCompletesWFIExactlyOnceAndNeverSleepsWhenInterruptIsPending() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  _ = cpu.timer.writeCompare(1_000, at: 0) { _ in true }
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  processor.fields[RVHypervisorField.htinst] = 0x1050_0073

  let waiting = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(waiting?.reason == .wait)
  #expect(cpu.pc == 4 && !cpu.completion.owed)

  cpu.pc = 4
  _ = file.post(9)
  _ = file.setEnabled(9, true)
  file.delivery = true
  processor = TestRVProcessor()
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  processor.fields[RVHypervisorField.htinst] = 0x1050_0073
  let outcome = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  if case .preempted = outcome {
  } else {
    Issue.record("WFI with a pending interrupt must complete in the kernel and re-enter")
  }
  #expect(cpu.pc == 8 && processor.entries == 2)
}

@Test func rvRunPathForwardsForeignSBIAndHandlesTarwinKick() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[17] = 0x10
  processor.fields[RVHypervisorField.cause] = 10
  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .hypercall)
  #expect(record?.hypercall?.kind == .sbiEcall)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(cpu.pc == 4)

  cpu.pc = 4
  registers[17] = ParavirtualABI.sbiTarwin
  registers[16] = 0
  registers[10] = 1
  processor = TestRVProcessor()
  processor.fields[RVHypervisorField.cause] = 10
  var kicks: [Int] = []
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) {
    if case .kick(let target) = $0 { kicks.append(target) }
  }
  #expect(kicks == [1])
  #expect(registers[10] == 0 && cpu.pc == 8)
}

@Test func rvRunPathRegistersSBIStealTimeInKernel() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[17] = 0x53_5441
  registers[16] = 0
  registers[10] = 0x8000_1000
  registers[11] = 0
  registers[12] = 0
  processor.fields[RVHypervisorField.cause] = 10

  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[10] == 0 && registers[11] == 0)
  #expect(cpu.pc == 4)
}

@Test func rvRunPathHandlesDenseKernelCSRSequencesInLinearEntries() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  let count = 128
  processor.time = 41
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  processor.trapEntries = count
  for index in 0..<count {
    put32(
      csrInstruction(0xc01, kind: 2, rd: 8, source: 0),
      at: UInt64(index * 4), into: &processor)
  }

  _ = cpu.run(&processor, interruptFile: &file, slice: 1_000_000) { _ in }
  #expect(processor.entries == count + 1)
  #expect(cpu.pc == UInt64(count * 4))
  #expect(registers[8] == 41)
}

@Test func rvRunPathCancellationBecomesAnExitAndFailureQuarantines() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.result = .canceled
  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .canceled)

  processor.result = .failed
  let failure = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in })
  if case .failed = failure {
  } else {
    Issue.record("processor entry failure must quarantine the vCPU")
  }
  #expect(cpu.failed)
}
