import Testing

@testable import TarwinTrace

/// One serialization instruction entry of a test table.
struct TestErstEntry {
  var action: UInt8
  var instruction: UInt8
  var flags: UInt8 = 0
  var space: UInt8 = 0
  var bitWidth: UInt8 = 64
  var bitOffset: UInt8 = 0
  var accessSize: UInt8 = 4
  var address: UInt64
  var value: UInt64 = 0
  var mask: UInt64 = .max
}

func little(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
}

/// An ERST with a correct header and checksum around `entries`.
func erstTable(_ entries: [TestErstEntry]) -> [UInt8] {
  var table = [UInt8]("ERST".utf8) + little(0, 4) + [1, 0] + [UInt8](repeating: 0x20, count: 26)
  table += little(12, 4) + little(0, 4) + little(UInt64(entries.count), 4)
  for entry in entries {
    table += [entry.action, entry.instruction, entry.flags, 0]
    table += [entry.space, entry.bitWidth, entry.bitOffset, entry.accessSize]
    table += little(entry.address, 8) + little(entry.value, 8) + little(entry.mask, 8)
  }
  table.replaceSubrange(4..<8, with: little(UInt64(table.count), 4))
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

/// A machine with an error record store behind an action register and a
/// value register, the arrangement QEMU's `acpi-erst` device has: writing an
/// action number to the action register performs it, taking its argument
/// from, or leaving its result in, the value register.
final class ErstFirmware: ErstPlatform {
  static let registers: UInt64 = 0xfeb0_0000
  static let actionRegister = registers
  static let valueRegister = registers + 8
  static let executeMagic: UInt64 = 0x9c

  var table: [UInt8]
  let rangeBase: UInt64 = 0x7000_0000
  var range: [UInt8]
  var attributes: UInt64 = 0
  var timings: UInt64 = 0
  /// Stored records, in the order they were first written.
  var records: [(identifier: UInt64, bytes: [UInt8])] = []
  var recordLimit = 16
  /// Busy checks a command answers "busy" to before it completes.
  var busyChecks = 0
  var neverCompletes = false

  private var value: UInt64 = 0
  private var operation: UInt8?
  private var recordOffset: UInt64 = 0
  private var identifier: UInt64 = 0
  private var status: UInt64 = 0
  private var busyLeft = 0
  private var cursor = 0
  private(set) var actions: [UInt8] = []
  private(set) var stalledMicroseconds: UInt64 = 0
  var operationOpen: Bool { operation != nil }

  init(rangeBytes: Int = 1_048_576 + 4_096) {
    range = [UInt8](repeating: 0, count: rangeBytes)
    let value = Self.valueRegister
    let action = Self.actionRegister
    func perform(_ number: ErstAction) -> TestErstEntry {
      TestErstEntry(
        action: number.rawValue, instruction: 3, bitWidth: 32, accessSize: 3, address: action,
        value: UInt64(number.rawValue))
    }
    func argument(_ number: ErstAction) -> TestErstEntry {
      TestErstEntry(action: number.rawValue, instruction: 2, address: value)
    }
    func result(_ number: ErstAction) -> TestErstEntry {
      TestErstEntry(action: number.rawValue, instruction: 0, address: value)
    }
    var entries: [TestErstEntry] = []
    for number in [ErstAction.beginWrite, .beginRead, .beginClear, .end, .beginDummyWrite] {
      entries.append(perform(number))
    }
    for number in [ErstAction.setRecordOffset, .setRecordIdentifier] {
      entries += [argument(number), perform(number)]
    }
    entries.append(
      TestErstEntry(
        action: ErstAction.executeOperation.rawValue, instruction: 3, address: value,
        value: Self.executeMagic))
    entries.append(perform(.executeOperation))
    entries.append(perform(.checkBusyStatus))
    entries.append(
      TestErstEntry(
        action: ErstAction.checkBusyStatus.rawValue, instruction: 1, address: value, value: 1))
    for number in [
      ErstAction.getCommandStatus, .getRecordIdentifier, .getRecordCount,
      .getErrorLogAddressRange, .getErrorLogAddressRangeLength,
      .getErrorLogAddressRangeAttributes, .getExecuteOperationTimings,
    ] {
      entries += [perform(number), result(number)]
    }
    table = erstTable(entries)
  }

  var tableBytes: UInt64 { UInt64(table.count) }
  func tableByte(_ offset: UInt64) -> UInt8 { offset < UInt64(table.count) ? table[Int(offset)] : 0 }

  func readRegister(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64? {
    guard space == 0, address == Self.valueRegister else { return nil }
    return bytes == 8 ? value : value & ((1 << (UInt64(bytes) * 8)) - 1)
  }

  func writeRegister(space: UInt8, address: UInt64, bytes: UInt8, value: UInt64) -> Bool {
    guard space == 0 else { return false }
    if address == Self.valueRegister {
      self.value = value
      return true
    }
    guard address == Self.actionRegister, let action = ErstAction(rawValue: UInt8(value & 0xff))
    else { return false }
    actions.append(action.rawValue)
    switch action {
    case .beginWrite, .beginRead, .beginClear, .beginDummyWrite: operation = action.rawValue
    case .end: operation = nil
    case .setRecordOffset: recordOffset = self.value
    case .setRecordIdentifier: identifier = self.value
    case .executeOperation:
      guard self.value == Self.executeMagic else { return true }
      busyLeft = busyChecks
      status = execute()
    case .checkBusyStatus:
      if neverCompletes {
        self.value = 1
      } else if busyLeft > 0 {
        busyLeft -= 1
        self.value = 1
      } else {
        self.value = 0
      }
    case .getCommandStatus: self.value = status
    case .getRecordIdentifier:
      if records.isEmpty {
        self.value = ErstLayout.noRecord
      } else {
        if cursor >= records.count { cursor = 0 }
        self.value = records[cursor].identifier
        cursor += 1
      }
    case .getRecordCount: self.value = UInt64(records.count)
    case .getErrorLogAddressRange: self.value = rangeBase
    case .getErrorLogAddressRangeLength: self.value = UInt64(range.count)
    case .getErrorLogAddressRangeAttributes: self.value = attributes
    case .getExecuteOperationTimings: self.value = timings
    }
    return true
  }

  private func word(_ at: Int, _ bytes: Int) -> UInt64 {
    (0..<bytes).reduce(0) { $0 | UInt64(range[at + $1]) << (UInt64($1) * 8) }
  }

  private func execute() -> UInt64 {
    switch operation.flatMap(ErstAction.init(rawValue:)) {
    case .beginWrite:
      let at = Int(recordOffset)
      guard at + 128 <= range.count, word(at, 4) == 0x5245_5043 else { return 3 }
      let length = Int(word(at + 20, 4))
      let identifier = word(at + 96, 8)
      guard length >= 128, at + length <= range.count, identifier != 0, identifier != .max
      else { return 3 }
      let bytes = Array(range[at..<(at + length)])
      if let index = records.firstIndex(where: { $0.identifier == identifier }) {
        records[index].bytes = bytes
      } else {
        guard records.count < recordLimit else { return 1 }
        records.append((identifier, bytes))
      }
      return 0
    case .beginRead:
      guard !records.isEmpty else { return 4 }
      guard
        let record = identifier == 0
          ? records.first : records.first(where: { $0.identifier == identifier })
      else { return 5 }
      let at = Int(recordOffset)
      guard at + record.bytes.count <= range.count else { return 3 }
      range.replaceSubrange(at..<(at + record.bytes.count), with: record.bytes)
      return 0
    case .beginClear:
      guard let index = records.firstIndex(where: { $0.identifier == identifier }) else {
        return 5
      }
      records.remove(at: index)
      return 0
    default: return 3
    }
  }

  func loadByte(physical: UInt64) -> UInt8? {
    guard physical >= rangeBase, physical - rangeBase < UInt64(range.count) else { return nil }
    return range[Int(physical - rangeBase)]
  }

  func storeByte(physical: UInt64, _ value: UInt8) -> Bool {
    guard physical >= rangeBase, physical - rangeBase < UInt64(range.count) else { return false }
    range[Int(physical - rangeBase)] = value
    return true
  }

  func stall(microseconds: UInt64) { stalledMicroseconds += microseconds }

  /// A record another operating system or the firmware left in the store.
  func addForeignRecord(identifier: UInt64) {
    var bytes = [UInt8]("CPER".utf8) + [0, 1] + little(0xffff_ffff, 4) + little(0, 2)
    bytes += [UInt8](repeating: 0, count: 128 - bytes.count)
    bytes.replaceSubrange(20..<24, with: little(128, 4))
    bytes.replaceSubrange(64..<80, with: [UInt8](repeating: 0x33, count: 16))
    bytes.replaceSubrange(96..<104, with: little(identifier, 8))
    records.append((identifier, bytes))
  }
}

private struct OneCPU: PanicSnapshots {
  var log: [UInt8] = Array("the kernel log before the panic".utf8)
  var cpuCount: UInt32 { 1 }
  func registerByteCount(cpu: UInt32) -> UInt32 { 16 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    // Byte zero is the capture status; a stopped CPU carries a valid stop source.
    offset == 0 ? PanicLayout.capturedStopSourceLowest : UInt8(offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { 2 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0010_0000 + UInt64(index) }
  var logBytes: UInt64 { UInt64(log.count) }
  var traceBytes: UInt64 { 0 }
  func logByte(_ offset: UInt64) -> UInt8 { log[Int(offset)] }
  func traceByte(_ offset: UInt64) -> UInt8 { 0 }
}

/// A committed panic record, as the reserved RAM region holds it.
private func panicRecord(log: String = "the kernel log before the panic") -> [UInt8] {
  var ram = [UInt8](repeating: 0, count: 4_096)
  let result = capturePanic(
    .kernelAssertionFailed, OneCPU(log: Array(log.utf8)), capacity: 4_096,
    put: { ram[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false })
  precondition(result == .ramOnly)
  return Array(ram[..<Int(panicSize(4_096, { ram[Int($0)] }))])
}

/// What the logger's archive received from one collection.
private func collect(_ store: ErstStore<ErstFirmware>, limit: UInt64 = 64) -> [UInt8]? {
  var archive: [UInt8] = []
  var finished = false
  let collected = collectFirmwarePanic(
    store, limit: limit,
    beginArchive: {
      archive = [UInt8](repeating: 0, count: Int($0))
      return true
    },
    archiveByte: {
      archive[Int($0)] = $1
      return true
    },
    finishArchive: {
      finished = true
      return true
    })
  return collected && finished ? archive : nil
}

// Section 28.4 rule 2: the panic record is written to the firmware's
// persistent error store, and collected from it at the next boot.
@Test func aPanicIsMirroredToTheFirmwareStoreAndCollectedAtTheNextBoot() throws {
  let firmware = ErstFirmware()
  let store = try #require(ErstStore(firmware))
  var ram = [UInt8](repeating: 0, count: 8_192)
  let result = capturePanic(
    .kernelAssertionFailed, OneCPU(), capacity: 8_192, put: { ram[Int($0)] = $1 }, persist: {},
    mirrorCommitted: { size in store.mirrorPanic(length: size, byte: { ram[Int($0)] }) })
  #expect(result == .ramAndFirmware)
  #expect(!firmware.operationOpen)

  // The next boot: the range holds nothing of the last one.
  firmware.range = [UInt8](repeating: 0, count: firmware.range.count)
  let next = try #require(ErstStore(firmware))
  let archived = try #require(collect(next))
  let size = Int(panicSize(8_192, { ram[Int($0)] }))
  #expect(archived == Array(ram[..<size]))
  #expect(panicRecordCause(UInt64(archived.count), { archived[Int($0)] }) == .kernelAssertionFailed)
  // Collected once: the store no longer holds it.
  #expect(firmware.records.isEmpty)
  #expect(collect(next) == nil)
}

// A panic before the last one was collected: the store holds the newest
// one, as the reserved RAM region does, and does not fill with panics.
@Test func aPanicBeforeTheLastWasCollectedReplacesItInTheStore() throws {
  let firmware = ErstFirmware()
  firmware.recordLimit = 1
  let store = try #require(ErstStore(firmware))
  let first = panicRecord(log: "the first panic")
  let second = panicRecord(log: "the second panic, later")
  #expect(store.mirrorPanic(length: UInt64(first.count), byte: { first[Int($0)] }))
  #expect(store.mirrorPanic(length: UInt64(second.count), byte: { second[Int($0)] }))
  #expect(collect(try #require(ErstStore(firmware))) == second)
  #expect(firmware.records.isEmpty)
}

@Test func recordsOfOtherCreatorsAreLeftInTheStore() throws {
  let firmware = ErstFirmware()
  firmware.addForeignRecord(identifier: 7)
  firmware.addForeignRecord(identifier: 8)
  let store = try #require(ErstStore(firmware))
  let record = panicRecord()
  #expect(
    store.writePanic(identifier: 9, length: UInt64(record.count), byte: { record[Int($0)] })
      == .done)
  firmware.addForeignRecord(identifier: 10)

  #expect(collect(store) == record)
  #expect(firmware.records.map(\.identifier) == [7, 8, 10])
  #expect(collect(store) == nil)
  #expect(firmware.records.map(\.identifier) == [7, 8, 10])
}

@Test func aSecondPanicUnderTheSameIdentifierReplacesTheFirst() throws {
  let firmware = ErstFirmware()
  let store = try #require(ErstStore(firmware))
  let first = panicRecord(log: "first")
  let second = panicRecord(log: "the second panic")
  #expect(store.writePanic(identifier: 3, length: UInt64(first.count), byte: { first[Int($0)] }) == .done)
  #expect(
    store.writePanic(identifier: 3, length: UInt64(second.count), byte: { second[Int($0)] })
      == .done)
  #expect(firmware.records.count == 1)
  #expect(collect(store) == second)
}

@Test func aFullStoreLeavesThePanicInRAMOnly() throws {
  let firmware = ErstFirmware()
  firmware.recordLimit = 1
  firmware.addForeignRecord(identifier: 7)
  let store = try #require(ErstStore(firmware))
  var ram = [UInt8](repeating: 0, count: 4_096)
  var status: ErstResult?
  let result = capturePanic(
    .kernelAssertionFailed, OneCPU(), capacity: 4_096, put: { ram[Int($0)] = $1 }, persist: {},
    mirrorCommitted: { size in
      status = store.writePanic(identifier: 9, length: size, byte: { ram[Int($0)] })
      return status == .done
    })
  #expect(status == .notEnoughSpace)
  #expect(result == .ramOnly)
  #expect(panicSize(4_096, { ram[Int($0)] }) != 0)
  #expect(!firmware.operationOpen)
}

@Test func aRecordLargerThanTheAddressRangeIsNotSentToTheFirmware() throws {
  let firmware = ErstFirmware(rangeBytes: 256)
  let store = try #require(ErstStore(firmware))
  let before = firmware.actions.count
  let record = panicRecord()
  #expect(record.count + Int(PanicErrorRecordLayout.sectionOffset) > firmware.range.count)
  #expect(
    store.writePanic(identifier: 9, length: UInt64(record.count), byte: { record[Int($0)] })
      == .tooLarge)
  #expect(firmware.actions.count == before)
  #expect(firmware.range.allSatisfy { $0 == 0 })
}

@Test func identifiersTheTableReservesAreRefused() throws {
  let firmware = ErstFirmware()
  let store = try #require(ErstStore(firmware))
  let record = panicRecord()
  for identifier in [ErstLayout.firstRecord, ErstLayout.noRecord] {
    #expect(
      store.writePanic(
        identifier: identifier, length: UInt64(record.count), byte: { record[Int($0)] })
        == .invalidIdentifier)
    #expect(store.read(identifier: identifier) == .invalidIdentifier)
    #expect(store.clear(identifier: identifier) == .invalidIdentifier)
  }
  #expect(firmware.records.isEmpty)
}

@Test func firmwareThatIsBusyForAWhileIsWaitedFor() throws {
  let firmware = ErstFirmware()
  firmware.busyChecks = 40
  let store = try #require(ErstStore(firmware))
  let record = panicRecord()
  #expect(
    store.writePanic(identifier: 9, length: UInt64(record.count), byte: { record[Int($0)] })
      == .done)
  #expect(firmware.stalledMicroseconds > 0)
  #expect(collect(store) == record)
}

// A panicking kernel must reach its reset: firmware that never completes is
// given up on after the wait bound, and its operation is still closed.
@Test func firmwareThatNeverCompletesIsGivenUpOnWithinTheWaitBound() throws {
  let firmware = ErstFirmware()
  firmware.neverCompletes = true
  let limits = ErstLimits(minimumWaitMicroseconds: 2_000, maximumWaitMicroseconds: 50_000)
  let store = try #require(ErstStore(firmware, limits: limits))
  let record = panicRecord()
  #expect(
    store.writePanic(identifier: 9, length: UInt64(record.count), byte: { record[Int($0)] })
      == .timedOut)
  #expect(firmware.stalledMicroseconds >= store.waitMicroseconds)
  #expect(firmware.stalledMicroseconds <= limits.maximumWaitMicroseconds)
  #expect(!firmware.operationOpen)
}

// The firmware's own estimate lengthens the wait, up to this kernel's bound.
@Test func theFirmwaresOwnEstimateLengthensTheWaitUpToTheBound() throws {
  let limits = ErstLimits(minimumWaitMicroseconds: 2_000, maximumWaitMicroseconds: 50_000)
  let quick = ErstFirmware()
  let slow = ErstFirmware()
  slow.timings = 20 << 32 | 5
  let glacial = ErstFirmware()
  glacial.timings = UInt64(UInt32.max) << 32
  let waits = try [quick, slow, glacial].map {
    try #require(ErstStore($0, limits: limits)).waitMicroseconds
  }
  #expect(waits[0] < waits[1] && waits[1] < waits[2])
  #expect(waits[2] == limits.maximumWaitMicroseconds)
}

@Test func aRecordOfThisKernelThatIsNotAPanicRecordIsRemovedAtCollection() throws {
  let firmware = ErstFirmware()
  let store = try #require(ErstStore(firmware))
  let record = panicRecord()
  #expect(
    store.writePanic(identifier: 4, length: UInt64(record.count), byte: { record[Int($0)] })
      == .done)
  // The store's medium lost a bit of the first record.
  firmware.records[0].bytes[Int(PanicErrorRecordLayout.sectionOffset) + 20] ^= 1
  #expect(
    store.writePanic(identifier: 5, length: UInt64(record.count), byte: { record[Int($0)] })
      == .done)
  #expect(collect(store) == record)
  #expect(firmware.records.isEmpty)
}

@Test func aTableThatIsNotAUsableStoreIsNoStore() throws {
  func store(_ change: (ErstFirmware) -> Void) -> ErstStore<ErstFirmware>? {
    let firmware = ErstFirmware()
    change(firmware)
    return ErstStore(firmware)
  }
  func resum(_ firmware: ErstFirmware) {
    firmware.table[9] = 0
    firmware.table[9] = 0 &- firmware.table.reduce(0, &+)
  }
  #expect(store { _ in } != nil)
  // A damaged table.
  #expect(store { $0.table[60] ^= 0x40 } == nil)
  // Another table's signature.
  #expect(
    store {
      $0.table[0] = UInt8(ascii: "B")
      resum($0)
    } == nil)
  // More entries than the table has room for.
  #expect(
    store {
      $0.table[44] &+= 1
      resum($0)
    } == nil)
  // Cut short.
  #expect(store { $0.table.removeLast(32) } == nil)
  // No way to clear a record: the entries of BEGIN_CLEAR do nothing else.
  #expect(
    store { firmware in
      var at = 48
      while at < firmware.table.count {
        if firmware.table[at] == ErstAction.beginClear.rawValue {
          firmware.table[at] = ErstAction.beginDummyWrite.rawValue
        }
        at += 32
      }
      resum(firmware)
    } == nil)
  // The range is the store itself, which the kernel would have to lay out.
  #expect(store { $0.attributes = 2 } == nil)
  // A range too small for any record.
  #expect(ErstStore(ErstFirmware(rangeBytes: 64)) == nil)
}

// Collection examines a bounded number of records however many the store holds.
@Test func collectionExaminesABoundedNumberOfRecords() throws {
  let firmware = ErstFirmware()
  firmware.recordLimit = 100_000
  for identifier in 1...50_000 { firmware.addForeignRecord(identifier: UInt64(identifier)) }
  let store = try #require(ErstStore(firmware))
  let before = firmware.actions.count
  #expect(collect(store, limit: 8) == nil)
  let reads = firmware.actions[before...].filter { $0 == ErstAction.beginRead.rawValue }.count
  #expect(reads == 8)
  #expect(firmware.records.count == 50_000)
}

/// Registers and memory for running instruction lists directly.
private final class Bank: ErstPlatform {
  var table: [UInt8]
  var memory: [UInt64: UInt64] = [:]
  var ports: [UInt64: UInt64] = [:]
  var bytes: [UInt64: UInt8] = [:]
  var stalled: UInt64 = 0
  /// Called on each stall: lets a test change a register while it is waited on.
  var onStall: ((Bank) -> Void)?

  init(_ entries: [TestErstEntry]) { table = erstTable(entries) }
  var tableBytes: UInt64 { UInt64(table.count) }
  func tableByte(_ offset: UInt64) -> UInt8 { table[Int(offset)] }
  func readRegister(space: UInt8, address: UInt64, bytes: UInt8) -> UInt64? {
    space == 0 ? memory[address] : ports[address]
  }
  func writeRegister(space: UInt8, address: UInt64, bytes: UInt8, value: UInt64) -> Bool {
    if space == 0 { memory[address] = value } else { ports[address] = value }
    return true
  }
  func loadByte(physical: UInt64) -> UInt8? { bytes[physical] }
  func storeByte(physical: UInt64, _ value: UInt8) -> Bool {
    bytes[physical] = value
    return true
  }
  func stall(microseconds: UInt64) {
    stalled += microseconds
    onStall?(self)
  }

  func machine(_ limits: ErstLimits = ErstLimits()) -> ErstMachine<Bank> {
    ErstMachine(platform: self, limits: limits, entries: UInt64((table.count - 48) / 32))
  }
}

private func step(
  _ instruction: UInt8, _ address: UInt64 = 0, value: UInt64 = 0, action: ErstAction = .end
) -> TestErstEntry {
  TestErstEntry(
    action: action.rawValue, instruction: instruction, accessSize: 4, address: address, value: value)
}

@Test func anActionRunsOnlyItsOwnInstructionsInTableOrder() {
  let bank = Bank([
    step(3, 0x10, value: 1),
    step(3, 0x18, value: 9, action: .beginRead),
    step(3, 0x10, value: 2),
  ])
  var context = ErstContext()
  #expect(bank.machine().run(.end, &context))
  #expect(bank.memory == [0x10: 2])
}

@Test func theVariablesAddSubtractAndStore() {
  let bank = Bank([
    step(5, 0x10), step(6, 0x18), step(8), step(7, 0x20),  // 0x20 = var1 + var2
    step(9), step(9), step(7, 0x28),  // 0x28 = var1 - var2
    step(10, 0x20), step(11, 0x28),  // += value, -= value
  ])
  bank.memory = [0x10: 100, 0x18: 7]
  var context = ErstContext(value: 3)
  #expect(bank.machine().run(.end, &context))
  #expect(bank.memory[0x20] == 110)
  #expect(bank.memory[0x28] == 90)
}

@Test func aFieldIsReadAndWrittenThroughItsShiftAndMask() {
  var read = step(0, 0x10)
  read.bitOffset = 4
  read.mask = 0xff
  var write = step(3, 0x18, value: 0xabc)
  write.bitOffset = 8
  write.mask = 0xff
  var preserving = write
  preserving.address = 0x20
  preserving.flags = 1
  let bank = Bank([write, preserving, read])
  bank.memory = [0x10: 0x1_2345, 0x18: 0xffff_ffff, 0x20: 0xffff_ffff]
  var context = ErstContext()
  #expect(bank.machine().run(.end, &context))
  #expect(context.value == 0x34)
  // Without the preserve flag the rest of the register is written as zero.
  #expect(bank.memory[0x18] == 0xbc00)
  #expect(bank.memory[0x20] == 0xffff_bcff)
}

@Test func portRegistersAreReachedThroughPortIO() {
  var port = step(3, 0x80, value: 5)
  port.space = 1
  var unknown = port
  unknown.space = 3
  let bank = Bank([port])
  var context = ErstContext()
  #expect(bank.machine().run(.end, &context))
  #expect(bank.ports == [0x80: 5] && bank.memory.isEmpty)
  // A register in a space this kernel has no access to stops the action.
  #expect(!Bank([unknown]).machine().run(.end, &context))
}

@Test func aSkipPassesOverTheNextInstructionWhenTheRegisterMatches() {
  func run(register: UInt64) -> [UInt64: UInt64] {
    let bank = Bank([step(14, 0x10), step(3, 0x20, value: 1), step(3, 0x28, value: 1)])
    bank.memory = [0x10: register]
    var context = ErstContext(value: 6)
    #expect(bank.machine().run(.end, &context))
    return bank.memory
  }
  #expect(run(register: 6)[0x20] == nil)
  #expect(run(register: 6)[0x28] == 1)
  #expect(run(register: 5)[0x20] == 1)
}

// A jump can loop; an instruction list that never ends is stopped.
@Test func anInstructionListThatNeverEndsIsStopped() {
  let bank = Bank([step(10, 0x10), step(15)])
  bank.memory = [0x10: 0]
  var context = ErstContext(value: 0)
  let limits = ErstLimits(steps: 500)
  #expect(!bank.machine(limits).run(.end, &context))
  #expect(bank.stalled == 0)
}

@Test func aJumpContinuesAtTheInstructionItNames() {
  let bank = Bank([step(15), step(3, 0x20, value: 1), step(3, 0x28, value: 1)])
  var context = ErstContext(value: 2)
  #expect(bank.machine().run(.end, &context))
  #expect(bank.memory == [0x28: 1])
}

@Test func aStallWhileTrueWaitsUntilTheRegisterChangesButNotForever() {
  let entries = [step(5, 0x18), step(13, 0x10), step(3, 0x20, value: 1)]
  let limits = ErstLimits(minimumWaitMicroseconds: 100, maximumWaitMicroseconds: 10_000)

  let changing = Bank(entries)
  changing.memory = [0x10: 1, 0x18: 25]
  changing.onStall = { if $0.stalled >= 100 { $0.memory[0x10] = 0 } }
  var context = ErstContext(value: 1)
  #expect(changing.machine(limits).run(.end, &context))
  #expect(changing.stalled == 100)
  #expect(changing.memory[0x20] == 1)

  let stuck = Bank(entries)
  stuck.memory = [0x10: 1, 0x18: 0]
  context = ErstContext(value: 1)
  #expect(!stuck.machine(limits).run(.end, &context))
  #expect(stuck.stalled <= limits.maximumWaitMicroseconds)
  #expect(stuck.memory[0x20] == nil)
}

@Test func aStallLongerThanTheWaitBoundStopsTheAction() {
  let limits = ErstLimits(minimumWaitMicroseconds: 100, maximumWaitMicroseconds: 10_000)
  let bank = Bank([step(12)])
  var context = ErstContext(value: 40)
  #expect(bank.machine(limits).run(.end, &context))
  #expect(bank.stalled == 40)
  context = ErstContext(value: 1_000_000)
  #expect(!bank.machine(limits).run(.end, &context))
  #expect(bank.stalled == 40)
}

@Test func dataIsMovedBetweenTheTwoBasesEvenWhenTheRangesOverlap() {
  func moved(source: UInt64, destination: UInt64) -> [UInt8] {
    let bank = Bank([step(16, 0x10), step(17, 0x18), step(6, 0x20), step(18, 0x28)])
    bank.memory = [0x10: source, 0x18: destination, 0x20: 8, 0x28: 0x100]
    for index in 0..<16 { bank.bytes[0x1100 + UInt64(index)] = UInt8(index) }
    var context = ErstContext()
    #expect(bank.machine().run(.end, &context))
    return (0..<8).map { bank.bytes[destination + 0x100 + UInt64($0)] ?? 0xee }
  }
  #expect(moved(source: 0x1000, destination: 0x5000) == Array(0..<8))
  #expect(moved(source: 0x1000, destination: 0x1003) == Array(0..<8))
  #expect(moved(source: 0x1004, destination: 0x1000) == Array(4..<12))

  // A move the table has no business asking for is refused.
  let bank = Bank([step(6, 0x20), step(18, 0x28)])
  bank.memory = [0x20: UInt64.max, 0x28: 0]
  var context = ErstContext()
  #expect(!bank.machine().run(.end, &context))
  #expect(bank.bytes.isEmpty)
}

@Test func anInstructionThisKernelDoesNotKnowStopsTheAction() {
  let bank = Bank([step(3, 0x10, value: 1), step(40), step(3, 0x18, value: 1)])
  var context = ErstContext()
  #expect(!bank.machine().run(.end, &context))
  #expect(bank.memory[0x18] == nil)
}
