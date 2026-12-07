import TarwinTime
import Testing
import XCTest

/// Firmware's tables as bytes at physical addresses, counting every read.
private struct Firmware: FirmwareTableMemory {
  var bytes: [UInt64: UInt8] = [:]
  var reads = 0

  mutating func byte(at physical: UInt64) -> UInt8? {
    reads += 1
    return bytes[physical]
  }

  mutating func place(_ table: [UInt8], at physical: UInt64) {
    for (index, byte) in table.enumerated() { bytes[physical + UInt64(index)] = byte }
  }
}

private func little(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> (UInt64($0) * 8)) }
}

/// Makes `table` sum to zero by its byte at `at`.
private func sealed(_ table: [UInt8], at: Int, over: Int? = nil) -> [UInt8] {
  var table = table
  table[at] = 0
  let sum = table.prefix(over ?? table.count).reduce(UInt8(0)) { $0 &+ $1 }
  table[at] = 0 &- sum
  return table
}

/// A system description table: the 36-byte header, then `body`.
private func table(_ signature: String, _ body: [UInt8], claimedLength: UInt32? = nil) -> [UInt8] {
  var bytes = Array(signature.utf8) + little(UInt64(claimedLength ?? UInt32(36 + body.count)), 4)
  bytes += [1, 0] + Array("TARWIN".utf8) + Array("TESTTEST".utf8) + little(1, 4)
  bytes += Array("TWIN".utf8) + little(1, 4) + body
  return claimedLength == nil ? sealed(bytes, at: 9) : bytes
}

private func rootPointer(revision: UInt8, narrow: UInt32, wide: UInt64) -> [UInt8] {
  var bytes = Array("RSD PTR ".utf8) + [0] + Array("TARWIN".utf8) + [revision] + little(UInt64(narrow), 4)
  bytes = sealed(bytes, at: 8)
  guard revision >= 2 else { return bytes }
  bytes += little(36, 4) + little(wide, 8) + [0, 0, 0, 0]
  return sealed(bytes, at: 32)
}

private struct FixedTable {
  var port: UInt32 = 0x608
  var blockBytes: UInt8 = 4
  var flags: UInt32 = 0
  /// Address space and address of the extended block; nil for a table of
  /// the first revision, which ends before it.
  var extended: (space: UInt8, address: UInt64)? = (1, 0)

  var bytes: [UInt8] {
    var body = [UInt8](repeating: 0, count: (extended == nil ? 116 : 244) - 36)
    body.replaceSubrange(40..<44, with: little(UInt64(port), 4))
    body[55] = blockBytes
    body.replaceSubrange(76..<80, with: little(UInt64(flags), 4))
    if let extended {
      body[172] = extended.space
      body[173] = 32
      body.replaceSubrange(176..<184, with: little(extended.address, 8))
    }
    return table("FACP", body)
  }
}

private func eventTimerTable(space: UInt8 = 0, address: UInt64 = 0xfed0_0000) -> [UInt8] {
  table("HPET", little(0x8086_a201, 4) + [space, 64, 0, 0] + little(address, 8) + [0, 0x80, 0, 0])
}

/// A machine's tables: a root pointer at 0xe0000, the root table at 1 MiB
/// and each listed table 64 KiB after the last.
private func machine(_ tables: [[UInt8]], wide: Bool = true) -> Firmware {
  var firmware = Firmware()
  var entries: [UInt8] = []
  for (index, bytes) in tables.enumerated() {
    let at = UInt64(0x20_0000 + index * 0x1_0000)
    firmware.place(bytes, at: at)
    entries += little(at, wide ? 8 : 4)
  }
  firmware.place(table(wide ? "XSDT" : "RSDT", entries), at: 0x10_0000)
  firmware.place(
    rootPointer(revision: wide ? 2 : 0, narrow: wide ? 0 : 0x10_0000, wide: wide ? 0x10_0000 : 0),
    at: 0xe_0000)
  return firmware
}

private func find(_ firmware: inout Firmware) -> Result<AcpiReferenceTimers, AcpiTableFailure> {
  findAcpiReferenceTimers(rootPointer: 0xe_0000, memory: &firmware)
}

@Suite struct AcpiReferenceTimerLookupTests {
  @Test func bothTimersAreFoundThroughEitherRootTable() throws {
    for wide in [true, false] {
      var firmware = machine(
        [table("APIC", [1, 2, 3]), FixedTable().bytes, eventTimerTable()], wide: wide)
      let timers = try find(&firmware).get()
      #expect(timers.powerTimer?.register == .port(0x608))
      #expect(timers.powerTimer?.description == .acpiPowerTimer(fixedFlags: 0))
      #expect(timers.eventTimer == 0xfed0_0000)
    }
  }

  @Test func theExtendedBlockSupersedesThePortBlock() throws {
    var fixed = FixedTable()
    fixed.extended = (1, 0xb008)
    var firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer?.register == .port(0xb008))

    fixed.extended = (0, 0xfe00_0408)
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer?.register == .memory(0xfe00_0408))

    // An address space nothing here reads names no timer, rather than
    // falling back to a block the firmware superseded.
    fixed.extended = (3, 0x40)
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer == nil)

    // A table of the first revision has only the port block.
    fixed.extended = nil
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer?.register == .port(0x608))
  }

  @Test func theFixedFlagsDecideTheTimersWidthAndPresence() throws {
    var fixed = FixedTable()
    fixed.flags = 1 << 8
    var firmware = machine([fixed.bytes])
    #expect(
      try find(&firmware).get().powerTimer?.description == .acpiPowerTimer(fixedFlags: 1 << 8))

    fixed.flags = 1 << 20  // hardware-reduced: the block is not implemented
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer == nil)

    fixed = FixedTable()
    fixed.blockBytes = 0
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer == nil)

    fixed = FixedTable()
    fixed.port = 0
    firmware = machine([fixed.bytes])
    #expect(try find(&firmware).get().powerTimer == nil)
  }

  @Test func anEventTimerOutsideMemoryIsNoTimer() throws {
    var firmware = machine([eventTimerTable(space: 1)])
    #expect(try find(&firmware).get().eventTimer == nil)
    firmware = machine([eventTimerTable(address: 0)])
    #expect(try find(&firmware).get().eventTimer == nil)
  }

  @Test func aDamagedTimerTableLeavesOnlyThatTimerAbsent() throws {
    var damaged = FixedTable().bytes
    damaged[76] ^= 1
    var firmware = machine([damaged, eventTimerTable()])
    var timers = try find(&firmware).get()
    #expect(timers.powerTimer == nil)
    #expect(timers.eventTimer == 0xfed0_0000)

    var cut = eventTimerTable()
    cut[44] ^= 0x10
    firmware = machine([FixedTable().bytes, cut])
    timers = try find(&firmware).get()
    #expect(timers.powerTimer?.register == .port(0x608))
    #expect(timers.eventTimer == nil)
  }

  @Test func aRootThatCannotBeTrustedNamesNothing() {
    let sound = machine([FixedTable().bytes, eventTimerTable()])

    var firmware = sound
    firmware.bytes[0xe_0000 + 10]! ^= 1  // the root pointer's first twenty bytes
    #expect(find(&firmware) == .failure(.malformed))

    firmware = sound
    firmware.bytes[0xe_0000 + 34]! ^= 1  // only the extended checksum covers this
    #expect(find(&firmware) == .failure(.malformed))

    firmware = sound
    firmware.bytes[0x10_0000 + 40]! ^= 1  // an entry of the root table
    #expect(find(&firmware) == .failure(.malformed))

    firmware = sound
    firmware.bytes[0x10_0000 + 37] = nil
    #expect(find(&firmware) == .failure(.unreadable))

    firmware = sound
    firmware.bytes[0xe_0000 + 3] = nil
    #expect(find(&firmware) == .failure(.unreadable))

    firmware = Firmware()
    #expect(findAcpiReferenceTimers(rootPointer: 0, memory: &firmware) == .failure(.malformed))
    #expect(firmware.reads == 0)
  }

  @Test func aRootTableWithMoreEntriesThanAnyMachineHasIsRefusedUnread() {
    var firmware = Firmware()
    firmware.place(rootPointer(revision: 2, narrow: 0, wide: 0x10_0000), at: 0xe_0000)
    firmware.place(table("XSDT", [], claimedLength: 36 + 8 * 100_000), at: 0x10_0000)
    #expect(find(&firmware) == .failure(.malformed))
    #expect(firmware.reads < 200)
  }

  /// Performance (AGENTS.md): the lookup reads the root and the two tables
  /// it answers from. What else firmware describes, and how large, costs
  /// four bytes a table.
  @Test func theLookupCostsTheSameWhateverTheOtherTablesHold() throws {
    func reads(foreignBytes: UInt32) throws -> Int {
      var tables = (0..<60).map { _ in table("SSDT", [], claimedLength: foreignBytes) }
      tables += [FixedTable().bytes, eventTimerTable()]
      var firmware = machine(tables)
      let timers = try find(&firmware).get()
      #expect(timers.powerTimer != nil && timers.eventTimer != nil)
      return firmware.reads
    }
    let small = try reads(foreignBytes: 36)
    #expect(try reads(foreignBytes: 64 << 20) == small)

    // And nothing after both timers are found is read at all.
    var early = machine([FixedTable().bytes, eventTimerTable()])
    _ = try find(&early).get()
    var late = machine(
      [FixedTable().bytes, eventTimerTable()] + (0..<60).map { _ in table("SSDT", []) })
    _ = try find(&late).get()
    // The root table's own checksum is the only part that grows.
    #expect(late.reads - early.reads == 60 * 8)
  }
}

/// A machine's time hardware on one clock of femtoseconds: a counter, an
/// event timer block at 0xfed00000 and a power-management timer at port
/// 0x608, with reads that take time.
private struct Bus: PlatformTimerBus {
  var femtoseconds: UInt64 = 3_000_000_000_000
  var counterHz: UInt64 = 2_995_200_000
  /// The event timer's period in femtoseconds and whether it is 64 bits.
  var periodFS: UInt64 = 69_841_279  // 14.31818 MHz
  var wide = true
  var revision: UInt32 = 1
  var configuration: UInt32 = 0
  var configurationSticks = true
  /// Counts the main counter held when it was last started.
  var eventBase: UInt64 = 0xffff_fff0
  var startedAt: UInt64? = nil
  var powerBits: UInt64 = 24
  var hasEventTimer = true
  var hasPorts = true
  var portReads = 0
  var registerReads = 0
  var relaxes = 0
  /// A power-management timer that never counts.
  var powerTimerStands = false
  var writes: [(UInt64, UInt32)] = []

  private func count(_ hz: UInt64, since: UInt64 = 0) -> UInt64 {
    let (q, r) = (femtoseconds - since).quotientAndRemainder(dividingBy: 1_000_000_000_000_000)
    let whole = hz.multipliedFullWidth(by: r)
    return q * hz + (1_000_000_000_000_000 as UInt64).dividingFullWidth(whole).quotient
  }

  private var mainCounter: UInt64 {
    guard let startedAt else { return eventBase }
    let ticks = (femtoseconds - startedAt) / periodFS
    return wide ? eventBase &+ ticks : (eventBase &+ ticks) & 0xffff_ffff
  }

  mutating func readCounter() -> UInt64? {
    femtoseconds += 20_000_000
    return count(counterHz)
  }

  mutating func port32(_ port: UInt64) -> UInt32? {
    guard hasPorts, port == 0x608 else { return nil }
    portReads += 1
    femtoseconds += 1_000_000_000
    if powerTimerStands { return 0x1234 }
    return UInt32(truncatingIfNeeded: count(3_579_545) & ((1 << powerBits) - 1))
  }

  mutating func register32(_ physical: UInt64) -> UInt32? {
    guard hasEventTimer, physical >= 0xfed0_0000, physical < 0xfed0_0400 else { return nil }
    registerReads += 1
    femtoseconds += 300_000_000
    switch physical - 0xfed0_0000 {
    case 0x00: return revision | (wide ? 1 << 13 : 0) | 0x8086 << 16
    case 0x04: return UInt32(periodFS)
    case 0x10: return configuration
    case 0xf0: return UInt32(truncatingIfNeeded: mainCounter)
    case 0xf4: return UInt32(truncatingIfNeeded: mainCounter >> 32)
    default: return 0
    }
  }

  mutating func setRegister32(_ physical: UInt64, _ value: UInt32) -> Bool {
    guard hasEventTimer, physical == 0xfed0_0010 else { return false }
    writes.append((physical, value))
    if configurationSticks {
      if value & 1 != 0, startedAt == nil { startedAt = femtoseconds }
      configuration = value
    }
    return true
  }

  mutating func relax() { relaxes += 1 }

  mutating func wait(nanoseconds: UInt64) { femtoseconds += nanoseconds * 1_000_000 }
}

private let both = AcpiReferenceTimers(
  powerTimer: .init(register: .port(0x608), description: .acpiPowerTimer(fixedFlags: 0)),
  eventTimer: 0xfed0_0000)

@Suite struct EventTimerBlockTests {
  @Test func aHaltedCounterIsSetRunningAndNothingElseIsChanged() throws {
    var bus = Bus()
    bus.configuration = 0b10  // legacy replacement routing, as firmware left it
    let block = try #require(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus))
    #expect(bus.writes.map(\.1) == [0b11])
    let first = try #require(block.count(bus: &bus))
    bus.wait(nanoseconds: 1_000_000)
    let second = try #require(block.count(bus: &bus))
    #expect(second > first)

    // A counter that already runs is left alone.
    bus.writes = []
    _ = try #require(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus))
    #expect(bus.writes.isEmpty)
  }

  @Test func aBlockThatIsNotAnEventTimerIsRefused() {
    var bus = Bus()
    bus.revision = 0
    #expect(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus) == nil)
    bus = Bus()
    bus.periodFS = 0
    #expect(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus) == nil)
    bus = Bus()
    bus.periodFS = 100_000_001  // slower than the specification allows
    #expect(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus) == nil)
    bus = Bus()
    bus.configurationSticks = false
    #expect(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus) == nil)
    bus = Bus()
    bus.hasEventTimer = false
    #expect(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus) == nil)
    #expect(EventTimerBlock.start(base: .max - 8, bus: &bus) == nil)
  }

  /// The counter is 16 counts short of carrying into its high half, and a
  /// read takes four counts: the two halves must be of one instant.
  @Test func aWideCounterIsReadWholeAcrossACarry() throws {
    var bus = Bus()
    let block = try #require(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus))
    var last = try #require(block.count(bus: &bus))
    for _ in 0..<64 {
      let next = try #require(block.count(bus: &bus))
      #expect(next > last && next - last < 64)
      last = next
    }
    #expect(last > 0x1_0000_0000)
  }

  @Test func aNarrowCounterWrapsAndTheCalibrationFollowsIt() throws {
    var bus = Bus()
    bus.wide = false
    let block = try #require(EventTimerBlock.start(base: 0xfed0_0000, bus: &bus))
    #expect(block.description.bits == 32)
    let first = try #require(block.count(bus: &bus))
    #expect(first >= 0xffff_fff0)
    bus.wait(nanoseconds: 10_000)
    #expect(try #require(block.count(bus: &bus)) < first)

    bus = Bus()
    bus.wide = false
    let result = calibrateCounter(report: .exact(bus.counterHz), timers: both, bus: &bus)
    #expect(try result.get().counter.evidence == .corroborated)
  }
}

@Suite struct PlatformCalibrationTests {
  @Test func theEventTimerIsTheReferenceWhereItStarts() throws {
    var bus = Bus()
    let result = try calibrateCounter(report: .exact(bus.counterHz), timers: both, bus: &bus).get()
    #expect(result.reference == .eventTimer)
    #expect(result.counter == CalibratedCounter(frequency: bus.counterHz, evidence: .corroborated))
    #expect(bus.portReads == 0)
  }

  @Test func thePowerTimerIsTheReferenceWhereNoEventTimerStarts() throws {
    for timers in [both, AcpiReferenceTimers(powerTimer: both.powerTimer)] {
      var bus = Bus()
      bus.revision = 0
      let result = try calibrateCounter(report: .exact(bus.counterHz), timers: timers, bus: &bus)
        .get()
      #expect(result.reference == .powerTimer)
      #expect(result.counter.evidence == .corroborated)
      #expect(bus.portReads > 1)
    }
  }

  @Test func aCounterNothingStatesIsMeasuredAgainstEitherTimer() throws {
    for eventTimer in [true, false] {
      var bus = Bus()
      bus.hasEventTimer = eventTimer
      let result = try calibrateCounter(
        report: .nominal(3_000_000_000), timers: both, bus: &bus
      ).get()
      #expect(result.reference == (eventTimer ? .eventTimer : .powerTimer))
      guard case .measured(let uncertainty) = result.counter.evidence else {
        Issue.record("not measured")
        continue
      }
      let off =
        result.counter.frequency > bus.counterHz
        ? result.counter.frequency - bus.counterHz : bus.counterHz - result.counter.frequency
      #expect(off <= uncertainty)
      #expect(off <= bus.counterHz / 1_000_000 * 500)
    }
  }

  /// A reference that contradicts the report ends the boot's calibration;
  /// the other timer is not asked until one agrees.
  @Test func aContradictedReportIsNotTakenToTheOtherTimer() {
    var bus = Bus()
    let result = calibrateCounter(report: .exact(bus.counterHz * 2), timers: both, bus: &bus)
    #expect(result == .failure(.notCorroborated))
    #expect(bus.portReads == 0)
  }

  @Test func aMachineWithNeitherTimerHasOnlyItsReport() throws {
    var bus = Bus()
    let none = AcpiReferenceTimers()
    let result = try calibrateCounter(report: .exact(bus.counterHz), timers: none, bus: &bus).get()
    #expect(result.reference == nil)
    #expect(result.counter.evidence == .reported)
    #expect(calibrateCounter(report: .nominal(1), timers: none, bus: &bus) == .failure(.noFrequency))
  }

  @Test func aTimerThatCannotBeReadFailsTheCalibration() {
    var bus = Bus()
    bus.hasEventTimer = false
    bus.hasPorts = false
    #expect(
      calibrateCounter(report: .exact(bus.counterHz), timers: both, bus: &bus)
        == .failure(.referenceUnreadable))
  }

  /// Nothing waits by a clock before there is one: the bus only relaxes,
  /// and a timer that never counts ends the calibration instead of holding
  /// the boot.
  @Test func aTimerThatStandsStillEndsTheCalibration() {
    var bus = Bus()
    bus.hasEventTimer = false
    bus.powerTimerStands = true
    let result = calibrateCounter(report: .exact(bus.counterHz), timers: both, bus: &bus)
    guard case .failure = result else {
      Issue.record("calibrated against a timer that does not count")
      return
    }
    #expect(bus.relaxes > 0)
  }

  @Test func theCalibrationRunsFromTheRootPointer() throws {
    var firmware = machine([table("APIC", []), FixedTable().bytes, eventTimerTable()])
    var bus = Bus()
    let result = try calibrateCounter(
      report: .exact(bus.counterHz), acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus
    ).get()
    #expect(result.reference == .eventTimer)
    #expect(result.counter.evidence == .corroborated)

    // No ACPI: the report alone, and nothing of firmware is read.
    firmware = Firmware()
    bus = Bus()
    let alone = try calibrateCounter(
      report: .exact(bus.counterHz), acpiRootPointer: 0, memory: &firmware, bus: &bus
    ).get()
    #expect(alone.reference == nil && alone.counter.evidence == .reported)
    #expect(firmware.reads == 0)

    // A root that cannot be trusted is not a machine without a reference.
    firmware = machine([FixedTable().bytes])
    firmware.bytes[0x10_0000 + 9]! ^= 1
    #expect(
      calibrateCounter(
        report: .exact(bus.counterHz), acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus)
        == .failure(.referenceUnreadable))
  }
}

/// CPUID frequency evidence for the complete x64 platform calibration
/// composition. Unsupported leaves read as zero and every leaf read is
/// recorded, matching the architectural decoder's input contract.
private final class X64PlatformCPUID {
  let maximumBasic: UInt32
  let leaf1ECX: UInt32
  let maximumHypervisor: UInt32
  let ratio: (denominator: UInt32, numerator: UInt32, crystalHz: UInt32)
  let hypervisorKHz: UInt32
  let baseMHz: UInt32
  private(set) var reads: [UInt32] = []

  init(
    maximumBasic: UInt32,
    leaf1ECX: UInt32 = 0,
    maximumHypervisor: UInt32 = 0,
    ratio: (denominator: UInt32, numerator: UInt32, crystalHz: UInt32) = (0, 0, 0),
    hypervisorKHz: UInt32 = 0,
    baseMHz: UInt32 = 0
  ) {
    self.maximumBasic = maximumBasic
    self.leaf1ECX = leaf1ECX
    self.maximumHypervisor = maximumHypervisor
    self.ratio = ratio
    self.hypervisorKHz = hypervisorKHz
    self.baseMHz = baseMHz
  }

  func leaf(_ leaf: UInt32) -> X64CpuidLeaf {
    reads.append(leaf)
    switch leaf {
    case 0: return (maximumBasic, 0, 0, 0)
    case 1: return (0, 0, leaf1ECX, 0)
    case 0x15: return (ratio.denominator, ratio.numerator, ratio.crystalHz, 0)
    case 0x16: return (baseMHz, 0, 0, 0)
    case 0x4000_0000: return (maximumHypervisor, 0, 0, 0)
    case 0x4000_0010: return (hypervisorKHz, 0, 0, 0)
    default: return (0, 0, 0, 0)
    }
  }
}

@Suite struct X64PlatformCalibrationTests {
  /// The exact crystal-ratio evidence is carried into the ACPI calibration:
  /// 24 MHz × 624/5 is exactly the test machine's 2.9952 GHz counter.
  @Test func crystalRatioEvidenceIsCorroboratedThroughTheAcpiReference() throws {
    let cpuid = X64PlatformCPUID(
      maximumBasic: 0x16,
      ratio: (denominator: 5, numerator: 624, crystalHz: 24_000_000),
      baseMHz: 3_000)
    var firmware = machine([table("APIC", []), FixedTable().bytes, eventTimerTable()])
    var bus = Bus()
    let result = try calibrateX64Counter(
      cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus
    ).get()
    #expect(result.reference == .eventTimer)
    #expect(result.counter == CalibratedCounter(frequency: bus.counterHz, evidence: .corroborated))
    #expect(cpuid.reads.contains(0x15))
    #expect(!cpuid.reads.contains(0x4000_0000))
    #expect(!cpuid.reads.contains(0x4000_0010))
  }

  /// CPUID leaf 16H is only a nominal processor frequency. The composition
  /// measures the real counter against the reference instead of publishing
  /// the nominal number as exact counter evidence.
  @Test func nominalBaseFrequencyIsMeasuredAgainstThePlatformReference() throws {
    let cpuid = X64PlatformCPUID(maximumBasic: 0x16, baseMHz: 3_000)
    var firmware = machine([FixedTable().bytes, eventTimerTable()])
    var bus = Bus()
    let result = try calibrateX64Counter(
      cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus
    ).get()
    #expect(result.reference == .eventTimer)
    guard case .measured(let uncertainty) = result.counter.evidence else {
      Issue.record("nominal CPUID evidence was promoted instead of measured")
      return
    }
    let off =
      result.counter.frequency > bus.counterHz
      ? result.counter.frequency - bus.counterHz : bus.counterHz - result.counter.frequency
    #expect(off <= uncertainty)
    #expect(result.counter.frequency != 3_000_000_000)
  }

  /// When the basic leaves do not cover the ratio or base frequency, exact
  /// hypervisor timing evidence remains usable under its own leaf-presence
  /// contract.
  @Test func hypervisorFrequencyEvidenceIsCorroboratedWhenBasicLeavesAreAbsent() throws {
    let cpuid = X64PlatformCPUID(
      maximumBasic: 0x14,
      leaf1ECX: 1 << 31,
      maximumHypervisor: 0x4000_0010,
      hypervisorKHz: 2_995_200)
    var firmware = machine([FixedTable().bytes, eventTimerTable()])
    var bus = Bus()
    let result = try calibrateX64Counter(
      cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus
    ).get()
    #expect(result.counter == CalibratedCounter(frequency: bus.counterHz, evidence: .corroborated))
    #expect(!cpuid.reads.contains(0x15))
    #expect(!cpuid.reads.contains(0x16))
    #expect(cpuid.reads.contains(0x4000_0010))
  }

  /// No ACPI is a valid no-reference machine only for exact counter
  /// evidence. Nominal evidence still cannot become a clock by itself.
  @Test func withoutAcpiOnlyExactCpuidEvidenceCanPublishAClock() throws {
    let exact = X64PlatformCPUID(
      maximumBasic: 0x16,
      ratio: (denominator: 5, numerator: 624, crystalHz: 24_000_000),
      baseMHz: 3_000)
    var firmware = Firmware()
    var bus = Bus()
    let reported = try calibrateX64Counter(
      cpuid: exact.leaf, acpiRootPointer: 0, memory: &firmware, bus: &bus
    ).get()
    #expect(reported.reference == nil)
    #expect(reported.counter == CalibratedCounter(frequency: bus.counterHz, evidence: .reported))
    #expect(firmware.reads == 0)

    let nominal = X64PlatformCPUID(maximumBasic: 0x16, baseMHz: 3_000)
    firmware = Firmware()
    bus = Bus()
    #expect(
      calibrateX64Counter(
        cpuid: nominal.leaf, acpiRootPointer: 0, memory: &firmware, bus: &bus)
        == .failure(.noFrequency))
  }

  /// Firmware that states ACPI but cannot be trusted is not silently
  /// treated as a machine without a second reference.
  @Test func malformedAcpiFailsClosedEvenWhenCpuidStatesAnExactFrequency() {
    let cpuid = X64PlatformCPUID(
      maximumBasic: 0x16,
      ratio: (denominator: 5, numerator: 624, crystalHz: 24_000_000),
      baseMHz: 3_000)
    var firmware = machine([FixedTable().bytes, eventTimerTable()])
    firmware.bytes[0x10_0000 + 9]! ^= 1
    var bus = Bus()
    #expect(
      calibrateX64Counter(
        cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus)
        == .failure(.referenceUnreadable))
  }

  /// A contradicted exact report remains a boot refusal; the composition
  /// does not fall back to leaf 16H as though a nominal frequency could
  /// repair exact evidence the reference contradicts.
  @Test func contradictedCpuidEvidenceIsNotRepairedByTheNominalLeaf() {
    let cpuid = X64PlatformCPUID(
      maximumBasic: 0x16,
      ratio: (denominator: 5, numerator: 1_248, crystalHz: 24_000_000),
      baseMHz: 3_000)
    var firmware = machine([FixedTable().bytes, eventTimerTable()])
    var bus = Bus()
    #expect(
      calibrateX64Counter(
        cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus)
        == .failure(.notCorroborated))
    #expect(bus.portReads == 0)
  }

  /// CPUID leaf presence is architectural evidence even for leaf 1: a
  /// processor whose maximum basic leaf is zero must not manufacture a
  /// hypervisor bit by reading a leaf it does not state.
  @Test func leafOneIsNotReadWhenTheProcessorStatesNoBasicLeaves() {
    let cpuid = X64PlatformCPUID(maximumBasic: 0, leaf1ECX: 1 << 31)
    #expect(x64CounterFrequencyReport(cpuid: cpuid.leaf) == .none)
    #expect(cpuid.reads == [0])
  }
}

final class X64PlatformCalibrationPerformanceTests: XCTestCase {
  /// The complete x64 boot composition runs once per machine boot. Its cost
  /// is the calibration interval and the bounded firmware-table walk, never
  /// the number of CPUs, timers or later clock updates; repeating whole
  /// independent machine calibrations keeps hidden allocation or scaling in
  /// the composition visible here.
  func testCompleteX64BootCalibrationBenchmark() {
    let cpuid = X64PlatformCPUID(
      maximumBasic: 0x16,
      ratio: (denominator: 5, numerator: 624, crystalHz: 24_000_000),
      baseMHz: 3_000)
    measure {
      for _ in 0..<8 {
        var firmware = machine([table("APIC", []), FixedTable().bytes, eventTimerTable()])
        var bus = Bus()
        guard
          case .success(let result) = calibrateX64Counter(
            cpuid: cpuid.leaf, acpiRootPointer: 0xe_0000, memory: &firmware, bus: &bus)
        else {
          XCTFail("x64 machine did not calibrate")
          return
        }
        XCTAssertEqual(result.counter.frequency, bus.counterHz)
      }
    }
  }
}
