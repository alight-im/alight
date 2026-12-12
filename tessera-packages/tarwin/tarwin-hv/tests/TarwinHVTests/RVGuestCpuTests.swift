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
  var vmidInvalidations = 0
  var captureVectorResult = true
  var loadVectorResult = true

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

  mutating func invalidateVMIDTranslations() {
    vmidInvalidations += 1
  }

  mutating func captureSystem(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    for index in 0...9 { words[index] = fields[UInt32(0x1000 + index)] ?? 0 }
    words[RVExtendedRegisters.timeDelta] = fields[RVHypervisorField.timeDelta] ?? 0
    return true
  }

  mutating func loadSystem(from words: UnsafeBufferPointer<UInt64>) -> Bool {
    for index in 0...9 { fields[UInt32(0x1000 + index)] = words[index] }
    fields[RVHypervisorField.timeDelta] = words[RVExtendedRegisters.timeDelta]
    return true
  }

  mutating func captureVector(into words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard captureVectorResult else { return false }
    for index in words.indices { words[index] = fields[UInt32(0x2000 + index)] ?? 0 }
    return true
  }

  mutating func loadVector(from words: UnsafeBufferPointer<UInt64>) -> Bool {
    guard loadVectorResult else { return false }
    for index in words.indices { fields[UInt32(0x2000 + index)] = words[index] }
    return true
  }

  mutating func captureVectorUnit(
    into words: UnsafeMutableBufferPointer<UInt64>, vlenb: Int
  ) -> Bool {
    for index in words.indices { words[index] = fields[UInt32(0x3000 + index)] ?? 0 }
    return true
  }

  mutating func loadVectorUnit(from words: UnsafeBufferPointer<UInt64>, vlenb: Int) -> Bool {
    for index in words.indices { fields[UInt32(0x3000 + index)] = words[index] }
    return true
  }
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

private func fixture(
  vmid: Bool = false, physicalBits: UInt8 = 48, features: RVGuestFeatures = .all,
  vectorVlenb: Int = 16, vectorElen: UInt64 = 64, asidBits: UInt8 = 0,
  pointerMask16: Bool = false
) -> (
  cpu: RVGuestCpu, processor: TestRVProcessor, file: GuestInterruptFile,
  registers: UnsafeMutablePointer<UInt64>
) {
  let registers = UnsafeMutablePointer<UInt64>.allocate(capacity: RVGuestCpu.registerWords)
  registers.initialize(repeating: 0, count: RVGuestCpu.registerWords)
  let vectorUnit = RVVectorUnitConfiguration(vlenb: vectorVlenb, elen: vectorElen)!
  let configuration = RVGuestConfiguration(
    index: 0, cpuCount: 2, physicalBits: physicalBits, timeHz: 1_000_000_000,
    timeDelta: 0, clockOrigin: 0, features: features, vectorUnit: vectorUnit,
    asidBits: asidBits, pointerMask16: pointerMask16, vmid: vmid)
  let cpu = RVGuestCpu(configuration: configuration, registers: registers)!
  let processor = TestRVProcessor()
  let file = GuestInterruptFile(lastID: 2047)!
  return (cpu, processor, file, registers)
}

private func exitRecord(_ outcome: RVRunOutcome) -> ExitRecord? {
  if case .exit(let record) = outcome { return record }
  return nil
}

@Test func rvBreakpointTrapIsADebugExitWithTrapInstructionEvidence() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[RVHypervisorField.cause] = 3
  // EBREAK's transformed instruction encoding is evidence where the hart
  // supplies it. A zero htinst is equally legal hardware evidence for a
  // trigger match, so the run path must not depend on decoding it.
  processor.fields[RVHypervisorField.htinst] = 0x0010_0073

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .debug)
  #expect(record?.address == 3 && record?.data == 0x0010_0073)
  #expect(record?.width == 0 && record?.write == false && record?.registerIndex == 0)
  #expect(cpu.pc == 0 && !cpu.completion.owed)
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

@Test func rvRunPathReportsFloatingPointStoreMMIOFromArchitecturalState() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[UInt32(0x2000 + 6)] = 0xdead_beef_8123_4567
  processor.fields[RVHypervisorField.cause] = 23
  processor.fields[RVHypervisorField.hstatus] = 0xc0
  processor.fields[RVHypervisorField.stval] = 0x1000
  processor.fields[RVHypervisorField.htval] = 0x400
  // fsw f6, 0(x0). The store transfers the low word and ignores the upper
  // NaN-boxing bits of the architectural f-register image.
  processor.fields[RVHypervisorField.htinst] = 0x0060_2027
  processor.devices = [0x1000]

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .mmio && record?.write == true)
  #expect(record?.width == 4 && record?.registerIndex == rvMMIOFloatingRegisterBase + 6)
  #expect(record?.data == 0x8123_4567 && record?.address == 0x1000)
  #expect(processor.fields[UInt32(0x2000 + 6)] == 0xdead_beef_8123_4567)
}

@Test func rvRunPathCompletesFloatingPointLoadAsOneAtomicImage() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[UInt32(0x2000 + 4)] = 0x1111_2222_3333_4444
  processor.fields[UInt32(0x2000 + RVVectorState.fcsr)] = 0x1f
  processor.fields[RVHypervisorField.cause] = 21
  processor.fields[RVHypervisorField.hstatus] = 0xc0
  processor.fields[RVHypervisorField.stval] = 0x2000
  processor.fields[RVHypervisorField.htval] = 0x800
  // flw f3, 0(x0).
  processor.fields[RVHypervisorField.htinst] = 0x0000_2187
  processor.devices = [0x2000]

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .mmio && record?.write == false)
  #expect(record?.width == 4 && record?.registerIndex == rvMMIOFloatingRegisterBase + 3)
  let suppliedFloatingLoad = cpu.completion.supply(0x8123_4567)
  #expect(suppliedFloatingLoad)
  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }

  #expect(processor.fields[UInt32(0x2000 + 3)] == 0xffff_ffff_8123_4567)
  #expect(processor.fields[UInt32(0x2000 + 4)] == 0x1111_2222_3333_4444)
  #expect(processor.fields[UInt32(0x2000 + RVVectorState.fcsr)] == 0x1f)
  #expect(cpu.pc == 4)
}

@Test func rvRunPathFailsClosedWhenFloatingPointStateCannotBeCapturedOrLoaded() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.captureVectorResult = false
  processor.fields[RVHypervisorField.cause] = 23
  processor.fields[RVHypervisorField.hstatus] = 0xc0
  processor.fields[RVHypervisorField.stval] = 0x1000
  processor.fields[RVHypervisorField.htval] = 0x400
  processor.fields[RVHypervisorField.htinst] = 0x0060_2027
  processor.devices = [0x1000]

  if case .failed = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in }) {
  } else {
    Issue.record("a floating-point store without architectural state must not become an MMIO effect")
  }
  #expect(!cpu.completion.owed)

  var second = fixture()
  defer { second.registers.deallocate() }
  second.processor.fields[RVHypervisorField.cause] = 21
  second.processor.fields[RVHypervisorField.hstatus] = 0xc0
  second.processor.fields[RVHypervisorField.stval] = 0x2000
  second.processor.fields[RVHypervisorField.htval] = 0x800
  second.processor.fields[RVHypervisorField.htinst] = 0x0000_2187
  second.processor.devices = [0x2000]
  _ = exitRecord(second.cpu.run(&second.processor, interruptFile: &second.file, slice: 100) { _ in })
  let suppliedSecondLoad = second.cpu.completion.supply(0x8123_4567)
  #expect(suppliedSecondLoad)
  second.processor.loadVectorResult = false
  second.processor.fields[RVHypervisorField.cause] = 0
  if case .failed = second.cpu.run(
    &second.processor, interruptFile: &second.file, slice: 100, effect: { _ in }
  ) {
  } else {
    Issue.record("a floating-point load image that cannot be installed must fail the vCPU")
  }
  #expect(second.cpu.pc == 0)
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

@Test func rvRunPathComposesCSRWriteWithItsArchitecturalRead() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[9] = 0x1234_5678_9abc_def0
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrw x7, 0x180, x9 has an ordered read and write. Neither is an
  // exception merely because one exit record cannot carry both at once.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 1, rd: 7, source: 9))

  let read = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(read?.reason == .systemRegister && read?.write == false)
  #expect(read?.address == 0x180 && read?.registerIndex == 7)
  #expect(read?.data == 0 && cpu.pc == 0)

  let missing = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in })
  if case .incomplete = missing {
  } else {
    Issue.record("the first half of a split CSR operation must wait for its read value")
  }
  let suppliedPairRead = cpu.completion.supply(0xfeed_0000_0000_0042)
  #expect(suppliedPairRead)

  let write = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(write?.reason == .systemRegister && write?.write == true)
  #expect(write?.address == 0x180 && write?.registerIndex == 9)
  #expect(write?.data == 0x1234_5678_9abc_def0)
  #expect(registers[7] == 0 && cpu.pc == 0)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[7] == 0xfeed_0000_0000_0042)
  #expect(cpu.pc == 4)
}

@Test func rvRunPathComputesCSRSetAndClearWritesFromTheReadValue() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  registers[9] = 0x0f
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrs x8, 0x180, x9: the write is the supplied old value with the x9
  // bits set, not the raw register operand.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 2, rd: 8, source: 9))

  let read = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(read?.reason == .systemRegister && read?.write == false)
  let suppliedSetRead = cpu.completion.supply(0x30)
  #expect(suppliedSetRead)
  let write = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(write?.write == true && write?.data == 0x3f)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[8] == 0x30 && cpu.pc == 4)

  cpu.pc = 4
  registers[9] = 0x03
  processor = TestRVProcessor()
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrc x0, 0x180, x9 discards its read architecturally, but the clear
  // value still depends on that read, so the ordered pair is required even
  // when rd is x0.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 3, rd: 0, source: 9))
  put32(csrInstruction(0x180, kind: 3, rd: 0, source: 9), at: 4, into: &processor)

  let clearRead = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(clearRead?.write == false && clearRead?.registerIndex == 0)
  let suppliedClearRead = cpu.completion.supply(0x37)
  #expect(suppliedClearRead)
  let clearWrite = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(clearWrite?.write == true && clearWrite?.data == 0x34)
  #expect(clearWrite?.registerIndex == 0)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[0] == 0 && cpu.pc == 8)
}

@Test func rvRunPathDoesNotComposeCSRPairWithoutVirtualInstructionEvidence() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[RVHypervisorField.cause] = 22
  // Without both HSTATUS virtualization-control bits the CSR bytes are not
  // evidence of a delegable VS virtual-instruction trap.
  processor.fields[RVHypervisorField.hstatus] = 0x100
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 1, rd: 7, source: 9))

  let record = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(record?.reason == .exception)
  #expect(record?.write == false && record?.registerIndex == 0)
  #expect(!cpu.completion.owed)
}

@Test func rvRunPathComposesCSRImmediateOperationsWithoutRegisterAuthority() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrsi x6, 0x180, 3 has no source register. Its write half therefore
  // carries zero in the register word even though its read still targets x6.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 6, rd: 6, source: 3))

  let read = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(read?.write == false && read?.registerIndex == 6)
  let suppliedImmediateRead = cpu.completion.supply(0x40)
  #expect(suppliedImmediateRead)
  let write = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(write?.write == true && write?.data == 0x43 && write?.registerIndex == 0)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[6] == 0x40 && cpu.pc == 4)

  cpu.pc = 4
  processor = TestRVProcessor()
  processor.fields[RVHypervisorField.cause] = 22
  processor.fields[RVHypervisorField.hstatus] = 0x180
  // csrrwi x5, 0x180, 2 writes the immediate exactly; its nonzero rd still
  // makes the architectural read an observable first half.
  processor.fields[RVHypervisorField.htinst] =
    UInt64(csrInstruction(0x180, kind: 5, rd: 5, source: 2))
  put32(csrInstruction(0x180, kind: 5, rd: 5, source: 2), at: 4, into: &processor)

  let swapRead = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(swapRead?.write == false && swapRead?.registerIndex == 5)
  let suppliedSwapRead = cpu.completion.supply(0x100)
  #expect(suppliedSwapRead)
  let swapWrite = exitRecord(cpu.run(&processor, interruptFile: &file, slice: 100) { _ in })
  #expect(swapWrite?.write == true && swapWrite?.data == 2 && swapWrite?.registerIndex == 0)

  processor.fields[RVHypervisorField.cause] = 0
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect(registers[5] == 0x100 && cpu.pc == 8)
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
  // The cancellation consumed the fixture's first entry; failure is the
  // result of the second entry, not a host interrupt after the trap budget.
  processor.trapEntries = 2
  let failure = cpu.run(&processor, interruptFile: &file, slice: 100, effect: { _ in })
  if case .failed = failure {
  } else {
    Issue.record("processor entry failure must quarantine the vCPU")
  }
  #expect(cpu.failed)
}

@Test func rvVmidRunLeasesMachineContextAndPreservesItAcrossMigration() throws {
  let machine = try #require(RVVmidMachine(cpus: 2, vmidBits: 4, leases: 1))
  var (cpu, processor, file, registers) = fixture(vmid: true)
  defer { registers.deallocate() }
  processor.result = .hostInterrupt
  processor.trapEntries = 3

  let first = cpu.run(
    &processor, interruptFile: &file, slice: 100,
    vmidLease: machine.leases[0], allocator: machine.allocator.pointee, cpu: 0, pause: {}
  ) { _ in }
  guard case .preempted = first else {
    Issue.record("the first VMID run did not enter and reach a host interrupt")
    return
  }
  let vmid = processor.fields[RVHypervisorField.vmid] ?? 0
  #expect(vmid != 0)
  #expect(processor.vmidInvalidations == 0)

  _ = cpu.run(
    &processor, interruptFile: &file, slice: 100,
    vmidLease: machine.leases[0], allocator: machine.allocator.pointee, cpu: 1, pause: {}
  ) { _ in }
  #expect(processor.fields[RVHypervisorField.vmid] == vmid)
  #expect(machine.leases[0].assigned()?.vmid == UInt16(truncatingIfNeeded: vmid))
  #expect(processor.entries == 2)
  #expect(processor.vmidInvalidations == 0)
}

@Test func rvVmidMachineRefusesEntryWithoutAllocatorAndFlushesGenerationWrap() throws {
  var (unprepared, unpreparedProcessor, unpreparedFile, unpreparedRegisters) = fixture(vmid: true)
  defer { unpreparedRegisters.deallocate() }
  let refused = unprepared.run(
    &unpreparedProcessor, interruptFile: &unpreparedFile, slice: 100
  ) { _ in }
  guard case .failed = refused else {
    Issue.record("a VMID machine entered without generation evidence")
    return
  }
  #expect(unpreparedProcessor.entries == 0 && unprepared.failed)

  let machine = try #require(RVVmidMachine(cpus: 1, vmidBits: 4, leases: 16))
  _ = machine.assign(0, on: 0)
  for lease in 1..<15 { _ = machine.assign(lease, on: 0) }
  _ = machine.assign(0, on: 0)

  var (cpu, processor, file, registers) = fixture(vmid: true)
  defer { registers.deallocate() }
  processor.result = .hostInterrupt
  let outcome = cpu.run(
    &processor, interruptFile: &file, slice: 100,
    vmidLease: machine.leases[15], allocator: machine.allocator.pointee, cpu: 0, pause: {}
  ) { _ in }
  guard case .preempted = outcome else {
    Issue.record("the generation-wrap VMID run did not enter")
    return
  }
  #expect(machine.allocator.pointee.currentGeneration() == 2)
  #expect(processor.vmidInvalidations == 1)
  #expect((processor.fields[RVHypervisorField.vmid] ?? 0) != 0)
  #expect(processor.entries == 1)

  _ = cpu.run(
    &processor, interruptFile: &file, slice: 100,
    vmidLease: machine.leases[15], allocator: machine.allocator.pointee, cpu: 0, pause: {}
  ) { _ in }
  #expect(processor.vmidInvalidations == 1)
}

@Test func rvStoppedExtendedAndVectorContextsRoundTripTransactionally() {
  var (cpu, processor, file, registers) = fixture()
  defer { registers.deallocate() }
  var image = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  image.withUnsafeMutableBufferPointer { RVExtendedRegisters.reset(into: $0) }
  typealias R = RVExtendedRegisters
  image[R.ie] = 1 << 1 | 1 << 5
  image[R.tvec] = 0x8000
  image[R.scratch] = 0x1234
  image[R.cause] = 1 << 63 | 9
  image[R.tval] = 0x6000
  image[R.atp] = 8 << 60
  image[R.timecmp] = 0x4000
  image[R.counteren] = 7
  image[R.envcfg] = 1
  image[R.activity] = R.halted
  image[R.clockOrigin] = 99
  image[R.stealTime] = 0x1000 | 1
  image[R.timeDelta] = 0x777

  #expect(image.withUnsafeBufferPointer { cpu.loadExtended(&processor, from: $0) })
  #expect((processor.fields[0x1000 + UInt32(R.scratch)] ?? 0) == 0x1234)
  #expect((processor.fields[RVHypervisorField.timeDelta] ?? 0) == 0x777)

  var captured = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  #expect(captured.withUnsafeMutableBufferPointer { cpu.captureExtended(&processor, into: $0) })
  #expect(captured[R.ie] == image[R.ie] && captured[R.atp] == image[R.atp])
  #expect(captured[R.timecmp] == image[R.timecmp] && captured[R.timeDelta] == image[R.timeDelta])
  #expect(captured[R.activity] == R.halted && captured[R.clockOrigin] == 99)
  #expect(captured[R.stealTime] == (0x1000 | 1))
  #expect(cpu.validExtended(captured.withUnsafeBufferPointer { $0 }))

  var malformed = image
  malformed[R.stealTime] = 0x1042 | 1
  let before = captured
  #expect(!malformed.withUnsafeBufferPointer { cpu.loadExtended(&processor, from: $0) })
  var after = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  _ = after.withUnsafeMutableBufferPointer { cpu.captureExtended(&processor, into: $0) }
  #expect(after == before)

  var vector = [UInt64](repeating: 0, count: RVVectorState.wordCount)
  vector[3] = 0xfeed
  vector[RVVectorState.fcsr] = 2 << 5 | 3
  #expect(vector.withUnsafeBufferPointer { cpu.loadVector(&processor, from: $0) })
  var vectorOut = [UInt64](repeating: 0, count: RVVectorState.wordCount)
  #expect(vectorOut.withUnsafeMutableBufferPointer { cpu.captureVector(&processor, into: $0) })
  #expect(vectorOut == vector)

  // Entry preserves the extended status fields instead of collapsing all of
  // vsstatus into set one's SPP bit.
  let extendedStatus = (UInt64(2) << 32) | (UInt64(1) << 1) | (UInt64(3) << 13)
    | (UInt64(1) << 63)
  processor.fields[RVHypervisorField.vsstatus] = extendedStatus
  processor.result = .hostInterrupt
  _ = cpu.run(&processor, interruptFile: &file, slice: 100) { _ in }
  #expect((processor.fields[RVHypervisorField.vsstatus] ?? 0) == (extendedStatus | UInt64(1) << 8))
  #expect(cpu.pstate == (extendedStatus | 1 << 8) & UInt64(1 << 8))
}

@Test func rvMigrationAdmitsBaselinePointerMaskingOnlyWithExactEvidence() {
  var (cpu, processor, _, registers) = fixture()
  defer { registers.deallocate() }
  var image = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  image.withUnsafeMutableBufferPointer { RVExtendedRegisters.reset(into: $0) }

  // Ssnpm's mandatory selectable modes are part of the admitted rv64 host
  // profile: disabled is the reset form and PMLEN=7 is restorable without an
  // optional feature bit.
  #expect(cpu.validExtended(image.withUnsafeBufferPointer { $0 }))
  image[RVExtendedRegisters.envcfg] = 2 << 32
  #expect(cpu.validExtended(image.withUnsafeBufferPointer { $0 }))
  #expect(image.withUnsafeBufferPointer { cpu.loadExtended(&processor, from: $0) })
  var captured = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  #expect(captured.withUnsafeMutableBufferPointer { cpu.captureExtended(&processor, into: $0) })
  #expect(captured[RVExtendedRegisters.envcfg] == UInt64(2) << 32)

  // Encoding one is reserved. PMLEN=16 is architectural but optional, so a
  // machine without exact readback evidence cannot claim it as restorable
  // state even though it is a valid two-bit encoding. Refusing it is atomic:
  // the previously installed seven-bit state survives unchanged.
  image[RVExtendedRegisters.envcfg] = 1 << 32
  #expect(!cpu.validExtended(image.withUnsafeBufferPointer { $0 }))
  #expect(!image.withUnsafeBufferPointer { cpu.loadExtended(&processor, from: $0) })
  var afterRefusal = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  #expect(afterRefusal.withUnsafeMutableBufferPointer { cpu.captureExtended(&processor, into: $0) })
  #expect(afterRefusal == captured)
  image[RVExtendedRegisters.envcfg] = 3 << 32
  #expect(!cpu.validExtended(image.withUnsafeBufferPointer { $0 }))

  let (wideCPU, _, _, wideRegisters) = fixture(pointerMask16: true)
  defer { wideRegisters.deallocate() }
  #expect(wideCPU.validExtended(image.withUnsafeBufferPointer { $0 }))
}

@Test func rvMigrationStateBoundsAsidsByMachineEvidence() {
  var image = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  image.withUnsafeMutableBufferPointer { RVExtendedRegisters.reset(into: $0) }
  image[RVExtendedRegisters.atp] = 8 << 60 | 511 << 44

  var noASIDs = fixture()
  defer { noASIDs.registers.deallocate() }
  #expect(!image.withUnsafeBufferPointer { noASIDs.cpu.validExtended($0) })
  #expect(!image.withUnsafeBufferPointer { noASIDs.cpu.loadExtended(&noASIDs.processor, from: $0) })

  var nineBits = fixture(asidBits: 9)
  defer { nineBits.registers.deallocate() }
  #expect(image.withUnsafeBufferPointer { nineBits.cpu.validExtended($0) })
  #expect(image.withUnsafeBufferPointer { nineBits.cpu.loadExtended(&nineBits.processor, from: $0) })
  image[RVExtendedRegisters.atp] |= 1 << 53
  #expect(!image.withUnsafeBufferPointer { nineBits.cpu.validExtended($0) })
}

@Test func rvSv57MigrationStateRequiresTheMachineFeatureNotPhysicalWidth() {
  var image = [UInt64](repeating: 0, count: RVExtendedRegisters.wordCount)
  image.withUnsafeMutableBufferPointer { RVExtendedRegisters.reset(into: $0) }
  image[RVExtendedRegisters.atp] = 10 << 60

  var withoutFeature = fixture(physicalBits: 44, features: RVGuestFeatures.all.subtracting(.sv57))
  defer { withoutFeature.registers.deallocate() }
  #expect(!image.withUnsafeBufferPointer { withoutFeature.cpu.validExtended($0) })
  #expect(!image.withUnsafeBufferPointer { withoutFeature.cpu.loadExtended(&withoutFeature.processor, from: $0) })

  // The 57 of Sv57 is the virtual-address width. A 44-bit guest-physical
  // machine can still enter that mode; only roots and leaf outputs are
  // bounded by its physical width.
  var withFeature = fixture(physicalBits: 44, features: .all)
  defer { withFeature.registers.deallocate() }
  #expect(image.withUnsafeBufferPointer { withFeature.cpu.validExtended($0) })
  #expect(image.withUnsafeBufferPointer { withFeature.cpu.loadExtended(&withFeature.processor, from: $0) })
}

@Test func rvVectorUnitContextRoundTripsAndRejectsMalformedStateAtomically() {
  var (cpu, processor, _, registers) = fixture(vectorVlenb: 16)
  defer { registers.deallocate() }
  let count = RVVectorUnitState.wordCount(vlenb: 16) ?? 0
  var image = [UInt64](repeating: 0, count: count)
  image.withUnsafeMutableBufferPointer { RVVectorUnitState.reset(into: $0, vlenb: 16) }
  image[0] = 0x0123_4567_89ab_cdef
  image[1] = 0xfedc_ba98_7654_3210
  let control = 16 * 4
  image[control] = 0  // SEW 8, LMUL 1: VLMAX is sixteen elements.
  image[control + 1] = 16
  image[control + 2] = 3
  image[control + 3] = 7

  #expect(image.withUnsafeBufferPointer { cpu.validVectorUnit($0) })
  #expect(image.withUnsafeBufferPointer { cpu.loadVectorUnit(&processor, from: $0) })
  var captured = [UInt64](repeating: 0, count: count)
  #expect(captured.withUnsafeMutableBufferPointer { cpu.captureVectorUnit(&processor, into: $0) })
  #expect(captured == image)

  var malformed = image
  malformed[control] = 4  // The reserved vlmul encoding.
  #expect(!malformed.withUnsafeBufferPointer { cpu.validVectorUnit($0) })
  #expect(!malformed.withUnsafeBufferPointer { cpu.loadVectorUnit(&processor, from: $0) })
  var after = [UInt64](repeating: 0, count: count)
  #expect(after.withUnsafeMutableBufferPointer { cpu.captureVectorUnit(&processor, into: $0) })
  #expect(after == image)
}

@Test func rvVectorUnitContextFollowsMachineLengthEvidenceNotTheCryptoBit() {
  let count = RVVectorUnitState.wordCount(vlenb: 16) ?? 0
  var reset = [UInt64](repeating: 0, count: count)
  reset.withUnsafeMutableBufferPointer { RVVectorUnitState.reset(into: $0, vlenb: 16) }

  // Vector crypto is only the optional zvk closure. RVV itself is part of
  // rv64.base, so a machine created without the crypto bit still owns and
  // transfers the same vector-unit state.
  var withoutCrypto = fixture(features: RVGuestFeatures.all.subtracting(.vectorCrypto))
  defer { withoutCrypto.registers.deallocate() }
  #expect(reset.withUnsafeBufferPointer { withoutCrypto.cpu.validVectorUnit($0) })
  #expect(reset.withUnsafeBufferPointer {
    withoutCrypto.cpu.loadVectorUnit(&withoutCrypto.processor, from: $0)
  })
  #expect(reset.withUnsafeMutableBufferPointer {
    withoutCrypto.cpu.captureVectorUnit(&withoutCrypto.processor, into: $0)
  })

  // The vector length is machine evidence, not a caller-selectable encoding:
  // the same words are not a complete image on a wider machine.
  let wider = fixture(vectorVlenb: 32)
  defer { wider.registers.deallocate() }
  #expect(!reset.withUnsafeBufferPointer { wider.cpu.validVectorUnit($0) })
}
