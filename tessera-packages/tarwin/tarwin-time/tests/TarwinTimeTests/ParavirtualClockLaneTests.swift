import TarwinTime
import Testing

private let clockLaneHost = ParavirtualHypervisor(
  tarwin: true, clock: true, stealTime: false, kick: false, yield: false,
  stableClock: true, featureBase: ParavirtualGuestABI.x64CompatibleBase)

/// Guest memory for the two x64 clock records with independent host-wire
/// publishers. The publishers use the same sequence discipline as a real
/// host so the ownership tests exercise the production readers rather than a
/// parallel shortcut.
private final class ClockLaneMemory: @unchecked Sendable {
  let wall = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 4)
  let system = UnsafeMutableRawPointer.allocate(byteCount: 64, alignment: 4)
  let wallAddress: UInt64
  let systemAddress: UInt64
  private(set) var translations = 0

  init(wallAddress: UInt64 = 0x7000, systemAddress: UInt64 = 0x7040) {
    self.wallAddress = wallAddress
    self.systemAddress = systemAddress
    wall.initializeMemory(as: UInt8.self, repeating: 0, count: 16)
    system.initializeMemory(as: UInt8.self, repeating: 0, count: 64)
  }

  /// Test-memory translation oracle: exactly the two registered virtual
  /// records map, everything else is unmapped evidence.
  func translate(_ pointer: UnsafeRawPointer) -> UInt64? {
    translations += 1
    if pointer == UnsafeRawPointer(wall) { return wallAddress }
    if pointer == UnsafeRawPointer(system) { return systemAddress }
    return nil
  }

  deinit {
    wall.deallocate()
    system.deallocate()
  }

  func publishWall(seconds: UInt32, nanoseconds: UInt32) {
    wall.storeBytes(of: UInt32(1), as: UInt32.self)
    wall.storeBytes(of: seconds, toByteOffset: 4, as: UInt32.self)
    wall.storeBytes(of: nanoseconds, toByteOffset: 8, as: UInt32.self)
    wall.storeBytes(of: UInt32(2), as: UInt32.self)
  }

  func publishSystem(
    anchor: UInt64, systemTime: UInt64, multiplier: UInt32 = 1 << 31,
    shift: Int8 = 1, stable: Bool = true
  ) {
    let version = system.load(as: UInt32.self)
    system.storeBytes(of: version | 1, as: UInt32.self)
    system.storeBytes(of: anchor, toByteOffset: 8, as: UInt64.self)
    system.storeBytes(of: systemTime, toByteOffset: 16, as: UInt64.self)
    system.storeBytes(of: multiplier, toByteOffset: 24, as: UInt32.self)
    system.storeBytes(of: shift, toByteOffset: 28, as: Int8.self)
    system.storeBytes(of: stable ? UInt8(1) : UInt8(0), toByteOffset: 29, as: UInt8.self)
    system.storeBytes(of: (version | 1) &+ 1, as: UInt32.self)
  }
}

/// Minimal x64 MSR machine: it records exact traffic, can fault a selected
/// write or read, and otherwise implements the architectural readback state.
private final class ClockLaneMSRs {
  private(set) var writes: [(UInt32, UInt64)] = []
  private(set) var reads: [UInt32] = []
  private var values: [UInt32: UInt64] = [:]
  var refuseWriteCount: Int?
  var unreadable = false
  var readbackOverride: UInt64?

  func write(_ msr: UInt32, _ value: UInt64) -> Bool {
    writes.append((msr, value))
    if let refuseWriteCount, writes.count == refuseWriteCount { return false }
    values[msr] = value
    return true
  }

  func read(_ msr: UInt32) -> UInt64? {
    reads.append(msr)
    guard !unreadable else { return nil }
    return readbackOverride ?? values[msr]
  }
}

@Suite struct ParavirtualClockLaneTests {
  private let wallAddress = UInt64(0x7000)
  private let systemAddress = UInt64(0x7040)

  @Test func bootSetupBindsWallAndSystemRecordsOnlyAfterExactRegistration() throws {
    let memory = ClockLaneMemory()
    memory.publishWall(seconds: 20, nanoseconds: 0)
    memory.publishSystem(anchor: 1_000, systemTime: 5_000)
    let msrs = ClockLaneMSRs()

    let outcome = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)

    guard case .bound(let binding) = outcome else {
      Issue.record("exact boot registration did not bind the clock records")
      return
    }
    #expect(msrs.writes.map { $0.0 } == [
      ParavirtualGuestABI.x64WallClockMSR,
      ParavirtualGuestABI.x64SystemTimeMSR,
    ])
    #expect(msrs.writes.map { $0.1 } == [wallAddress, systemAddress | 1])
    #expect(msrs.reads == [ParavirtualGuestABI.x64SystemTimeMSR])
    #expect(memory.translations == 2)
    #expect(binding.lane.cpu == 0)
    #expect(binding.wallClock.read(barrier: {})?.nanosecondsSinceZero == 20_000_000_000)
    #expect(
      binding.lane.sample(barrier: {})
        == ParavirtualClockSample(
          tscTimestamp: 1_000, systemTime: 5_000, multiplier: 1 << 31,
          shift: 1, stable: true))

    // The lane snapshot is the unchanged-scale rendezvous, not a casual pair
    // of one record read and one counter read. At this scale one raw tick is
    // exactly one nanosecond.
    let snapshot = try #require(
      binding.lane.snapshot(hypervisor: clockLaneHost, counter: { 1_000 }, barrier: {}))
    #expect(snapshot.counter == 1_000)
    #expect(snapshot.systemTime == 5_000)
    #expect(snapshot.machineStable)

    // The preferred boot composition reads both bound records at one exact
    // instant and publishes the UTC seed into the synthetic nanosecond clock.
    let bootstrap = try #require(
      ParavirtualSystemClockBootstrap(
        lane: binding.lane, wallClock: binding.wallClock,
        hypervisor: clockLaneHost, counter: { 1_000 }, barrier: {}))
    #expect(bootstrap.snapshot == snapshot)
    #expect(bootstrap.counter == 5_001)
    let reading = try #require(bootstrap.clocks.read(counter: bootstrap.counter))
    #expect(reading.utc == 20_000_005_000)
  }

  @Test func validationFailuresProduceNoArchitecturalWrite() {
    let memory = ClockLaneMemory()
    let msrs = ClockLaneMSRs()

    let invalidCPU = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 4, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(invalidCPU == .invalidCPU)

    let noClock = ParavirtualHypervisor(
      tarwin: true, clock: false, stealTime: false, kick: false, yield: false,
      stableClock: false, featureBase: ParavirtualGuestABI.x64CompatibleBase)
    let unavailable = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: noClock,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(unavailable == .unavailable)

    // Overlapping publication ranges are placement corruption even though
    // each address is aligned and inside the machine width by itself.
    let overlap = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: wallAddress + 4,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(overlap == .invalidPlacement)

    // Virtual memory shape is validated before either MSR write, so a bad
    // second binding cannot leave a hidden partial registration.
    let badWall = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall.advanced(by: 1)),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(badWall == .invalidWallClockRecord)
    let badSystem = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system.advanced(by: 1)),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(badSystem == .invalidSystemTimeRecord)
    #expect(memory.translations == 0)
    #expect(msrs.writes.isEmpty)
    #expect(msrs.reads.isEmpty)
  }

  @Test func translationEvidenceMustExactlyMatchBothRegisteredPhysicalRecords() {
    let memory = ClockLaneMemory()
    let msrs = ClockLaneMSRs()

    let missingWall = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: { _ in nil },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(missingWall == .untranslatedWallClockRecord)

    let wrongWall = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: { _ in systemAddress },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(wrongWall == .wallClockTranslationMismatch(systemAddress))

    let missingSystem = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: { pointer in
        pointer == UnsafeRawPointer(memory.wall) ? wallAddress : nil
      },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(missingSystem == .untranslatedSystemTimeRecord)

    let wrongSystem = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 4,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: { _ in wallAddress },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(wrongSystem == .systemTimeTranslationMismatch(wallAddress))
    #expect(msrs.writes.isEmpty)
    #expect(msrs.reads.isEmpty)
  }

  @Test func bootFailureStagingPreservesTheExactPartialPublication() {
    let memory = ClockLaneMemory()

    let wallRefused = ClockLaneMSRs()
    wallRefused.refuseWriteCount = 1
    let first = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 1,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: wallRefused.write, readMSR: wallRefused.read)
    #expect(first == .wallClockWriteRefused)
    #expect(wallRefused.writes.count == 1)
    #expect(wallRefused.reads.isEmpty)

    let systemRefused = ClockLaneMSRs()
    systemRefused.refuseWriteCount = 2
    let second = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 1,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: systemRefused.write, readMSR: systemRefused.read)
    #expect(second == .systemTimeWriteRefused)
    #expect(systemRefused.writes.count == 2)
    #expect(systemRefused.reads.isEmpty)

    let unreadable = ClockLaneMSRs()
    unreadable.unreadable = true
    let unknown = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 1,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: unreadable.write, readMSR: unreadable.read)
    #expect(unknown == .systemTimeReadbackUnavailable)

    let mismatch = ClockLaneMSRs()
    mismatch.readbackOverride = 0
    let wrong = unsafe ParavirtualClockLanes.bootX64ForCurrentCPU(
      cpu: 0, cpuCount: 1,
      wallClockAddress: wallAddress, systemTimeAddress: systemAddress,
      physicalBits: 48,
      wallClockRecord: UnsafeRawPointer(memory.wall),
      systemTimeRecord: UnsafeRawPointer(memory.system),
      hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: mismatch.write, readMSR: mismatch.read)
    #expect(wrong == .systemTimeReadbackMismatch(0))
  }

  @Test func secondarySetupIsSystemTimeOnlyAndNeverRepublishesTheGlobalWallClock() throws {
    let memory = ClockLaneMemory()
    memory.publishSystem(anchor: 2_000, systemTime: 9_000)
    let msrs = ClockLaneMSRs()
    let outcome = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 3, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)

    guard case .bound(let lane) = outcome else {
      Issue.record("secondary exact registration did not bind its lane")
      return
    }
    #expect(lane.cpu == 3)
    #expect(memory.translations == 1)
    #expect(msrs.writes.map { $0.0 } == [ParavirtualGuestABI.x64SystemTimeMSR])
    #expect(msrs.writes.map { $0.1 } == [systemAddress | 1])
    #expect(msrs.reads == [ParavirtualGuestABI.x64SystemTimeMSR])
    #expect(!msrs.writes.contains { $0.0 == ParavirtualGuestABI.x64WallClockMSR })

    let sameCPUOtherMemory = ClockLaneMemory()
    let otherLane = try #require(
      unsafe X64ParavirtualClockLane(
        cpu: 3, cpuCount: 4, record: UnsafeRawPointer(sameCPUOtherMemory.system)))
    #expect(lane != otherLane)
  }

  @Test func secondaryValidationAndReadbackFailuresNeverBindMemory() {
    let memory = ClockLaneMemory()
    let msrs = ClockLaneMSRs()
    let invalidCPU = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 4, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(invalidCPU == .invalidCPU)
    let invalidPlacement = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 4, address: systemAddress + 1, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(invalidPlacement == .invalidPlacement)
    let invalidRecord = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system.advanced(by: 1)), hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(invalidRecord == .invalidRecord)
    #expect(memory.translations == 0)
    #expect(msrs.writes.isEmpty)

    let missing = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: { _ in nil },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(missing == .untranslatedRecord)
    let wrongTranslation = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: { _ in systemAddress + 0x40 },
      writeMSR: msrs.write, readMSR: msrs.read)
    #expect(wrongTranslation == .translationMismatch(systemAddress + 0x40))
    #expect(msrs.writes.isEmpty)

    let mismatch = ClockLaneMSRs()
    mismatch.readbackOverride = systemAddress
    let wrong = unsafe ParavirtualClockLanes.systemTimeX64ForCurrentCPU(
      cpu: 0, cpuCount: 4, address: systemAddress, physicalBits: 48,
      record: UnsafeRawPointer(memory.system), hypervisor: clockLaneHost,
      translate: memory.translate,
      writeMSR: mismatch.write, readMSR: mismatch.read)
    #expect(wrong == .readbackMismatch(systemAddress))
  }

  @Test func teardownRequiresExactDisabledReadbackBeforeRecordMemoryMayBeUnpinned() {
    let endpoint = ClockLaneMSRs()
    #expect(
      ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
        cpu: 1, cpuCount: 2, writeMSR: endpoint.write, readMSR: endpoint.read)
        == .completed)
    #expect(endpoint.writes.map { $0.0 } == [ParavirtualGuestABI.x64SystemTimeMSR])
    #expect(endpoint.writes.map { $0.1 } == [0])
    #expect(endpoint.reads == [ParavirtualGuestABI.x64SystemTimeMSR])

    let mismatch = ClockLaneMSRs()
    mismatch.readbackOverride = systemAddress | 1
    #expect(
      ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
        cpu: 1, cpuCount: 2, writeMSR: mismatch.write, readMSR: mismatch.read)
        == .readbackMismatch(systemAddress | 1))

    let writeRefused = ClockLaneMSRs()
    writeRefused.refuseWriteCount = 1
    #expect(
      ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
        cpu: 1, cpuCount: 2, writeMSR: writeRefused.write, readMSR: writeRefused.read)
        == .writeRefused)
    #expect(writeRefused.reads.isEmpty)

    let unreadable = ClockLaneMSRs()
    unreadable.unreadable = true
    #expect(
      ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
        cpu: 1, cpuCount: 2, writeMSR: unreadable.write, readMSR: unreadable.read)
        == .readbackUnavailable)

    let invalid = ClockLaneMSRs()
    #expect(
      ParavirtualClockLanes.teardownX64SystemTimeForCurrentCPU(
        cpu: 2, cpuCount: 2, writeMSR: invalid.write, readMSR: invalid.read)
        == .invalidCPU)
    #expect(invalid.writes.isEmpty)
  }

  @Test func laneBootstrapRefusesUnstableOrTornScaleEvidence() throws {
    let memory = ClockLaneMemory()
    memory.publishSystem(anchor: 100, systemTime: 1_000, stable: false)
    let lane = try #require(
      unsafe X64ParavirtualClockLane(
        cpu: 0, cpuCount: 1, record: UnsafeRawPointer(memory.system)))
    let snapshot = try #require(
      lane.snapshot(hypervisor: clockLaneHost, counter: { 100 }, barrier: {}))
    #expect(!snapshot.machineStable)
    #expect(
      ParavirtualSystemClockBootstrap(
        lane: lane, hypervisor: clockLaneHost, counter: { 100 }, barrier: {}) == nil)

    // Drive a host republication into the first read barrier. The rendezvous
    // must reject the pair rather than bind one copy to the wrong scale epoch.
    memory.publishSystem(anchor: 100, systemTime: 1_000, stable: true)
    var firstBarrier = true
    #expect(
      lane.snapshot(hypervisor: clockLaneHost, counter: { 100 }) {
        if firstBarrier {
          firstBarrier = false
          memory.publishSystem(anchor: 200, systemTime: 2_000, stable: true)
        }
      } == nil)
  }
}
