import TarwinArchX64
import Testing

/// A CPU's machine-check registers: ten banks, with the corrected-error
/// interrupt in the banks of `interruptBanks`.
private struct Machine: X64MachineCheckRegisters {
  var msr: [UInt32: UInt64] = [:]
  var cr4: UInt64 = 0x20
  var cr4Holds = true
  var interruptBanks: UInt32 = 0
  var reads: [UInt32] = []
  var writes: [(UInt32, UInt64)] = []
  /// Called before each read of a status register, to change the bank
  /// underneath the reader.
  var beforeStatusRead: ((inout Machine, Int) -> Void)?
  var statusReads = 0

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    if number >= 0x400, number & 3 == 1 {
      statusReads += 1
      beforeStatusRead?(&self, statusReads)
    }
    reads.append(number)
    return msr[number] ?? 0
  }
  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    writes.append((number, value))
    var value = value
    if (0x280..<0x2a0).contains(number), interruptBanks & (1 << (number - 0x280)) == 0 {
      value &= ~(1 << 30)
    }
    msr[number] = value
  }
  mutating func readControl4() -> UInt64 { cr4 }
  mutating func writeControl4(_ value: UInt64) { if cr4Holds { cr4 = value } }

  mutating func set(bank: UInt8, status: UInt64, address: UInt64 = 0, misc: UInt64 = 0) {
    msr[X64MachineCheckMSR.status(bank: bank)] = status
    msr[X64MachineCheckMSR.address(bank: bank)] = address
    msr[X64MachineCheckMSR.miscellaneous(bank: bank)] = misc
  }
}

private let features: UInt32 = 1 << 7 | 1 << 14
/// Ten banks, MCG_CTL, the corrected-error interrupt, software recovery.
private let capabilities: UInt64 = 10 | 1 << 8 | 1 << 10 | 1 << 24

private func configuration(
  _ raw: UInt64 = capabilities, vendor: X64MachineCheckVendor = .intel,
  amdMemoryBanks: UInt32 = 0
) throws -> X64MachineCheckConfiguration {
  try #require(
    X64MachineCheckConfiguration(
      cpuid1EDX: features, capabilities: raw, vendor: vendor, physicalBits: 40,
      amdMemoryBanks: amdMemoryBanks))
}

// Status bits.
private let valid: UInt64 = 1 << 63, overflow: UInt64 = 1 << 62, uncorrected: UInt64 = 1 << 61
private let enabled: UInt64 = 1 << 60, miscValid: UInt64 = 1 << 59, addressValid: UInt64 = 1 << 58
private let contextCorrupt: UInt64 = 1 << 57, signaled: UInt64 = 1 << 56
private let actionRequired: UInt64 = 1 << 55
private let located = valid | enabled | miscValid | addressValid
/// A physical address, exact to the byte.
private let physicalMisc: UInt64 = 2 << 6
private let page: UInt64 = 0x12_3456_7000

private func record(_ status: UInt64, bank: UInt8 = 3, address: UInt64 = page + 0x48)
  -> X64MachineCheckRecord
{
  X64MachineCheckRecord(
    bank: bank, status: X64MCAStatus(rawValue: status), address: address, misc: physicalMisc)
}

private func disposition(
  _ status: UInt64, path: X64MachineCheckPath = .poll,
  ownership: X64MemoryErrorOwnership = .userOnly, count: UInt64 = 0,
  configuration given: X64MachineCheckConfiguration? = nil, bank: UInt8 = 3
) throws -> X64MachineCheckDisposition {
  x64MachineCheckDisposition(
    record(status, bank: bank), path: path, try given ?? configuration(),
    ownership: ownership, correctedErrorCount: count, retirementThreshold: 3)
}

private let delivered = X64MachineCheckPath.exception(
  X64MachineCheckGlobalStatus(rawValue: 0b111))
private let retire = X64MemoryErrorAction(
  physicalPage: page, retirePage: true, terminateUserMappings: true)

@Test func refusesACPUWhoseBanksCannotBeNamed() {
  func make(_ edx: UInt32, _ raw: UInt64, _ vendor: X64MachineCheckVendor = .intel,
    bits: UInt8 = 40, amd: UInt32 = 0) -> X64MachineCheckConfiguration?
  {
    X64MachineCheckConfiguration(
      cpuid1EDX: edx, capabilities: raw, vendor: vendor, physicalBits: bits,
      amdMemoryBanks: amd)
  }
  #expect(make(features, capabilities)?.bankCount == 10)
  #expect(make(features, 32) != nil)
  #expect(make(features & ~(1 << 7), capabilities) == nil)
  #expect(make(features & ~(1 << 14), capabilities) == nil)
  #expect(make(features, capabilities & ~0xff) == nil)
  #expect(make(features, 33) == nil)
  #expect(make(features, capabilities, bits: 60) == nil)
  // Memory-controller banks are AMD evidence, and name banks the CPU has.
  #expect(make(features, capabilities, .amd, amd: 1 << 9) != nil)
  #expect(make(features, capabilities, .amd, amd: 1 << 10) == nil)
  #expect(make(features, capabilities, .intel, amd: 1) == nil)
}

@Test func enablingTurnsOnEverySourceThenTheException() throws {
  var machine = Machine()
  machine.interruptBanks = 0b1010
  // Bank 1 was claimed by a CPU that shares it; bank 3 keeps firmware's
  // threshold.
  machine.msr[0x281] = 1 << 30 | 1
  machine.msr[0x283] = 7
  let result = try #require(
    x64EnableMachineChecks(
      try configuration(), correctedInterruptVector: 0x52, registers: &machine))
  #expect(result.correctedInterruptBanks == 0b1000)
  #expect(!result.localMachineChecks)
  #expect(machine.msr[X64MachineCheckMSR.globalControl] == .max)
  for bank in UInt8(0)..<10 {
    #expect(machine.msr[X64MachineCheckMSR.control(bank: bank)] == .max)
  }
  #expect(machine.msr[0x283] == 1 << 30 | 7)
  #expect(machine.msr[0x281] == 1 << 30 | 1)
  // A bank without the interrupt does not hold the bit.
  #expect(machine.msr[0x280] == 1)
  #expect(machine.msr[X64MachineCheckMSR.correctedInterruptLVT] == 0x52)
  #expect(machine.cr4 == 0x60)
  // Reporting is complete before the exception is allowed, and no status
  // was written.
  #expect(machine.writes.allSatisfy { !(0x400..<0x480).contains($0.0) || $0.0 & 3 == 0 })

  // After a suspend the CPU claims its banks again.
  var resumed = Machine()
  resumed.interruptBanks = 0b1010
  resumed.msr[0x281] = 1 << 30 | 1
  resumed.msr[0x283] = 1 << 30 | 1
  let again = try #require(
    x64EnableMachineChecks(
      try configuration(), correctedInterruptVector: 0x52, reclaimedBanks: 0b1000,
      registers: &resumed))
  #expect(again.correctedInterruptBanks == 0b1000)
}

@Test func enablingWithoutAnInterruptLeavesTheBanksToThePoll() throws {
  var machine = Machine()
  machine.interruptBanks = .max
  let result = try #require(
    x64EnableMachineChecks(try configuration(), correctedInterruptVector: nil, registers: &machine))
  #expect(result.correctedInterruptBanks == 0)
  #expect(!machine.writes.contains { (0x280..<0x2a0).contains($0.0) || $0.0 == 0x82f })
  #expect(machine.cr4 & 0x40 != 0)

  // A CPU that has no MCG_CTL or corrected-error interrupt is given neither.
  var plain = Machine()
  let small = try configuration(4)
  let plainResult = try #require(
    x64EnableMachineChecks(small, correctedInterruptVector: 0x52, registers: &plain))
  #expect(plainResult.correctedInterruptBanks == 0)
  #expect(plain.writes.map(\.0) == [0x400, 0x404, 0x408, 0x40c])
}

@Test func enablingRefusesAnUnusableVectorOrALostControlBit() throws {
  for vector in [UInt8(0), 18, 31, 255] {
    var machine = Machine()
    #expect(
      x64EnableMachineChecks(
        try configuration(), correctedInterruptVector: vector, registers: &machine) == nil)
    #expect(machine.writes.isEmpty && machine.cr4 == 0x20)
  }
  var machine = Machine()
  machine.cr4Holds = false
  #expect(
    x64EnableMachineChecks(try configuration(), correctedInterruptVector: nil, registers: &machine)
      == nil)
}

@Test func localMachineChecksNeedFirmwaresLockedConsent() throws {
  let local = try configuration(capabilities | 1 << 27)
  for (featureControl, expected) in [
    (UInt64(1 | 1 << 20), true), (1 << 20, false), (1, false), (0, false),
  ] {
    var machine = Machine()
    machine.msr[X64MachineCheckMSR.featureControl] = featureControl
    let result = try #require(
      x64EnableMachineChecks(local, correctedInterruptVector: nil, registers: &machine))
    #expect(result.localMachineChecks == expected)
    #expect((machine.msr[X64MachineCheckMSR.extendedControl] ?? 0) & 1 == (expected ? 1 : 0))
  }
  // Not a capability of this CPU: the registers are not touched.
  var machine = Machine()
  machine.msr[X64MachineCheckMSR.featureControl] = 1 | 1 << 20
  _ = x64EnableMachineChecks(
    try configuration(), correctedInterruptVector: nil, registers: &machine)
  #expect(!machine.reads.contains(X64MachineCheckMSR.featureControl))
}

@Test func readsOnlyTheRegistersTheStatusVouchesFor() throws {
  let configuration = try configuration()
  var machine = Machine()
  #expect(x64ReadMachineCheckBank(3, configuration, registers: &machine) == nil)
  #expect(x64ReadMachineCheckBank(10, configuration, registers: &machine) == nil)
  #expect(machine.reads == [0x40d])

  machine.set(bank: 3, status: valid | enabled | 0x9f, address: 0xdead, misc: 0xbeef)
  machine.reads = []
  let bare = try #require(x64ReadMachineCheckBank(3, configuration, registers: &machine))
  #expect(bare.address == 0 && bare.misc == 0 && bare.bank == 3)
  #expect(!machine.reads.contains(0x40e) && !machine.reads.contains(0x40f))
  #expect(bare.physicalPage(configuration) == nil)

  machine.set(bank: 3, status: located | 0x9f, address: page + 0x48, misc: physicalMisc)
  let full = try #require(x64ReadMachineCheckBank(3, configuration, registers: &machine))
  #expect(full.address == page + 0x48 && full.misc == physicalMisc)
  #expect(full.physicalPage(configuration) == page)
}

@Test func aRecordThatChangesUnderneathIsReadAgain() throws {
  let configuration = try configuration()
  var machine = Machine()
  machine.set(bank: 3, status: located | 0x9f, address: page, misc: physicalMisc)
  // A second error lands between the first status read and the second.
  machine.beforeStatusRead = { machine, read in
    if read == 2 {
      machine.set(
        bank: 3, status: located | overflow | 0x9f, address: page + 0x2000, misc: physicalMisc)
    }
  }
  let record = try #require(x64ReadMachineCheckBank(3, configuration, registers: &machine))
  #expect(record.status.overflow && record.address == page + 0x2000)

  // A bank that never holds still gives its status with no address.
  var restless = Machine()
  restless.set(bank: 3, status: located | 0x9f, address: page, misc: physicalMisc)
  restless.beforeStatusRead = { machine, read in
    machine.set(
      bank: 3, status: located | 0x9f | UInt64(read) << 16, address: page, misc: physicalMisc)
  }
  let unlocated = try #require(x64ReadMachineCheckBank(3, configuration, registers: &restless))
  #expect(!unlocated.status.addressValid && !unlocated.status.miscellaneousValid)
  #expect(unlocated.physicalPage(configuration) == nil)
  restless.beforeStatusRead = nil
  #expect(!x64AcknowledgeMachineCheck(unlocated, configuration, registers: &restless))
  #expect(restless.msr[0x40d] != 0)
}

@Test func acknowledgingClearsOnlyTheRecordThatWasRead() throws {
  let configuration = try configuration()
  var machine = Machine()
  machine.set(bank: 3, status: located | 0x9f, address: page, misc: physicalMisc)
  let record = try #require(x64ReadMachineCheckBank(3, configuration, registers: &machine))
  // A later error set the overflow bit: the bank still has something the
  // caller did not see.
  machine.msr[0x40d] = located | overflow | 0x9f
  #expect(!x64AcknowledgeMachineCheck(record, configuration, registers: &machine))
  #expect(machine.msr[0x40d] == located | overflow | 0x9f)
  let later = try #require(x64ReadMachineCheckBank(3, configuration, registers: &machine))
  #expect(x64AcknowledgeMachineCheck(later, configuration, registers: &machine))
  #expect(machine.msr[0x40d] == 0)
  #expect(x64ReadMachineCheckBank(3, configuration, registers: &machine) == nil)
}

@Test func correctedMemoryErrorsAreCountedByThePoll() throws {
  let corrected = located | 0x9f
  #expect(
    try disposition(corrected)
      == .memory(X64MemoryErrorAction(physicalPage: page, countCorrected: true), consumed: false))
  #expect(
    try disposition(corrected, count: 2)
      == .memory(
        X64MemoryErrorAction(physicalPage: page, countCorrected: true, retirePage: true),
        consumed: false))
  // Kernel memory with corrected errors is counted like any other.
  #expect(
    try disposition(corrected, ownership: .kernel)
      == .memory(X64MemoryErrorAction(physicalPage: page, countCorrected: true), consumed: false))
  // Not a memory controller's, or without a page: nothing to count.
  #expect(try disposition(located | 0x135) == .diagnostic)
  #expect(try disposition(valid | enabled | 0x9f) == .diagnostic)
  // A #MC leaves corrected records in their banks.
  #expect(try disposition(corrected, path: delivered) == .leave)
  #expect(try disposition(corrected & ~valid) == .leave)
}

@Test func anUncorrectedErrorIsSurvivedOnlyInUserMemory() throws {
  let scrub = located | uncorrected | signaled | 0xc0
  let load = located | uncorrected | signaled | actionRequired | 0x134
  let fetch = located | uncorrected | signaled | actionRequired | 0x150
  let writeback = located | uncorrected | signaled | 0x17a
  let unsignaled = located | uncorrected | 0x9f

  #expect(try disposition(scrub, path: delivered) == .memory(retire, consumed: false))
  #expect(try disposition(writeback, path: delivered) == .memory(retire, consumed: false))
  #expect(try disposition(fetch, path: delivered) == .memory(retire, consumed: true))
  #expect(try disposition(load, path: delivered) == .memory(retire, consumed: true))
  #expect(try disposition(load | 0x1000, path: delivered) == .memory(retire, consumed: true))
  #expect(try disposition(unsignaled) == .memory(retire, consumed: false))

  for status in [scrub, load, fetch] {
    #expect(try disposition(status, path: delivered, ownership: .kernel) == .fatal)
    #expect(try disposition(status, path: delivered, ownership: .unknown) == .fatal)
    // No page: nothing can be retired.
    #expect(try disposition(status & ~addressValid, path: delivered) == .fatal)
    // The poll leaves a signaled record to its #MC.
    #expect(try disposition(status) == .leave)
  }
  #expect(try disposition(unsignaled, ownership: .kernel) == .fatal)
  #expect(try disposition(unsignaled, path: delivered) == .leave)

  // A CPU that only heard of the error did not use the data.
  let bystander = X64MachineCheckPath.exception(X64MachineCheckGlobalStatus(rawValue: 0b101))
  #expect(try disposition(load, path: bystander) == .memory(retire, consumed: false))
}

@Test func whatIsNotKnownToBeContainedIsAPanic() throws {
  let base = located | uncorrected | signaled
  // Processor state lost, whatever else the record says.
  #expect(try disposition(base | contextCorrupt | 0xc0, path: delivered) == .fatal)
  #expect(try disposition(located | contextCorrupt | 0x9f) == .fatal)
  // An action-required error of an unknown kind, or one that overwrote
  // another.
  #expect(try disposition(base | actionRequired | 0x135, path: delivered) == .fatal)
  #expect(try disposition(base | actionRequired | overflow | 0x134, path: delivered) == .fatal)
  // AR without S.
  #expect(try disposition(located | uncorrected | actionRequired | 0x134) == .fatal)
  // An action-optional error of an unknown kind asks for nothing; one that
  // lost a record still names its own page.
  #expect(try disposition(base | 0x135, path: delivered) == .diagnostic)
  #expect(try disposition(base | overflow | 0xc0, path: delivered) == .memory(retire, consumed: false))
  // Reporting of the error was off: it is not what was signaled.
  #expect(try disposition((base | actionRequired | 0x134) & ~enabled, path: delivered) == .diagnostic)

  // A CPU without software error recovery says nothing about what an
  // uncorrected error left intact.
  let old = try configuration(capabilities & ~(1 << 24))
  #expect(try disposition(base | 0xc0, path: delivered, configuration: old) == .fatal)
  #expect(try disposition(located | uncorrected | 0x9f, configuration: old) == .fatal)
  #expect(
    try disposition(located | 0x9f, configuration: old)
      == .memory(X64MemoryErrorAction(physicalPage: page, countCorrected: true), consumed: false))
}

@Test func amdRecordsAreReadByAMDsBits() throws {
  let amd = try configuration(10 | 1 << 8, vendor: .amd, amdMemoryBanks: 1 << 3)
  let deferred: UInt64 = 1 << 44
  #expect(try disposition(located | uncorrected, path: delivered, configuration: amd) == .fatal)
  // Deferred: uncorrected though UC is clear, and not signaled.
  #expect(
    try disposition(located | deferred, configuration: amd) == .memory(retire, consumed: false))
  #expect(try disposition(located | deferred, ownership: .kernel, configuration: amd) == .fatal)
  #expect(try disposition(located | deferred, path: delivered, configuration: amd) == .leave)
  // A bank that is not a memory controller's names no memory.
  #expect(try disposition(located | deferred, configuration: amd, bank: 4) == .diagnostic)
  #expect(try disposition(located, configuration: amd, bank: 4) == .diagnostic)
  // The same bits on Intel are model-specific syndrome.
  #expect(
    try disposition(located | deferred | 0x9f)
      == .memory(X64MemoryErrorAction(physicalPage: page, countCorrected: true), consumed: false))
}

private func faults() -> X64ExpectedUserCopyFaults {
  X64ExpectedUserCopyFaults(
    load8Access: 0xffff_8000_0010_0000, load8Fixup: 0xffff_8000_0010_0040)
}

@Test func theOutcomeFollowsTheInterruptedProgram() throws {
  func event(_ global: UInt64, fromUser: Bool, _ notes: [X64MachineCheckDisposition])
    -> X64MachineCheckEvent
  {
    var machine = Machine()
    machine.msr[X64MachineCheckMSR.globalStatus] = global
    var event = X64MachineCheckEvent(fromUser: fromUser, registers: &machine)
    for note in notes { event.note(note) }
    return event
  }
  let copy = faults()
  let access = copy.load8Access
  let elsewhere: UInt64 = 0xffff_8000_0020_0000
  let used = X64MachineCheckDisposition.memory(retire, consumed: true)
  let unused = X64MachineCheckDisposition.memory(retire, consumed: false)

  // Nothing fatal and the program can be resumed.
  #expect(
    event(0b101, fromUser: false, [.leave, .diagnostic, unused])
      .outcome(instructionPointer: elsewhere, copyFaults: copy) == .resume)
  #expect(
    event(0b101, fromUser: true, []).outcome(instructionPointer: 0x1000, copyFaults: copy)
      == .resume)
  // One fatal record decides.
  #expect(
    event(0b101, fromUser: true, [unused, .fatal, .diagnostic])
      .outcome(instructionPointer: 0x1000, copyFaults: copy) == .panic)
  // A user thread that used the data, or cannot be resumed, ends.
  #expect(
    event(0b111, fromUser: true, [used]).outcome(instructionPointer: 0x1000, copyFaults: copy)
      == .terminateInterruptedThread)
  #expect(
    event(0b100, fromUser: true, []).outcome(instructionPointer: 0x1000, copyFaults: copy)
      == .terminateInterruptedThread)
  // The kernel continues only at the fixup of the copy access it was in.
  #expect(
    event(0b110, fromUser: false, [used]).outcome(instructionPointer: access, copyFaults: copy)
      == .copyFixup(copy.load8Fixup))
  #expect(
    event(0b110, fromUser: false, [used]).outcome(instructionPointer: elsewhere, copyFaults: copy)
      == .panic)
  #expect(
    event(0b100, fromUser: false, [unused]).outcome(instructionPointer: access, copyFaults: copy)
      == .panic)
  #expect(
    event(0b100, fromUser: false, []).outcome(instructionPointer: access, copyFaults: copy)
      == .panic)
}

@Test func finishingAllowsTheNextMachineCheck() {
  var machine = Machine()
  machine.msr[X64MachineCheckMSR.globalStatus] = 0b101
  let event = X64MachineCheckEvent(fromUser: false, registers: &machine)
  #expect(event.global.inProgress && event.global.restartValid && !event.global.errorPointerValid)
  event.finish(registers: &machine)
  #expect(machine.msr[X64MachineCheckMSR.globalStatus] == 0)
}
