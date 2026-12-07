import TarwinDevice
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A deterministic mediated configuration space. Reads and writes are dword
/// exact; failure injection means the transaction did not complete and makes
/// no mutation, matching the platform contract.
private final class MsiConfigModel: PciMsiConfigAccess {
  var dwords: [UInt32: UInt32] = [:]
  var readCount = 0
  var writeCount = 0
  var writeCounts: [UInt32: Int] = [:]
  var failingWrites: [UInt32: Int] = [:]

  func read32(_ offset: UInt32) -> UInt32? {
    guard offset < 4096, offset & 3 == 0 else { return nil }
    readCount += 1
    return dwords[offset] ?? 0
  }

  func write32(_ offset: UInt32, _ value: UInt32) -> Bool {
    guard offset < 4096, offset & 3 == 0 else { return false }
    writeCount += 1
    writeCounts[offset, default: 0] += 1
    if (failingWrites[offset] ?? 0) > 0 {
      failingWrites[offset]! -= 1
      return false
    }
    dwords[offset] = value
    return true
  }

  func word(_ offset: UInt32) -> UInt16 {
    let dword = dwords[offset & ~UInt32(3)] ?? 0
    return UInt16(truncatingIfNeeded: dword >> ((offset & 2) * 8))
  }

  func setWord(_ offset: UInt32, _ value: UInt16) {
    let aligned = offset & ~UInt32(3)
    let shift = (offset & 2) * 8
    let mask = UInt32(0xffff) << shift
    let old = dwords[aligned] ?? 0
    dwords[aligned] = (old & ~mask) | (UInt32(value) << shift)
  }
}

/// A deterministic MSI-X BAR mapping keyed by BAR-relative byte offset.
private final class MsiXTableModel: PciMsiXTableAccess {
  var dwords: [UInt64: UInt32] = [:]
  var readCount = 0
  var writeCount = 0
  var writeCounts: [UInt64: Int] = [:]
  var failingWrites: [UInt64: Int] = [:]
  /// Writes whose device mutation completes but whose completion answer is
  /// uncertain once, the case an idempotent retry must survive.
  var uncertainCompletedWrites: Set<UInt64> = []

  func read32(_ offset: UInt64) -> UInt32? {
    guard offset < 0x10000, offset & 3 == 0 else { return nil }
    readCount += 1
    return dwords[offset] ?? 0
  }

  func write32(_ offset: UInt64, _ value: UInt32) -> Bool {
    guard offset < 0x10000, offset & 3 == 0 else { return false }
    writeCount += 1
    writeCounts[offset, default: 0] += 1
    if (failingWrites[offset] ?? 0) > 0 {
      failingWrites[offset]! -= 1
      return false
    }
    dwords[offset] = value
    if uncertainCompletedWrites.contains(offset) {
      uncertainCompletedWrites.remove(offset)
      return false
    }
    return true
  }

  subscript(offset: UInt64) -> UInt32 {
    get { dwords[offset] ?? 0 }
    set { dwords[offset] = newValue }
  }
}


/// Physical device-memory model used to prove the ECAM and BAR adapters
/// calculate exact addresses and propagate uncertainty.
private final class PhysicalMemoryModel: PciMsiPhysicalMemory {
  var dwords: [UInt64: UInt32] = [:]
  var reads: [UInt64] = []
  var writes: [UInt64] = []
  var failingWrites: Set<UInt64> = []

  func readDword(at address: UInt64) -> UInt32? {
    guard address & 3 == 0 else { return nil }
    reads.append(address)
    return dwords[address] ?? 0
  }

  func writeDword(at address: UInt64, _ value: UInt32) -> Bool {
    guard address & 3 == 0 else { return false }
    writes.append(address)
    if failingWrites.contains(address) { return false }
    dwords[address] = value
    return true
  }
}

private func msiCapability(wide: Bool = true, masking: Bool = true) -> MsiCapability {
  MsiCapability(
    offset: 0x40, capableVectorCount: 8, uses64BitAddress: wide,
    perVectorMasking: masking,
    maskOffset: masking ? (wide ? 0x50 : 0x4c) : nil,
    pendingOffset: masking ? (wide ? 0x54 : 0x50) : nil)
}

private func msiAssignment(
  count: UInt16 = 4,
  address: UInt64 = 0x0123_4567_89ab_c000,
  data: UInt16 = 0x40
) -> MsiVectorAssignment {
  MsiVectorAssignment(count: count, messageAddress: address, messageData: data)!
}

private func msixCapability(tableSize: UInt16 = 4) -> MsiXCapability {
  MsiXCapability(
    offset: 0x60, tableSize: tableSize,
    table: MsiXBarStructure(
      barIndex: 0, offset: 0x100, bytes: UInt64(tableSize) * 16),
    pendingBits: MsiXBarStructure(
      barIndex: 0, offset: 0x8000,
      bytes: UInt64((UInt32(tableSize) + 63) / 64) * 8))
}

final class PciMsiPlatformTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func makeMsiConfig(masking: Bool = true, wide: Bool = true)
    -> (MsiConfigModel, MsiCapability)
  {
    let config = MsiConfigModel()
    // In real hardware the static capability bits read back even though
    // writes to them are ignored. Seeding them proves the adapter preserves
    // rather than manufactures those bits.
    // Multiple-message-capable encodes eight messages as exponent three in
    // control bits 3...1. The writable MME field starts zero.
    var control: UInt16 = 3 << 1
    if wide { control |= 0x80 }
    if masking { control |= 0x100 }
    config.setWord(0x42, control)
    return (config, msiCapability(wide: wide, masking: masking))
  }

  func testMsiProgrammingUsesRealConfigLayoutAndExactReadback() {
    let (config, capability) = makeMsiConfig()
    var platform = PciMsiConfigPlatform(access: config)
    let assignment = msiAssignment()
    var programming = MsiVectorProgramming(capability: capability, assignment: assignment)!

    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .complete)
    XCTAssertEqual(config.dwords[0x44], UInt32(truncatingIfNeeded: assignment.messageAddress))
    XCTAssertEqual(config.dwords[0x48], UInt32(truncatingIfNeeded: assignment.messageAddress >> 32))
    XCTAssertEqual(config.word(0x4c), assignment.messageData)
    XCTAssertEqual(config.dwords[0x50], assignment.allocationMask)
    XCTAssertEqual(config.word(0x42), capability.controlValue(enabled: true, count: assignment.count))
  }

  func testMsiUncertaintyRetriesTheSameIdempotentRegisterStep() {
    let (config, capability) = makeMsiConfig()
    var platform = PciMsiConfigPlatform(access: config)
    let assignment = msiAssignment()
    // The data word lives entirely in dword 0x4c. Refuse its first write
    // transaction; the retry must rewrite the same exact value rather than
    // advancing on uncertain evidence.
    config.failingWrites[0x4c] = 1
    var programming = MsiVectorProgramming(capability: capability, assignment: assignment)!

    XCTAssertFalse(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .writingData)
    XCTAssertEqual(config.word(0x4c), 0)
    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .complete)
    XCTAssertEqual(config.word(0x4c), assignment.messageData)
    XCTAssertEqual(config.writeCounts[0x4c], 2)
  }

  func testMsiActivationClearsOnlyTheExactVectorMaskBitIdempotently() {
    let (config, capability) = makeMsiConfig()
    var platform = PciMsiConfigPlatform(access: config)
    let assignment = msiAssignment()
    var programming = MsiVectorProgramming(capability: capability, assignment: assignment)!
    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(config.dwords[0x50], assignment.allocationMask)

    var activation = MsiVectorActivation(
      capability: capability, assignment: assignment, vector: 2)!
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(config.dwords[0x50], assignment.allocationMask & ~(UInt32(1) << 2))

    let writesAfterFirst = config.writeCount
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(config.writeCount, writesAfterFirst)
    XCTAssertEqual(config.dwords[0x50], assignment.allocationMask & ~(UInt32(1) << 2))
  }

  func testMsiActivationRefusesASubstitutedMessageWithoutUnmasking() {
    let (config, capability) = makeMsiConfig()
    var platform = PciMsiConfigPlatform(access: config)
    let assignment = msiAssignment()
    var programming = MsiVectorProgramming(capability: capability, assignment: assignment)!
    XCTAssertTrue(programming.advance(platform: &platform))
    // A racing or faulting device has substituted another base message. The
    // exact-vector activation must not turn that message loose.
    config.dwords[0x4c] = UInt32(assignment.messageData | 1)

    var activation = MsiVectorActivation(
      capability: capability, assignment: assignment, vector: 1)!
    XCTAssertFalse(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .verifyingMessage)
    XCTAssertEqual(config.dwords[0x50], assignment.allocationMask)
  }

  func testMsiNarrowCapabilityRejectsAHighAddressAtThePlatformBoundary() {
    let (config, capability) = makeMsiConfig(wide: false)
    var platform = PciMsiConfigPlatform(access: config)
    let assignment = MsiVectorAssignment(
      count: 4, messageAddress: 0x1_0000_0000, messageData: 0x40)!
    XCTAssertFalse(
      platform.writeMessageAddress(capability: capability, assignment: assignment))
  }

  func testMsiXRejectsATruncatedStructureWithoutWritingPastItsEnd() {
    let table = MsiXTableModel()
    var platform = PciMsiXTablePlatform(
      capabilityOffset: 0x40, config: MsiConfigModel(), tableMemory: table)
    let truncated = MsiXBarStructure(barIndex: 2, offset: 0x100, bytes: 16)
    let assignment = MsiXVectorAssignment(
      vector: 1, messageAddress: 0xfee0_0000, messageData: 0x40)!

    XCTAssertFalse(platform.writeMaskedEntry(table: truncated, assignment: assignment))
    XCTAssertFalse(platform.verifyMaskedEntry(table: truncated, assignment: assignment))
    XCTAssertFalse(platform.unmaskEntry(table: truncated, assignment: assignment))
    XCTAssertEqual(table[0x100], 0)
    XCTAssertEqual(table[0x104], 0)
    XCTAssertEqual(table[0x108], 0)
    XCTAssertEqual(table[0x10c], 0)
  }

  func testMsiXProgrammingWritesExactTableEntriesThroughBarAccess() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    // Encoded table size is size-minus-one in the low eleven control bits.
    config.setWord(0x62, UInt16(capability.tableSize - 1))
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let first = MsiXVectorAssignment(vector: 2, messageAddress: 0x0123_4567_0000_2000, messageData: 22)!
    let second = MsiXVectorAssignment(vector: 0, messageAddress: 0x0123_4567_0000_0000, messageData: 20)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [first, second])!

    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .complete)
    for assignment in [second, first] {
      let base = 0x100 + UInt64(assignment.vector) * 16
      XCTAssertEqual(tableMemory[base], UInt32(truncatingIfNeeded: assignment.messageAddress))
      XCTAssertEqual(tableMemory[base + 4], UInt32(truncatingIfNeeded: assignment.messageAddress >> 32))
      XCTAssertEqual(tableMemory[base + 8], assignment.messageData)
      XCTAssertEqual(tableMemory[base + 12], 1)
    }
    XCTAssertEqual(config.word(0x62) & 0xc000, 0x8000)
    XCTAssertEqual(config.word(0x62) & 0x07ff, UInt16(capability.tableSize - 1))
  }

  func testMsiXUncertainControlWriteRetriesTheWholeMaskedEntry() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    config.setWord(0x62, UInt16(capability.tableSize - 1))
    tableMemory.failingWrites[0x100 + 12] = 1
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let assignment = MsiXVectorAssignment(vector: 0, messageAddress: 0x5000, messageData: 9)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [assignment])!

    XCTAssertFalse(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .writingEntry(0))
    XCTAssertEqual(tableMemory[0x100], UInt32(assignment.messageAddress))
    XCTAssertEqual(tableMemory[0x108], assignment.messageData)
    XCTAssertEqual(tableMemory[0x10c], 0)

    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(tableMemory[0x10c], 1)
    XCTAssertEqual(tableMemory.writeCounts[0x100], 2)
    XCTAssertEqual(tableMemory.writeCounts[0x108], 2)
    XCTAssertEqual(tableMemory.writeCounts[0x10c], 2)
  }

  func testMsiXActivationUnmasksOnlyTheVerifiedExactEntry() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    config.setWord(0x62, UInt16(capability.tableSize - 1))
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let first = MsiXVectorAssignment(vector: 0, messageAddress: 0x1000, messageData: 10)!
    let second = MsiXVectorAssignment(vector: 2, messageAddress: 0x2000, messageData: 22)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [first, second])!
    XCTAssertTrue(programming.advance(platform: &platform))

    var activation = MsiXEntryActivation(capability: capability, assignment: second)!
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(tableMemory[0x100 + 12], 1)
    XCTAssertEqual(tableMemory[0x100 + 2 * 16 + 12], 0)

    let writes = tableMemory.writeCount
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(tableMemory.writeCount, writes)
  }

  func testMsiXActivationRetriesAnUncertainCompletedUnmask() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let assignment = MsiXVectorAssignment(vector: 1, messageAddress: 0x3000, messageData: 31)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [assignment])!
    XCTAssertTrue(programming.advance(platform: &platform))
    let controlOffset = UInt64(0x100 + 16 + 12)
    tableMemory.uncertainCompletedWrites.insert(controlOffset)

    var activation = MsiXEntryActivation(capability: capability, assignment: assignment)!
    XCTAssertFalse(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .unmaskingEntry)
    XCTAssertEqual(tableMemory[controlOffset], 0, "the write completed even though its answer was uncertain")
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .complete)
    XCTAssertEqual(tableMemory[controlOffset], 0)
  }

  func testMsiXActivationRefusesReservedOrSubstitutedControlState() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let assignment = MsiXVectorAssignment(vector: 1, messageAddress: 0x3000, messageData: 31)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [assignment])!
    XCTAssertTrue(programming.advance(platform: &platform))
    let controlOffset = UInt64(0x100 + 16 + 12)
    tableMemory[controlOffset] = 3

    var activation = MsiXEntryActivation(capability: capability, assignment: assignment)!
    XCTAssertFalse(activation.advance(platform: &platform))
    XCTAssertEqual(tableMemory[controlOffset], 3)
  }

  func testMsiXRetirementMasksEveryVectorBeforeRestoringFunctionDelivery() {
    let config = MsiConfigModel()
    let tableMemory = MsiXTableModel()
    let capability = msixCapability()
    config.setWord(0x62, UInt16(capability.tableSize - 1))
    var platform = PciMsiXTablePlatform(
      capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
    let first = MsiXVectorAssignment(vector: 1, messageAddress: 0x1000, messageData: 1)!
    let second = MsiXVectorAssignment(vector: 2, messageAddress: 0x2000, messageData: 2)!
    var programming = MsiXVectorProgramming(capability: capability, assignments: [first, second])!
    XCTAssertTrue(programming.advance(platform: &platform))
    // Make one entry live before retirement; retirement is the transition
    // that must make both exact entries unreachable before indices or
    // remapping messages are released.
    var activation = MsiXEntryActivation(capability: capability, assignment: first)!
    XCTAssertTrue(activation.advance(platform: &platform))

    var retirement = MsiXVectorRetirement(capability: capability, vectors: [2, 1])!
    XCTAssertTrue(retirement.advance(platform: &platform))
    XCTAssertEqual(tableMemory[0x100 + 16 + 12], 1)
    XCTAssertEqual(tableMemory[0x100 + 32 + 12], 1)
    XCTAssertEqual(config.word(0x62) & 0xc000, 0x8000)
  }

  func testFirmwareEcamCompositionInitRejectsInvalidGeometry() {
    let valid = DeviceRange(base: 0x4000_0000, length: 2 << 20)
    XCTAssertNotNil(FirmwareEcam(segment: 0, firstBus: 4, lastBus: 5, registers: valid))
    XCTAssertNil(FirmwareEcam(segment: 0, firstBus: 5, lastBus: 4, registers: valid))
    XCTAssertNil(
      FirmwareEcam(
        segment: 0, firstBus: 4, lastBus: 5,
        registers: DeviceRange(base: 0x4000_0000, length: 1 << 20)))
    XCTAssertNil(
      FirmwareEcam(
        segment: 0, firstBus: 4, lastBus: 5,
        registers: DeviceRange(base: 0x4000_0000 + 0x1000, length: 2 << 20)))
  }

  func testEcamAccessCalculatesTheExactFunctionAddressAndPropagatesUncertainty() {
    let memory = PhysicalMemoryModel()
    let ecam = FirmwareEcam(
      segment: 0, firstBus: 0x10, lastBus: 0x1f,
      registers: DeviceRange(base: 0x4000_0000, length: 16 << 20))!
    var access = EcamMsiConfigAccess(
      ecam: ecam, bus: 0x12, device: 3, function: 5, memory: memory)!
    // bus-relative 2 << 20, device 3 << 15, function 5 << 12, register 0x44.
    let expected = UInt64(0x4000_0000) + UInt64(2 << 20) + UInt64(3 << 15) + UInt64(5 << 12) + UInt64(0x44)
    memory.dwords[expected] = 0x1122_3344

    XCTAssertEqual(access.read32(0x44), 0x1122_3344)
    XCTAssertEqual(memory.reads, [expected])
    memory.failingWrites.insert(expected)
    XCTAssertFalse(access.write32(0x44, 0xaabb_ccdd))
    XCTAssertEqual(memory.dwords[expected], 0x1122_3344)
    memory.failingWrites.remove(expected)
    XCTAssertTrue(access.write32(0x44, 0xaabb_ccdd))
    XCTAssertEqual(memory.dwords[expected], 0xaabb_ccdd)
    XCTAssertNil(access.read32(0x42))
    XCTAssertFalse(access.write32(0x1000, 0))
    let outsideRejected: Bool
    switch EcamMsiConfigAccess(ecam: ecam, bus: 0x20, device: 0, function: 0, memory: memory) {
    case .some: outsideRejected = false
    case .none: outsideRejected = true
    }
    XCTAssertTrue(outsideRejected)
  }

  func testBarAccessBoundsOffsetsBeforeAddingTheTrustedBase() {
    let memory = PhysicalMemoryModel()
    var access = BarMsiXTableAccess(barBase: 0x8000_0000, barBytes: 0x1000, memory: memory)!
    XCTAssertTrue(access.write32(0x100, 0xdead_beef))
    XCTAssertEqual(memory.dwords[0x8000_0100], 0xdead_beef)
    XCTAssertEqual(access.read32(0x100), 0xdead_beef)
    XCTAssertNil(access.read32(0xffd))
    XCTAssertTrue(access.write32(0xffc, 1), "the last whole dword of the BAR is inside the extent")
    XCTAssertFalse(access.write32(0xffe, 1))
    XCTAssertNil(access.read32(0x1000))
    let wrappingRejected: Bool
    switch BarMsiXTableAccess(barBase: UInt64.max - 3, barBytes: 4, memory: memory) {
    case .some: wrappingRejected = false
    case .none: wrappingRejected = true
    }
    let emptyRejected: Bool
    switch BarMsiXTableAccess(barBase: 0x1000, barBytes: 0, memory: memory) {
    case .some: emptyRejected = false
    case .none: emptyRejected = true
    }
    XCTAssertTrue(wrappingRejected)
    XCTAssertTrue(emptyRejected)
  }

  /// Activation of the last architected entry must cost the same direct
  /// table accesses as activation of the first: no scan of unrelated table
  /// entries or vector history is allowed on an interrupt completion path.
  func testMsiXActivationBenchmarkIsFlatAcrossTableIndex() {
    func measure(vector: UInt16, iterations: Int) -> UInt64 {
      let config = MsiConfigModel()
      let tableMemory = MsiXTableModel()
      let capability = msixCapability(tableSize: 2048)
      var platform = PciMsiXTablePlatform(
        capabilityOffset: capability.offset, config: config, tableMemory: tableMemory)
      let assignment = MsiXVectorAssignment(
        vector: vector, messageAddress: 0x7000, messageData: 7)!
      XCTAssertTrue(
        platform.writeMaskedEntry(table: capability.table, assignment: assignment))
      let start = Self.nanoseconds()
      let controlOffset = capability.table.offset + UInt64(vector) * 16 + 12
      for _ in 0..<iterations {
        // Activation is a first-publication operation. Restore masked state
        // directly in the memory model so every iteration measures the same
        // verify-then-unmask work rather than a guaranteed verification
        // failure of an already live entry.
        tableMemory[controlOffset] = 1
        var activation = MsiXEntryActivation(capability: capability, assignment: assignment)!
        XCTAssertTrue(activation.advance(platform: &platform))
      }
      return Self.nanoseconds() - start
    }

    let iterations = 1024
    let first = measure(vector: 0, iterations: iterations)
    let last = measure(vector: 2047, iterations: iterations)
    print("msi-x activation platform benchmark: \(first) ns at entry 0, \(last) ns at entry 2047")
    XCTAssertLessThanOrEqual(
      last, first * 3 + 1_000_000,
      "entry activation cost grew with the MSI-X table index")
  }
}
