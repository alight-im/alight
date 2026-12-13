import Foundation
import KCore
import TarwinCallKernel
import TarwinMM
import TarwinMMCalls
import TarwinMMReclaim
import TarwinMMVirt
import XCTest

@testable import TarwinMemoryKernel

/// Host-side byte storage used to seed compressed-pool fragmentation directly.
private struct PressureTestBytes: ByteBuffer {
  var data: [UInt8]
  var size: UInt64
  func byteCount() -> UInt64 { size }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
}

/// The kernel's pressure thread over a host's memory space, with its storage.
final class Pressure: @unchecked Sendable {
  let host: Host
  let pointer: UnsafeMutablePointer<KernelMemoryPressure<HostLock>>
  private let state: UnsafeMutablePointer<KernelMemoryPressureState>
  private let records: UnsafeMutableBufferPointer<PressureProcessRecord>
  private let victims: UnsafeMutableBufferPointer<PressureVictimSlot>
  private let events: UnsafeMutableBufferPointer<JetsamEvent>

  /// Thresholds are in pages of free memory.
  init(
    _ host: Host, processes: Int = 8, events eventCount: Int = 8, warning: UInt64 = 2,
    critical: UInt64 = 1, relief: UInt64 = 1, device: SwapDeviceClass = .phone,
    compressionColdness: UInt8 = .max, recompressionColdness: UInt8 = .max,
    swapColdness: UInt8 = .max, agingWatermarks: ReclaimWatermarks? = nil,
    reclaimOwnership: UnsafePointer<KernelMemoryReclaimOwnership>? = nil,
    productionEntry: Bool = false
  ) {
    self.host = host
    records = .allocate(capacity: processes)
    victims = .allocate(capacity: processes)
    victims.initialize(repeating: PressureVictimSlot())
    events = .allocate(capacity: eventCount)
    events.initialize(repeating: JetsamEvent())
    state = .allocate(capacity: 1)
    let size = Host.pageSize
    state.initialize(
      to: KernelMemoryPressureState(
        thresholds: MemoryPressureThresholds(
          warning: warning * size, critical: critical * size, relief: relief * size)!,
        victimSlots: victims, events: events))
    pointer = .allocate(capacity: 1)
    if productionEntry {
      guard let agingWatermarks, let reclaimOwnership,
        recompressionColdness == swapColdness,
        let coldness = ColdnessThresholds(cold: compressionColdness, coldest: swapColdness)
      else { fatalError("invalid production pressure fixture") }
      pointer.initialize(
        to: KernelMemoryPressure(
          memory: host.memory, state: state, records: records, device: device,
          coldness: coldness, backend: HostLock(sleepers: host.sleepers),
          agingWatermarks: agingWatermarks, reclaimOwnership: reclaimOwnership)!)
    } else {
      pointer.initialize(
        to: KernelMemoryPressure(
          memory: host.memory, state: state, records: records, device: device,
          compressionColdThreshold: compressionColdness, recompressionColdThreshold: recompressionColdness,
          swapColdThreshold: swapColdness, backend: HostLock(sleepers: host.sleepers),
          agingWatermarks: agingWatermarks, reclaimOwnership: reclaimOwnership)!)
    }
    host.pressureForFreeMemoryObservation = pointer
  }

  deinit {
    pointer.deallocate()
    state.deallocate()
    records.deallocate()
    victims.deallocate()
    events.deallocate()
  }

  var value: KernelMemoryPressure<HostLock> {
    unsafeAddress { UnsafePointer(pointer) }
  }

  /// The pinned pressure object in the form production waiting-fault entries
  /// take it. The fixture object itself owns the allocation's lifetime.
  var pressurePointer: UnsafePointer<KernelMemoryPressure<HostLock>> {
    UnsafePointer(pointer)
  }

  func step() -> KernelMemoryPressureStep {
    guard let step = pointer.pointee.step(host: host.machine()) else {
      fatalError("the test thread cannot take the pressure thread's turn")
    }
    return step
  }

  /// Step until the thread would sleep. Returns every step's report.
  @discardableResult
  func settle(limit: Int = 256) -> [KernelMemoryPressureStep] {
    var steps: [KernelMemoryPressureStep] = []
    while steps.count < limit {
      let step = step()
      steps.append(step)
      if step.rests { break }
    }
    return steps
  }

  var freePages: Int {
    host.memory.pointee.serialized { host.memory.pointee.memory.objects.freeOrdinaryPages() } ?? -1
  }
}

/// The kernel's pressure thread (Tarwin sections 13.10 and 14.5) over the
/// memory space.
final class PressureTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000

  /// Give `client` an object of `pages` pages that do not compress, mapped
  /// and resident. Returns the object and the words written to each page.
  private func fill(
    _ host: Host, _ client: inout Client, pages: Int, at address: UInt64, seed: UInt64
  ) -> (object: UInt64, words: [[UInt64]]) {
    let object = client.create(pages: UInt64(pages)).first
    var generator = SplitMix(state: seed)
    var written: [[UInt64]] = []
    for page in 0..<pages {
      let words = (0..<512).map { _ in generator.next() }
      XCTAssertEqual(client.write(object, offset: UInt64(page) * Host.pageSize, words), 0)
      written.append(words)
    }
    XCTAssertEqual(client.map(object, pages: UInt64(pages), at: address).status, 0)
    for page in 0..<pages {
      XCTAssertEqual(host.fault(client.process, address + UInt64(page) * Host.pageSize), .resume)
    }
    return (object, written)
  }

  // MARK: Free-memory threshold notices (section 13.10)

  private func writeOneWord(
    _ client: inout Client, object: UInt64, page: Int,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(
      client.write(object, offset: UInt64(page) * Host.pageSize, [UInt64(page + 1)]), 0,
      file: file, line: line)
  }

  private func assertObservation(
    _ observation: KernelFreeMemoryObservation?, freePages expectedPages: Int,
    critical: Bool = false, warning: Bool = false,
    criticalRelief: Bool = false, warningRelief: Bool = false,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    guard let observation else { return XCTFail("no free-memory observation", file: file, line: line) }
    XCTAssertEqual(observation.freeBytes, UInt64(expectedPages) * Host.pageSize, file: file, line: line)
    XCTAssertEqual(observation.crossedCritical, critical, file: file, line: line)
    XCTAssertEqual(observation.crossedWarning, warning, file: file, line: line)
    XCTAssertEqual(observation.crossedCriticalRelief, criticalRelief, file: file, line: line)
    XCTAssertEqual(observation.crossedWarningRelief, warningRelief, file: file, line: line)
    XCTAssertEqual(
      observation.crossedBoundary, critical || warning || criticalRelief || warningRelief,
      file: file, line: line)
  }

  func testFreeMemoryObservationReportsExactSerializedPressureBoundaryCrossings() {
    let host = Host(pagesPerObject: 32)
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 4)
    // This test is the observation edge's exact report contract, so the
    // machine's automatic call integration is detached and the test consumes
    // every sample explicitly. The automatic edge has its own test below.
    host.pressureForFreeMemoryObservation = nil
    var client = Client(host)
    let object = client.create(pages: 24, options: MemoryCallConstants.optionResizable).first

    // The first sample only installs the serialized baseline when memory is
    // outside every boundary. The relief boundaries are warning + 4 pages
    // (28) and critical + 4 pages (12).
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 32)

    // Allocation is first touch by the synchronous writer. Sampling after
    // each bounded batch names exactly the boundaries between the serialized
    // memory states, including boundaries crossed only as hysteresis edges.
    for page in 0..<6 { writeOneWord(&client, object: object, page: page) }
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 26, warningRelief: true)
    for page in 6..<9 { writeOneWord(&client, object: object, page: page) }
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 23, warning: true)
    for page in 9..<20 { writeOneWord(&client, object: object, page: page) }
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 12, criticalRelief: true)
    for page in 20..<24 { writeOneWord(&client, object: object, page: page) }
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 8, critical: true)

    // A sample with no intervening serialized memory change is not a new
    // crossing merely because memory remains below a threshold.
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 8)

    // Shrinking the object returns backing through the same memory owner.
    // Upward crossings are reported at each boundary in reverse order.
    XCTAssertEqual(client.resize(object, pages: 20), 0)
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 12, critical: true)
    XCTAssertEqual(client.resize(object, pages: 9), 0)
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 23, criticalRelief: true)
    XCTAssertEqual(client.resize(object, pages: 6), 0)
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 26, warning: true)
    XCTAssertEqual(client.resize(object, pages: 0), 0)
    assertObservation(pressure.value.sampleFreeMemory(), freePages: 32, warningRelief: true)
  }

  func testFreeMemoryObservationConsumesAnAlreadyLowFirstSampleAsADownwardCrossing() {
    let host = Host(pagesPerObject: 32)
    var client = Client(host)
    let object = client.create(pages: 25).first
    for page in 0..<25 { writeOneWord(&client, object: object, page: page) }

    // Install observation after memory is already critical. Comparing the
    // empty initial observation with the current reading is a downward
    // crossing of every boundary above that reading, so a composition that
    // starts pressure observation late cannot leave existing pressure
    // unnoticed until memory changes again.
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 4)
    assertObservation(
      pressure.value.sampleFreeMemory(), freePages: 7,
      critical: true, warning: true, criticalRelief: true, warningRelief: true)
  }

  func testPressureStepSynchronizesTheObservationBaselineWithCurrentMemory() {
    let host = Host(pagesPerObject: 32)
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 0)
    host.pressureForFreeMemoryObservation = nil
    var client = Client(host)
    let object = client.create(pages: 9, options: MemoryCallConstants.optionResizable).first

    assertObservation(pressure.value.sampleFreeMemory(), freePages: 32)
    for page in 0..<9 { writeOneWord(&client, object: object, page: page) }
    assertObservation(
      pressure.value.sampleFreeMemory(), freePages: 23, warning: true, warningRelief: true)

    // Return most of the backing without consuming the upward sample, then
    // run one pressure step. The step reads and may mutate memory itself; its
    // closing observation is what makes that current serialized state the
    // baseline.
    XCTAssertEqual(client.resize(object, pages: 1), 0)
    _ = pressure.step()

    // If the pressure step had not synchronized the baseline, allocating back
    // to the same low-water state would compare 23 with 23 and miss the new
    // downward crossing after pressure had visibly left the low state.
    XCTAssertEqual(client.resize(object, pages: 9), 0)
    for page in 0..<9 { writeOneWord(&client, object: object, page: page) }
    assertObservation(
      pressure.value.sampleFreeMemory(), freePages: 23, warning: true, warningRelief: true)
  }

  func testMemoryCallObservationKicksExactlyWhenBackingAllocationCrossesAPressureBoundary() {
    let host = Host()
    // Zero relief makes the entry and relief boundaries coincide, isolating
    // the exact first crossing of the warning boundary from the conservative
    // hysteresis-edge notices the observer also reports.
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 0)
    var client = Client(host)
    let object = client.create(pages: 8).first
    let wakes = host.sleepers.wakes

    // Thirty-two frames less seven allocated pages leaves twenty-five, still
    // above the twenty-four-page warning boundary. Every one of these calls
    // is sampled, and none may kick merely because memory was allocated.
    for page in 0..<7 {
      writeOneWord(&client, object: object, page: page)
      XCTAssertEqual(host.sleepers.wakes, wakes)
    }

    // The eighth page takes free memory from twenty-five to twenty-four, the
    // inclusive warning entry boundary. The call itself samples before its
    // memory serialization is released, so the pressure kick is part of the
    // same memory-mutation edge rather than a later test-only observation.
    writeOneWord(&client, object: object, page: 7)
    XCTAssertEqual(host.sleepers.wakes, wakes + 1)

    // A nonmutating call is still sampled but is not another crossing; kicks
    // are edge-triggered, not level-triggered on every Memory call.
    XCTAssertEqual(client.read(object, count: 1), [1])
    XCTAssertEqual(host.sleepers.wakes, wakes + 1)
    _ = pressure.freePages
  }

  func testWaitingFaultObservationKicksExactlyWhenBackingAllocationCrossesAPressureBoundary() {
    let host = Host()
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 0)
    var client = Client(host)
    let object = client.create(pages: 8).first
    XCTAssertEqual(client.map(object, pages: 8, at: base).status, 0)
    guard let map = client.process.pointee.initialMap else { return XCTFail("client has no address space") }
    let wakes = host.sleepers.wakes

    func writeFault(_ page: Int) -> PageFaultDisposition {
      host.memory.pointee.pageFaultWaitingForMemory(
        PageFault(
          address: base + UInt64(page) * Host.pageSize, access: .write,
          origin: .user, cause: .translation),
        in: map, translations: host.translations,
        pressure: pressure.pressurePointer, host: host.machine()
      ) { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      }
    }

    // Fault-backed allocation takes the same observation edge as synchronous
    // object writes. The first seven pages end above warning; the eighth
    // lands exactly on the inclusive boundary and produces exactly one kick.
    for page in 0..<7 {
      XCTAssertEqual(writeFault(page), .resume)
      XCTAssertEqual(host.sleepers.wakes, wakes)
    }
    XCTAssertEqual(writeFault(7), .resume)
    XCTAssertEqual(host.sleepers.wakes, wakes + 1)
    XCTAssertNotNil(host.translation(client.process, base + UInt64(7) * Host.pageSize))
  }

  /// A waiting fault that carries no explicit node uses the machine's
  /// current CPU as its first-touch evidence. This is what lets a trap entry
  /// pass only the machine it already knows while memory placement still
  /// follows the faulting processor's firmware node.
  func testWaitingFaultDerivesFirstTouchNodeFromTheMachineCPU() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    let pressure = Pressure(host)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap else { return XCTFail("client has no address space") }

    let disposition = host.memory.pointee.pageFaultWaitingForMemory(
      PageFault(address: base, access: .write, origin: .user, cause: .translation),
      in: map, translations: host.translations,
      pressure: pressure.pressurePointer, host: host.machine(cpu: 7)
    ) { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }

    XCTAssertEqual(disposition, .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the waiting fault did not publish the page")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  /// The directed waiting entry passes the same per-retry machine-CPU
  /// evidence into the production fault director rather than requiring the
  /// trap caller to precompute a memory node.
  func testDirectedWaitingFaultDerivesFirstTouchNodeFromTheMachineCPU() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    let pressure = Pressure(host)
    let fixture = DirectedFixture()
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap else { return XCTFail("client has no address space") }

    let disposition = host.memory.pointee.directedPageFaultWaitingForMemory(
      PageFault(address: base, access: .write, origin: .user, cause: .translation),
      in: map, translations: host.translations,
      director: fixture.director.pointee,
      pressure: pressure.pressurePointer, host: host.machine(cpu: 7)
    ) { device, pasid, base, size in
      host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
    }

    XCTAssertEqual(disposition, .resume)
    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the directed waiting fault did not publish the page")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  func testCompositionWriteObservationKicksExactlyWhenBackingAllocationCrossesAPressureBoundary() {
    let host = Host()
    let pressure = Pressure(host, warning: 24, critical: 8, relief: 0)
    guard
      let creation = KernelMemorySpace<HostLock>.createObject(
        UnsafePointer(host.memory), kind: .anonymous, pages: 8),
      let object = creation
    else { return XCTFail("composition object creation refused") }
    let wakes = host.sleepers.wakes

    func writeWord(_ page: Int) {
      var word = UInt64(page + 1)
      withUnsafeBytes(of: &word) { input in
        XCTAssertEqual(
          KernelMemorySpace<HostLock>.writeObject(
            UnsafePointer(host.memory), object: object,
            offset: page * Int(Host.pageSize), from: input, machine: host.machine()),
          true)
      }
    }

    // Loader-style composition writes are the same backing-allocation edge
    // as caller writes: seven pages remain above warning, the eighth lands on
    // it and produces exactly one pressure kick.
    for page in 0..<7 {
      writeWord(page)
      XCTAssertEqual(host.sleepers.wakes, wakes)
    }
    writeWord(7)
    XCTAssertEqual(host.sleepers.wakes, wakes + 1)

    // The composition lifecycle edges use the same explicit pressure object.
    // Truncating seven resident pages crosses the zero-relief warning boundary
    // upward exactly once; destroying the one remaining resident page does not
    // cross it again.
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.resizeObject(
        UnsafePointer(host.memory), object: object, size: Host.pageSize,
        pressure: pressure.pressurePointer),
      true)
    XCTAssertEqual(host.sleepers.wakes, wakes + 2)
    XCTAssertEqual(
      KernelMemorySpace<HostLock>.destroyObject(
        UnsafePointer(host.memory), object: object, pressure: pressure.pressurePointer), true)
    XCTAssertEqual(host.sleepers.wakes, wakes + 2)
    _ = pressure.freePages
  }

  // MARK: The footprint limit (section 13.10 rule 4)

  func testAProcessOverTheFootprintLimitIsTerminatedAndTheEventRecorded() {
    let host = Host()
    let pressure = Pressure(host)
    pressure.value.setFootprintLimit(1000)
    let within = pressure.value.admit(koid: 11, band: 2, bytes: 1000)!
    let over = pressure.value.admit(koid: 12, band: 5, bytes: 10)!
    let critical = pressure.value.admit(koid: 13, band: 6, bytes: 10)!
    XCTAssertEqual(pressure.step().overLimit, 0)
    XCTAssertTrue(host.pressureLog.terminated.isEmpty)

    XCTAssertTrue(pressure.value.setFootprint(over, to: 1001))
    XCTAssertTrue(pressure.value.setFootprint(critical, to: 5000))
    XCTAssertEqual(pressure.step().overLimit, 1)
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [12])
    XCTAssertEqual(host.pressureLog.terminated.first?.reason, .footprintLimit)
    guard let serial = pressure.value.oldestJetsamSerial(),
      let event = pressure.value.jetsamEvent(serial)
    else { return XCTFail("no jetsam event was recorded") }
    XCTAssertEqual(event.koid, 12)
    XCTAssertEqual(event.band, 5)
    XCTAssertEqual(event.bytes, 1001)
    XCTAssertEqual(event.reason, .footprintLimit)
    XCTAssertNil(pressure.value.jetsamEvent(serial + 1))

    // A process that was terminated is not terminated again, whatever its
    // footprint does while it is being taken down.
    XCTAssertTrue(pressure.value.setFootprint(over, to: 2000))
    XCTAssertTrue(pressure.value.setFootprint(within, to: 999))
    XCTAssertEqual(pressure.step().overLimit, 0)
    XCTAssertEqual(host.pressureLog.terminated.count, 1)
  }

  func testLoweringTheFootprintLimitFindsProcessesThatNeverChangeAgain() {
    let host = Host()
    let pressure = Pressure(host, events: 1)
    pressure.value.setFootprintLimit(1000)
    let small = pressure.value.admit(koid: 81, band: 0, bytes: 650)!
    _ = pressure.value.admit(koid: 82, band: 4, bytes: 900)!
    _ = pressure.value.admit(koid: 83, band: 5, bytes: 800)!
    _ = pressure.value.admit(koid: 84, band: 6, bytes: 5000)!
    pressure.settle()
    XCTAssertTrue(host.pressureLog.terminated.isEmpty)

    // Neither victim's footprint changes after policy lowers the limit. The
    // scan must still find them, and must look past band 0 without treating
    // its largest member as over-limit merely because a later band is.
    pressure.value.setFootprintLimit(700)
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [82])
    XCTAssertEqual(host.pressureLog.terminated.first?.reason, .footprintLimit)
    XCTAssertEqual(pressure.value.jetsamEvent(pressure.value.oldestJetsamSerial() ?? 0)?.bytes, 900)

    // The second over-limit process waits only for event-ledger room; the
    // scan does not spin or forget the policy generation while the ledger is
    // full. The under-limit band-0 process and the system-critical process
    // are never terminated.
    XCTAssertEqual(pressure.value.acknowledgeJetsam(through: .max), 1)
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [82, 83])
    XCTAssertEqual(host.pressureLog.terminated.last?.reason, .footprintLimit)
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.count, 2)
    XCTAssertEqual(pressure.value.stated(small)?.bytes, 650)
  }

  func testAProcessThatHadAlreadyEndedIsNotRecordedAsJetsam() {
    let host = Host()
    let pressure = Pressure(host)
    pressure.value.setFootprintLimit(100)
    host.pressureLog.terminate = { _ in false }
    _ = pressure.value.admit(koid: 21, band: 1, bytes: 500)!
    XCTAssertEqual(pressure.step().overLimit, 0)
    XCTAssertNil(pressure.value.oldestJetsamSerial())
  }

  func testATerminationWaitsForRoomInTheEventLedger() {
    let host = Host()
    let pressure = Pressure(host, events: 1)
    pressure.value.setFootprintLimit(100)
    _ = pressure.value.admit(koid: 31, band: 1, bytes: 500)!
    _ = pressure.value.admit(koid: 32, band: 1, bytes: 600)!
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.count, 1)
    // Nothing more happens however often the thread runs: the event the
    // rule requires could not be kept.
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.count, 1)
    guard let first = pressure.value.oldestJetsamSerial() else { return XCTFail("no event") }

    XCTAssertEqual(pressure.value.acknowledgeJetsam(through: first), 1)
    pressure.settle()
    XCTAssertEqual(Set(host.pressureLog.terminated.map(\.koid)), [31, 32])
    guard let second = pressure.value.oldestJetsamSerial() else { return XCTFail("no event") }
    XCTAssertGreaterThan(second, first)
    XCTAssertEqual(pressure.value.jetsamEvent(second)?.reason, .footprintLimit)
  }

  func testAProcessThatEndsWhileItsTerminationWaitsIsForgotten() {
    let host = Host()
    let pressure = Pressure(host, events: 1)
    pressure.value.setFootprintLimit(100)
    _ = pressure.value.admit(koid: 41, band: 1, bytes: 500)!
    pressure.settle()
    let waiting = pressure.value.admit(koid: 42, band: 1, bytes: 600)!
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [41])
    XCTAssertTrue(pressure.value.retire(waiting))
    pressure.settle()
    XCTAssertEqual(pressure.value.acknowledgeJetsam(through: .max), 1)
    pressure.settle()
    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [41])
  }

  // MARK: Processes

  func testARetiredProcessGivesItsRecordBackAndItsTokenNamesNothing() {
    let host = Host()
    let pressure = Pressure(host, processes: 2)
    let first = pressure.value.admit(koid: 51, band: 0, bytes: 1)!
    let second = pressure.value.admit(koid: 52, band: 0, bytes: 1)!
    XCTAssertNil(pressure.value.admit(koid: 53, band: 0, bytes: 1))
    XCTAssertEqual(pressure.value.processCount, 2)
    XCTAssertTrue(pressure.value.retire(first))
    XCTAssertFalse(pressure.value.retire(first))
    pressure.settle()
    guard let third = pressure.value.admit(koid: 53, band: 4, bytes: 7) else {
      return XCTFail("the retired record was not reused")
    }
    XCTAssertFalse(pressure.value.setFootprint(first, to: 9))
    XCTAssertFalse(pressure.value.setBand(first, to: 3))
    XCTAssertNil(pressure.value.stated(first))
    XCTAssertEqual(pressure.value.stated(third)?.koid, 53)
    XCTAssertEqual(pressure.value.stated(third)?.band, 4)
    XCTAssertEqual(pressure.value.stated(third)?.bytes, 7)
    XCTAssertEqual(pressure.value.stated(second)?.koid, 52)
    XCTAssertFalse(pressure.value.setBand(second, to: 7))
  }

  // MARK: Signalling (section 13.10 rule 2)

  func testALevelIsToldLowestBandFirstAndNeverToSystemCriticalProcesses() {
    let host = Host()
    // Free memory is under the warning boundary from the start.
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    _ = pressure.value.admit(koid: 61, band: 5, bytes: 1)!
    let moved = pressure.value.admit(koid: 62, band: 0, bytes: 1)!
    _ = pressure.value.admit(koid: 63, band: 6, bytes: 1)!
    _ = pressure.value.admit(koid: 64, band: 3, bytes: 1)!
    XCTAssertEqual(pressure.step().pressure.state, .warning)
    XCTAssertEqual(host.pressureLog.delivered.map(\.koid), [62, 64, 61])
    XCTAssertTrue(host.pressureLog.delivered.allSatisfy { $0.state == .warning })
    // The level did not change: nobody is told twice.
    XCTAssertTrue(pressure.value.setBand(moved, to: 4))
    pressure.settle()
    XCTAssertEqual(host.pressureLog.delivered.count, 3)
  }

  func testAPassThatCouldNotReachAProcessIsRepeatedInOrder() {
    let host = Host()
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    _ = pressure.value.admit(koid: 71, band: 1, bytes: 1)!
    _ = pressure.value.admit(koid: 72, band: 2, bytes: 1)!
    _ = pressure.value.admit(koid: 73, band: 3, bytes: 1)!
    host.pressureLog.refusing = [72]
    XCTAssertEqual(pressure.step().pressure.signal?.firstFailure, 72)
    // A later band is not told before the one that could not be.
    XCTAssertEqual(host.pressureLog.delivered.map(\.koid), [71])
    host.pressureLog.refusing = []
    XCTAssertEqual(pressure.step().pressure.signal?.completed, true)
    XCTAssertEqual(host.pressureLog.delivered.map(\.koid), [71, 71, 72, 73])
  }

  // MARK: Reclamation and jetsam (section 13.10 rules 3 and 5)

  func testJetsamTakesTheLowestBandOnceNothingIsLeftToReclaim() {
    let host = Host(objects: 8, pages: 16, pagesPerObject: 8)
    let pressure = Pressure(host, warning: 6, critical: 5, relief: 1)
    var background = Client(host)
    var foreground = Client(host, cpu: 1)
    let backgroundMap = background.process.pointee.initialMap!
    let foregroundMap = foreground.process.pointee.initialMap!
    let tokens = [
      backgroundMap: pressure.value.admit(koid: 81, band: 2, bytes: 0)!,
      foregroundMap: pressure.value.admit(koid: 82, band: 5, bytes: 0)!,
    ]
    var stated: [UInt64: UInt64] = [:]
    host.pressureLog.footprintChanged = { map, bytes in
      guard let token = tokens[map] else { return }
      stated[map] = bytes
      pressure.value.setFootprint(token, to: bytes)
    }
    var ended = false
    host.pressureLog.terminate = { koid in
      guard koid == 81, !ended else { return false }
      ended = true
      // What the task layer does to a process jetsam chose.
      background.exit()
      pressure.value.retire(tokens[backgroundMap]!)
      host.tick()
      return true
    }

    let kept = fill(host, &foreground, pages: 6, at: base, seed: 1)
    let doomed = fill(host, &background, pages: 6, at: base, seed: 2)
    // Only the mapping holds the object: the pages go with the process.
    background.close(doomed.object)
    host.memory.pointee.takeFootprintChanges { _, map, bytes in
      host.pressureLog.footprintChanged?(map, bytes)
    }
    XCTAssertLessThanOrEqual(pressure.freePages, 5)
    let victimBytes = stated[backgroundMap] ?? 0
    XCTAssertGreaterThan(victimBytes, 0)

    let steps = pressure.settle()
    XCTAssertEqual(steps.last?.rests, true, "the pressure thread never came to rest")
    // Reclamation ran before any process was terminated.
    let firstJetsam = steps.firstIndex {
      if case .terminated = $0.pressure.work { return true }
      return false
    }
    guard let firstJetsam else { return XCTFail("no process was terminated") }
    XCTAssertFalse(
      steps[..<firstJetsam].contains { $0.pressure.work == .nothingToFree },
      "jetsam ran although an earlier step had found free memory above the boundary")

    XCTAssertEqual(host.pressureLog.terminated.map(\.koid), [81])
    XCTAssertEqual(host.pressureLog.terminated.first?.reason, .memoryPressure)
    guard let serial = pressure.value.oldestJetsamSerial(),
      let event = pressure.value.jetsamEvent(serial)
    else { return XCTFail("no jetsam event was recorded") }
    XCTAssertEqual(event.koid, 81)
    XCTAssertEqual(event.band, 2)
    XCTAssertEqual(event.reason, .memoryPressure)
    XCTAssertGreaterThan(event.bytes, 0)
    XCTAssertGreaterThan(pressure.freePages, 5)
    // Both levels were told on the way, the lower band first.
    XCTAssertEqual(host.pressureLog.delivered.first?.koid, 81)
    XCTAssertTrue(host.pressureLog.delivered.contains { $0.koid == 82 && $0.state == .critical })

    // The process that was kept still has every word it wrote.
    for (page, words) in kept.words.enumerated() {
      XCTAssertEqual(
        foreground.read(kept.object, offset: UInt64(page) * Host.pageSize, count: 512), words)
    }
  }

  func testOnlySystemCriticalProcessesLeftIsReportedAsMisconfiguration() {
    let host = Host(objects: 8, pages: 16, pagesPerObject: 8)
    let pressure = Pressure(host, warning: 1 << 20, critical: 1 << 19, relief: 1)
    _ = pressure.value.admit(koid: 91, band: 6, bytes: 4096)!
    let steps = pressure.settle()
    XCTAssertEqual(steps.last?.pressure.work, .misconfigured)
    XCTAssertTrue(host.pressureLog.terminated.isEmpty)
  }

  // MARK: Compressed-memory aging and background compaction (section 13.6)

  private final class CompressedAccountingLog {
    var rows: [(segment: UInt64, bytes: UInt64, blocks: UInt64)] = []
  }

  /// Compress the one mapped page at `base` through the production pressure
  /// reclaim edge. Repeated steps are aging evidence, not a hidden scan.
  private func compressMappedPage(_ host: Host, _ client: Client) -> Bool {
    for _ in 0..<8 where host.translation(client.process, base) != nil {
      guard
        let step = host.memory.pointee.reclaimStep(
          device: .laptop, coldThreshold: .max, translations: host.translations,
          invalidateDevice: { device, pasid, base, size in
            host.machine().invalidateDeviceTranslations(
              device: device, pasid: pasid, base: base, size: size)
          }),
        step != .exhausted
      else { return false }
    }
    return host.translation(client.process, base) == nil
  }

  /// Compression and fault restoration both mutate compressed-pool ownership
  /// outside the maintenance pass. The provider accounting edge must publish
  /// the segment's maintained absolute totals at both edges, or a pool
  /// directory would remain correct only for reclaim-time compression.
  func testCompressedPoolAccountingFollowsCompressionAndFaultRestoration() {
    let log = CompressedAccountingLog()
    let host = Host(
      compressedPoolAccounting: { segment, bytes, blocks in
        log.rows.append((segment: segment, bytes: bytes, blocks: blocks))
      })
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, [0x5150]), 0)
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    XCTAssertEqual(host.fault(client.process, base), .resume)

    XCTAssertTrue(compressMappedPage(host, client))
    guard let compressed = log.rows.last else {
      return XCTFail("compression published no pool accounting")
    }
    XCTAssertEqual(compressed.segment, 41)
    XCTAssertEqual(compressed.blocks, 1)
    XCTAssertGreaterThan(compressed.bytes, 0)

    XCTAssertEqual(host.fault(client.process, base), .resume)
    guard let restored = log.rows.last else {
      return XCTFail("fault restoration published no pool accounting")
    }
    XCTAssertEqual(restored.segment, 41)
    XCTAssertEqual(restored.blocks, 0)
    XCTAssertEqual(restored.bytes, 0)
    XCTAssertEqual(client.read(object, count: 1), [0x5150])
  }

  /// Owner-aware background recompression is also a compressed-pool mutation:
  /// zstd output replaces the block's byte extent while preserving its logical
  /// identity. The kernel maintenance edge must republish absolute accounting
  /// even though the batch executor runs below the composition wrapper.
  func testBackgroundRecompressionPublishesCompressedPoolAccounting() {
    let records = UnsafeMutableBufferPointer<SegmentRecord>.allocate(capacity: 1)
    records.initialize(repeating: SegmentRecord())
    var directory = CompressedPoolDirectory(records: records)
    guard let directorySegment = directory.register(capacity: 4096) else {
      return XCTFail("directory registration refused")
    }
    let directoryPointer = UnsafeMutablePointer<CompressedPoolDirectory>.allocate(capacity: 1)
    directoryPointer.initialize(to: consume directory)
    defer {
      directoryPointer.deinitialize(count: 1)
      directoryPointer.deallocate()
      records.deinitialize()
      records.deallocate()
    }
    let log = CompressedAccountingLog()
    let directoryMirror = compressedPoolDirectoryAccounting(
      directory: directoryPointer, directorySegment: directorySegment, segmentIdentity: 41)
    let host = Host(
      compressedPoolAccounting: { segment, bytes, blocks in
        log.rows.append((segment: segment, bytes: bytes, blocks: blocks))
        directoryMirror(segment, bytes, blocks)
      })
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, [0x5150]), 0)

    XCTAssertEqual(pressure.step().pressure.work, .reclaimed(.compress))
    let compressedBytes = directoryPointer.pointee.record(directorySegment)?.liveBytes
    XCTAssertEqual(directoryPointer.pointee.record(directorySegment)?.pageCount, 1)
    XCTAssertGreaterThan(compressedBytes ?? 0, 0)
    let publicationsAfterCompression = log.rows.count

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .recompressed)
    XCTAssertGreaterThan(log.rows.count, publicationsAfterCompression)
    guard let providers = unsafe host.composition.pointee.backingProviders else {
      return XCTFail("backing providers missing")
    }
    let liveBytes = unsafe providers.compressedPool.pointee.usedBytes
    let published = directoryPointer.pointee.record(directorySegment)
    XCTAssertEqual(published?.pageCount, 1)
    XCTAssertEqual(published?.liveBytes, UInt32(liveBytes))
    XCTAssertEqual(directoryPointer.pointee.totalPages, 1)
    XCTAssertEqual(directoryPointer.pointee.totalLiveBytes, UInt64(liveBytes))
    XCTAssertEqual(client.read(object, offset: 0, count: 1), [0x5150])
  }

  func testPressurePassAgingClockOpensTheFirstEpochAndUsesTheRelaxedCadence() {
    let host = Host()
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 4)!
    let pressure = Pressure(host, agingWatermarks: watermarks)

    XCTAssertTrue(pressure.step().aged)
    for _ in 0..<3 {
      XCTAssertFalse(pressure.step().aged)
    }
    XCTAssertTrue(pressure.step().aged)
  }

  func testTheFirstAutomaticAgingEpochCoolsAReclaimCandidateBeforeCompression() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let watermarks = ReclaimWatermarks(critical: 1, warning: 2, target: 4)!
    // 128 admits age 127 but not the initial hot age 255. If aging ran only
    // after reclamation this page would still be hot to the compression rung;
    // the measured pass must cool it before the availability snapshot.
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: 128, recompressionColdness: 0, swapColdness: 0,
      agingWatermarks: watermarks)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, [0x5150]), 0)

    let step = pressure.step()
    XCTAssertTrue(step.aged)
    XCTAssertEqual(step.pressure.work, .reclaimed(.compress))
  }

  func testPressurePassAgingClockAcceleratesAtCriticalWithoutNoticeStarvation() {
    let host = Host()
    // The aging watermarks are deliberately independent of the byte pressure
    // thresholds in this fixture: every pass is critical to the clock, while
    // reclamation policy stays in its ordinary test configuration.
    let watermarks = ReclaimWatermarks(critical: 1 << 20, warning: 1 << 21, target: 1 << 22)!
    let pressure = Pressure(host, agingWatermarks: watermarks)

    XCTAssertTrue(pressure.step().aged)
    XCTAssertTrue(pressure.step().aged)

    pressure.value.kickAgingEpoch()
    let automatic = pressure.step()
    XCTAssertTrue(automatic.aged)
    XCTAssertFalse(automatic.maintenancePending)
    XCTAssertTrue(pressure.step().aged)
  }

  func testCompatibilityPressureCompositionKeepsTheManualAgingClock() {
    let host = Host()
    let pressure = Pressure(host)

    XCTAssertFalse(pressure.step().aged)
    pressure.value.kickAgingEpoch()
    XCTAssertTrue(pressure.step().aged)
  }

  func testAnAgingEpochRecompressesAColdReclaimPathBlock() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, [0x5150]), 0)

    XCTAssertEqual(pressure.step().pressure.work, .reclaimed(.compress))
    let ordinary = pressure.step()
    XCTAssertFalse(ordinary.aged)
    XCTAssertNil(ordinary.compaction)

    pressure.value.kickAgingEpoch()
    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .recompressed)
    XCTAssertTrue(maintenance.maintenancePending)
    XCTAssertFalse(maintenance.rests)
    let drained = pressure.step()
    XCTAssertTrue(drained.aged)
    XCTAssertFalse(drained.maintenancePending)
    XCTAssertEqual(client.read(object, offset: 0, count: 1), [0x5150])
  }

  func testBackgroundRecompressionWaitsForTheColdestAgeClass() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(
      host, warning: 1 << 20, critical: 0, relief: 1,
      compressionColdness: .max, recompressionColdness: 3, swapColdness: 3)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.write(object, offset: 0, [0x7150]), 0)
    XCTAssertEqual(pressure.step().pressure.work, .reclaimed(.compress))

    // The block begins hot at age 255. Five epochs cool it through 127, 63,
    // 31, 15 and 7: compression-cold, but not the coldest class (3 or less),
    // so maintenance must not churn it into zstd yet.
    for _ in 0..<5 {
      pressure.value.kickAgingEpoch()
      let step = pressure.step()
      XCTAssertTrue(step.aged)
      XCTAssertEqual(step.compaction, .noCandidate)
      XCTAssertEqual(step.compactionReport?.attempted, 0)
    }

    pressure.value.kickAgingEpoch()
    let coldest = pressure.step()
    XCTAssertTrue(coldest.aged)
    XCTAssertEqual(coldest.compaction, .recompressed)
    XCTAssertEqual(coldest.compactionReport?.recompressed, 1)
    XCTAssertEqual(client.read(object, offset: 0, count: 1), [0x7150])
  }

  func testAnAgingEpochCompactsABoundedBatchOfColdBlocks() {
    let host = Host(
      objects: 2, pages: 40, pagesPerObject: 40, compressedSlots: 64)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    var client = Client(host)
    // Thirty-three cold owners cross the fixed 32-block recompression quantum:
    // the aging step must not hold the memory lock through the whole backlog,
    // and the next pressure step must continue it without another aging epoch.
    let object = client.create(pages: 33).first
    for page in 0..<33 {
      XCTAssertEqual(
        client.write(object, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    for _ in 0..<33 {
      XCTAssertEqual(pressure.step().pressure.work, .reclaimed(.compress))
    }

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .recompressed)
    XCTAssertEqual(maintenance.compactionReport?.attempted, 32)
    XCTAssertEqual(maintenance.compactionReport?.recompressed, 32)
    XCTAssertEqual(maintenance.compactionReport?.failed, 0)
    XCTAssertEqual(maintenance.compactionReport?.exhaustedCandidates, false)
    XCTAssertTrue(maintenance.compactionWorkRemains)
    XCTAssertFalse(maintenance.rests)

    let continuation = pressure.step()
    XCTAssertFalse(continuation.aged)
    XCTAssertEqual(continuation.compaction, .recompressed)
    XCTAssertEqual(continuation.compactionReport?.attempted, 1)
    XCTAssertEqual(continuation.compactionReport?.recompressed, 1)
    XCTAssertEqual(continuation.compactionReport?.failed, 0)
    XCTAssertEqual(continuation.compactionReport?.exhaustedCandidates, true)
    XCTAssertFalse(continuation.compactionWorkRemains)

    // Every compressed owner was converted before the next aging epoch, so
    // that epoch finds maintenance idle rather than continuing the former
    // one-block-at-a-time backlog.
    pressure.value.kickAgingEpoch()
    let next = pressure.step()
    XCTAssertTrue(next.aged)
    XCTAssertEqual(next.compaction, .noCandidate)
    XCTAssertEqual(next.compactionReport?.attempted, 0)
    for page in 0..<33 {
      XCTAssertEqual(
        client.read(object, offset: UInt64(page) * Host.pageSize, count: 1), [UInt64(page) + 1])
    }
  }

  /// Seed `occupants` tiny compressed blocks in `shard` of one compressed
  /// pool segment. The blocks have no object owner: they exercise pool
  /// movement itself, while owner-aware recompression correctly finds no
  /// candidate.
  private func seedShardVictim(
    _ host: Host, segmentIdentity: UInt64, shard: Int, occupants: Int
  ) -> [CompressedPage] {
    guard let providers = unsafe host.composition.pointee.backingProviders else {
      XCTFail("backing providers")
      return []
    }
    let segment: UnsafeMutablePointer<CompressedSegment>
    if unsafe providers.compressedPool.pointee.identity == segmentIdentity {
      segment = providers.compressedPool
    } else if let exact = providers.compressedPools?.pool(forIdentity: segmentIdentity) {
      segment = exact
    } else {
      XCTFail("compressed pool segment")
      return []
    }
    let sparse = PressureTestBytes(data: Array(repeating: 0, count: Int(Host.pageSize)), size: Host.pageSize)
    // Evacuation deliberately targets occupied shards: moving into an empty
    // shard would only exchange which shard is empty and reclaim nothing.
    // Keep shard 0 occupied above the low-utilization victim threshold while
    // gathering smaller victim blocks in the requested shard.
    var sentinelData = Array(repeating: UInt8(0), count: Int(Host.pageSize))
    var randomState: UInt64 = 0x9e37_79b9_7f4a_7c15 ^ segmentIdentity
    for index in 0..<min(2600, sentinelData.count) {
      randomState ^= randomState << 13
      randomState ^= randomState >> 7
      randomState ^= randomState << 17
      sentinelData[index] = UInt8(truncatingIfNeeded: randomState)
    }
    let sentinelBytes = PressureTestBytes(data: sentinelData, size: Host.pageSize)
    var references: [CompressedPage] = []
    guard let sentinel = unsafe segment.pointee.store(
      sentinelBytes, tagged: false, table: &providers.matchTable.pointee)
    else {
      XCTFail("sparse sentinel")
      return []
    }
    if unsafe segment.pointee.storageShard(of: sentinel) != 0 {
      XCTAssertTrue(unsafe segment.pointee.moveCompressedBlock(sentinel, toShard: 0))
    }
    for _ in 0..<occupants {
      guard let reference = unsafe segment.pointee.store(
        sparse, tagged: false, table: &providers.matchTable.pointee)
      else {
        XCTFail("sparse occupant")
        return []
      }
      references.append(reference)
    }
    for reference in references {
      if unsafe segment.pointee.storageShard(of: reference) != shard {
        XCTAssertTrue(unsafe segment.pointee.moveCompressedBlock(reference, toShard: shard))
      }
    }
    XCTAssertTrue(references.allSatisfy {
      unsafe segment.pointee.storageShard(of: $0) == shard
    })
    XCTAssertEqual(unsafe segment.pointee.shardOccupancyCount(shard), occupants)
    return references
  }

  private func seedSecondShardVictim(_ host: Host, occupants: Int) -> [CompressedPage] {
    seedShardVictim(host, segmentIdentity: 41, shard: 1, occupants: occupants)
  }

  func testAnAgingEpochEvacuatesALowUtilizationCompressedShard() {
    let host = Host(
      objects: 2, pages: 8, pagesPerObject: 8,
      compressedSlots: 4 * 64, compressedShards: 4)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    let references = seedSecondShardVictim(host, occupants: 1)
    XCTAssertEqual(references.count, 1)
    guard let reference = references.first,
      let providers = unsafe host.composition.pointee.backingProviders
    else { return }

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .noCandidate)
    XCTAssertEqual(maintenance.evacuationVictim, 1)
    XCTAssertEqual(maintenance.evacuation?.attempted, 1)
    XCTAssertEqual(maintenance.evacuation?.moved, 1)
    XCTAssertEqual(maintenance.evacuation?.failed, 0)
    XCTAssertEqual(maintenance.evacuation?.exhaustedVictim, true)
    XCTAssertFalse(maintenance.evacuationWorkRemains)
    XCTAssertEqual(unsafe providers.compressedPool.pointee.shardUsedBytes(1), 0)
    XCTAssertNotEqual(unsafe providers.compressedPool.pointee.storageShard(of: reference), 1)

    var output = PressureTestBytes(
      data: Array(repeating: 0, count: Int(Host.pageSize)), size: Host.pageSize)
    XCTAssertTrue(
      unsafe providers.compressedPool.pointee.restore(reference, into: &output, tagged: false))
    XCTAssertTrue(output.data.allSatisfy { $0 == 0 })
  }

  func testCompressedShardEvacuationContinuesAfterItsBoundedQuantum() {
    let host = Host(
      objects: 2, pages: 8, pagesPerObject: 8,
      compressedSlots: 4 * 64, compressedShards: 4)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    let references = seedSecondShardVictim(host, occupants: 33)
    XCTAssertEqual(references.count, 33)
    guard let providers = unsafe host.composition.pointee.backingProviders else { return }

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.evacuationVictim, 1)
    XCTAssertEqual(maintenance.evacuation?.attempted, 32)
    XCTAssertEqual(maintenance.evacuation?.moved, 32)
    XCTAssertEqual(maintenance.evacuation?.failed, 0)
    XCTAssertEqual(maintenance.evacuation?.exhaustedVictim, false)
    XCTAssertTrue(maintenance.evacuationWorkRemains)
    XCTAssertFalse(maintenance.rests)

    let continuation = pressure.step()
    XCTAssertFalse(continuation.aged)
    XCTAssertNil(continuation.compaction)
    XCTAssertEqual(continuation.evacuationVictim, 1)
    XCTAssertEqual(continuation.evacuation?.attempted, 1)
    XCTAssertEqual(continuation.evacuation?.moved, 1)
    XCTAssertEqual(continuation.evacuation?.failed, 0)
    XCTAssertEqual(continuation.evacuation?.exhaustedVictim, true)
    XCTAssertFalse(continuation.evacuationWorkRemains)
    XCTAssertEqual(unsafe providers.compressedPool.pointee.shardUsedBytes(1), 0)
    for reference in references {
      XCTAssertNotEqual(unsafe providers.compressedPool.pointee.storageShard(of: reference), 1)
      var output = PressureTestBytes(
        data: Array(repeating: 0xa5, count: Int(Host.pageSize)), size: Host.pageSize)
      XCTAssertTrue(
        unsafe providers.compressedPool.pointee.restore(reference, into: &output, tagged: false))
      XCTAssertTrue(output.data.allSatisfy { $0 == 0 })
    }
  }

  func testAnAgingEpochEvacuatesTheLeastUtilizedShardAcrossCompressedPoolSegments() {
    let host = Host(
      objects: 2, pages: 8, pagesPerObject: 8,
      compressedSlots: 4 * 64, compressedShards: 4, compressedPoolSegments: 2)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    let primaryReferences = seedShardVictim(host, segmentIdentity: 41, shard: 1, occupants: 64)
    let secondaryReferences = seedShardVictim(host, segmentIdentity: 42, shard: 1, occupants: 33)
    XCTAssertEqual(primaryReferences.count, 64)
    XCTAssertEqual(secondaryReferences.count, 33)
    guard let providers = unsafe host.composition.pointee.backingProviders,
      let secondary = providers.compressedPools?.pool(forIdentity: 42)
    else { return XCTFail("compressed pool population") }

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .noCandidate)
    XCTAssertEqual(maintenance.evacuationVictim, 1)
    XCTAssertEqual(maintenance.evacuationSegmentIdentity, 42)
    XCTAssertEqual(maintenance.evacuation?.attempted, 32)
    XCTAssertEqual(maintenance.evacuation?.moved, 32)
    XCTAssertEqual(maintenance.evacuation?.failed, 0)
    XCTAssertEqual(maintenance.evacuation?.exhaustedVictim, false)
    XCTAssertTrue(maintenance.evacuationWorkRemains)
    XCTAssertEqual(unsafe providers.compressedPool.pointee.shardOccupancyCount(1), 64)

    let continuation = pressure.step()
    XCTAssertFalse(continuation.aged)
    XCTAssertNil(continuation.compaction)
    XCTAssertEqual(continuation.evacuationVictim, 1)
    XCTAssertEqual(continuation.evacuationSegmentIdentity, 42)
    XCTAssertEqual(continuation.evacuation?.attempted, 1)
    XCTAssertEqual(continuation.evacuation?.moved, 1)
    XCTAssertEqual(continuation.evacuation?.failed, 0)
    XCTAssertEqual(continuation.evacuation?.exhaustedVictim, true)
    XCTAssertFalse(continuation.evacuationWorkRemains)
    XCTAssertEqual(unsafe secondary.pointee.shardUsedBytes(1), 0)
    // The equally named primary victim was not substituted for the continued
    // secondary victim: all of its occupants remain in primary shard 1.
    XCTAssertEqual(unsafe providers.compressedPool.pointee.shardOccupancyCount(1), 64)
    for reference in secondaryReferences {
      XCTAssertNotEqual(unsafe secondary.pointee.storageShard(of: reference), 1)
      var output = PressureTestBytes(
        data: Array(repeating: 0xa5, count: Int(Host.pageSize)), size: Host.pageSize)
      XCTAssertTrue(
        unsafe secondary.pointee.restore(reference, into: &output, tagged: false))
      XCTAssertTrue(output.data.allSatisfy { $0 == 0 })
    }
  }

  func testASingleShardCompressedPoolHasNoEvacuationTarget() {
    let host = Host(objects: 2, pages: 8, pagesPerObject: 8, compressedSlots: 64)
    let pressure = Pressure(host, warning: 1 << 20, critical: 0, relief: 1)
    guard let providers = unsafe host.composition.pointee.backingProviders else { return }
    let sparse = PressureTestBytes(data: Array(repeating: 0, count: Int(Host.pageSize)), size: Host.pageSize)
    XCTAssertNotNil(
      unsafe providers.compressedPool.pointee.store(
        sparse, tagged: false, table: &providers.matchTable.pointee))

    pressure.value.kickAgingEpoch()
    let maintenance = pressure.step()
    XCTAssertTrue(maintenance.aged)
    XCTAssertEqual(maintenance.compaction, .noCandidate)
    XCTAssertNil(maintenance.evacuation)
    XCTAssertNil(maintenance.evacuationVictim)
    XCTAssertFalse(maintenance.evacuationWorkRemains)
  }

  // MARK: Waiting allocations (section 14.5)

  /// Run `attempt` as a Sleepable allocation on another thread while this
  /// one is the pressure thread.
  private func allocateWaiting(
    _ pressure: Pressure, stepping: Bool = true, onceAsleep: Bool = false,
    attempt: @escaping @Sendable () -> Int?
  ) -> (value: Int?, finished: Bool) {
    let done = DispatchSemaphore(value: 0)
    let result = Result()
    let host = pressure.host
    Thread.detachNewThread {
      var wait = KernelReclamationWait(
        pressure: UnsafePointer(pressure.pointer), host: host.machine(cpu: 2))
      result.value = allocate(in: .sleepable, machine: &wait) { _ in attempt() }
      done.signal()
    }
    let sleeps = host.sleepers.waits
    for _ in 0..<2000 {
      // `onceAsleep`: the pressure thread does nothing before the
      // allocation has failed once and gone to sleep.
      if stepping, !onceAsleep || host.sleepers.waits > sleeps { _ = pressure.step() }
      if done.wait(timeout: .now() + .milliseconds(2)) == .success { return (result.value, true) }
    }
    return (nil, false)
  }

  func testASleepableAllocationWaitsUntilReclamationFreesMemory() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host)
    var client = Client(host)
    // Pages of one word each compress: reclamation can free them.
    let object = client.create(pages: 8).first
    for page in 0..<8 {
      XCTAssertEqual(client.write(object, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    XCTAssertEqual(pressure.freePages, 0)
    let attempts = Counter()
    let outcome = allocateWaiting(pressure, onceAsleep: true) {
      attempts.add()
      let free = pressure.freePages
      return free > 0 ? free : nil
    }
    XCTAssertTrue(outcome.finished, "the allocation never stopped waiting")
    XCTAssertNotNil(outcome.value)
    XCTAssertGreaterThan(attempts.count, 1)
    for page in 0..<8 {
      XCTAssertEqual(
        client.read(object, offset: UInt64(page) * Host.pageSize, count: 1), [UInt64(page) + 1])
    }
  }

  func testASleepableAllocationFailsWhenNothingCanBeFreed() {
    let host = Host()
    let pressure = Pressure(host)
    let outcome = allocateWaiting(pressure) { nil }
    XCTAssertTrue(outcome.finished, "the allocation never stopped waiting")
    XCTAssertNil(outcome.value)
  }

  func testAnAllocationInAnyContextNeverWaits() {
    let host = Host()
    let pressure = Pressure(host)
    var wait = KernelReclamationWait(pressure: UnsafePointer(pressure.pointer), host: host.machine())
    var attempts = 0
    let value: Int? = allocate(in: .anyContext, machine: &wait) { _ in
      attempts += 1
      return nil
    }
    XCTAssertNil(value)
    XCTAssertEqual(attempts, 1)
    XCTAssertEqual(host.sleepers.waits, 0)
  }

  func testAThreadBeingTerminatedStopsWaiting() {
    let host = Host()
    let pressure = Pressure(host)
    host.pressureLog.interrupted = true
    // Nothing runs the pressure thread: only the interruption ends the wait.
    let outcome = allocateWaiting(pressure, stepping: false) { nil }
    XCTAssertTrue(outcome.finished, "the allocation never stopped waiting")
    XCTAssertNil(outcome.value)
  }

  /// Fixed production-director storage whose lifetime can cross the detached
  /// faulting thread used by these pressure tests. The director itself is
  /// noncopyable, so the fixture pins it and every index record by address;
  /// all access remains serialized by the memory owner under test.
  private final class DirectedFixture: @unchecked Sendable {
    let director: UnsafeMutablePointer<VirtFaultDirector>
    private let shareRecords: UnsafeMutablePointer<VirtShareRecord>
    private let shareState: UnsafeMutablePointer<VirtShareIndexState>
    private let handoffRecords: UnsafeMutablePointer<VirtHandoffRecord>
    private let handoffState: UnsafeMutablePointer<VirtHandoffIndexState>
    private let transactionRecords: UnsafeMutablePointer<VirtFaultTransactionRecord>
    private let transactionState: UnsafeMutablePointer<VirtFaultTransactionIndexState>
    private let shareCount: Int
    private let handoffCount: Int
    private let transactionCount: Int

    init(shares: Int = 16, handoffs: Int = 16, transactions: Int = 4) {
      shareCount = shares
      handoffCount = handoffs
      transactionCount = transactions
      shareRecords = .allocate(capacity: shares)
      shareRecords.initialize(repeating: VirtShareRecord(), count: shares)
      shareState = .allocate(capacity: 1)
      shareState.initialize(to: VirtShareIndexState())
      handoffRecords = .allocate(capacity: handoffs)
      handoffRecords.initialize(repeating: VirtHandoffRecord(), count: handoffs)
      handoffState = .allocate(capacity: 1)
      handoffState.initialize(to: VirtHandoffIndexState())
      transactionRecords = .allocate(capacity: transactions)
      transactionRecords.initialize(repeating: VirtFaultTransactionRecord(), count: transactions)
      transactionState = .allocate(capacity: 1)
      transactionState.initialize(to: VirtFaultTransactionIndexState())
      director = .allocate(capacity: 1)
      director.initialize(
        to: VirtFaultDirector(
          transactions: UnsafeMutableBufferPointer(
            start: transactionRecords, count: transactions),
          transactionState: transactionState,
          shares: VirtShareIndex(
            records: UnsafeMutableBufferPointer(start: shareRecords, count: shares),
            state: shareState),
          handoffs: VirtHandoffLedger(
            records: UnsafeMutableBufferPointer(start: handoffRecords, count: handoffs),
            state: handoffState)))
    }

    deinit {
      director.deinitialize(count: 1)
      director.deallocate()
      transactionState.deallocate()
      transactionRecords.deallocate()
      handoffState.deallocate()
      handoffRecords.deallocate()
      shareState.deallocate()
      shareRecords.deallocate()
    }
  }

  /// Run a directed fault that needs a frame on another thread while this one
  /// is the pressure thread.
  private func directedFaultWaiting(
    _ pressure: Pressure, process: UnsafeMutablePointer<ProcessCallState>, address: UInt64,
    director: UnsafePointer<VirtFaultDirector>
  ) -> (disposition: PageFaultDisposition?, finished: Bool, waits: Int) {
    let done = DispatchSemaphore(value: 0)
    let result = FaultResult()
    let host = pressure.host
    let initialWaits = host.sleepers.waits
    let map = process.pointee.initialMap ?? 0
    Thread.detachNewThread {
      result.value = host.memory.pointee.directedPageFaultWaitingForMemory(
        PageFault(address: address, access: .write, origin: .user, cause: .translation),
        in: map, translations: host.translations,
        director: director.pointee,
        pressure: UnsafePointer(pressure.pointer), host: host.machine(cpu: 2)
      ) { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      }
      done.signal()
    }
    for _ in 0..<2000 {
      if host.sleepers.waits > initialWaits { _ = pressure.step() }
      if done.wait(timeout: .now() + .milliseconds(2)) == .success {
        return (result.value, true, host.sleepers.waits - initialWaits)
      }
    }
    return (nil, false, host.sleepers.waits - initialWaits)
  }

  /// Run a directed device request that needs a frame on another thread while
  /// this one is the pressure thread. The publication counter observes whether
  /// the device operation was invoked before backing memory existed.
  private func directedDeviceFaultWaiting(
    _ pressure: Pressure, request: DevicePageRequest,
    director: UnsafePointer<VirtFaultDirector>
  ) -> (resolution: ObjectFaultResolution?, answered: Bool, finished: Bool, waits: Int, publications: Int) {
    let done = DispatchSemaphore(value: 0)
    let result = DeviceFaultResult()
    let publications = Counter()
    let host = pressure.host
    let initialWaits = host.sleepers.waits
    Thread.detachNewThread {
      result.value = host.memory.pointee.directedDeviceFaultWaitingForMemory(
        request, translations: host.translations,
        director: director.pointee,
        publishDevice: { publication, publishSharedTable in
          publications.add()
          guard publishSharedTable() else { return nil }
          return DirectedDevicePublicationProof(
            consumer: publication.consumer, pageBase: publication.pageBase,
            permission: publication.permission)
        },
        pressure: UnsafePointer(pressure.pointer), host: host.machine(cpu: 2)
      ) { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      }
      result.answered = true
      done.signal()
    }
    for _ in 0..<2000 {
      if host.sleepers.waits > initialWaits { _ = pressure.step() }
      if done.wait(timeout: .now() + .milliseconds(2)) == .success {
        return (
          result.value, result.answered, true, host.sleepers.waits - initialWaits,
          publications.count
        )
      }
    }
    return (nil, false, false, host.sleepers.waits - initialWaits, publications.count)
  }

  /// Run a fault that needs a frame on another thread while this one is the
  /// pressure thread.
  private func faultWaiting(
    _ pressure: Pressure, process: UnsafeMutablePointer<ProcessCallState>, address: UInt64
  ) -> (disposition: PageFaultDisposition?, finished: Bool, waits: Int) {
    let done = DispatchSemaphore(value: 0)
    let result = FaultResult()
    let host = pressure.host
    let initialWaits = host.sleepers.waits
    let map = process.pointee.initialMap ?? 0
    Thread.detachNewThread {
      result.value = host.memory.pointee.pageFaultWaitingForMemory(
        PageFault(address: address, access: .write, origin: .user, cause: .translation),
        in: map, translations: host.translations,
        pressure: UnsafePointer(pressure.pointer), host: host.machine(cpu: 2)
      ) { device, pasid, base, size in
        host.machine().invalidateDeviceTranslations(device: device, pasid: pasid, base: base, size: size)
      }
      done.signal()
    }
    for _ in 0..<2000 {
      if host.sleepers.waits > initialWaits { _ = pressure.step() }
      if done.wait(timeout: .now() + .milliseconds(2)) == .success {
        return (result.value, true, host.sleepers.waits - initialWaits)
      }
    }
    return (nil, false, host.sleepers.waits - initialWaits)
  }

  func testAPageFaultThatNeedsAFrameWaitsForReclamationAndRetries() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host)
    var owner = Client(host)
    var client = Client(host, cpu: 1)

    // Every frame belongs to the owner's compressible pages.
    let full = owner.create(pages: 8).first
    for page in 0..<8 {
      XCTAssertEqual(owner.write(full, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    XCTAssertEqual(pressure.freePages, 0)

    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let outcome = faultWaiting(pressure, process: client.process, address: base)
    XCTAssertTrue(outcome.finished, "the faulting thread never stopped waiting")
    XCTAssertEqual(outcome.disposition, .resume)
    XCTAssertGreaterThan(outcome.waits, 0)
    XCTAssertNotNil(host.translation(client.process, base))

    // Reclamation compressed the owner's pages rather than destroying them.
    XCTAssertEqual(owner.read(full, offset: 0, count: 1), [1])
  }

  func testADirectedPageFaultThatNeedsAFrameWaitsForReclamationAndRetries() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host)
    var owner = Client(host)
    var client = Client(host, cpu: 1)
    let fixture = DirectedFixture()

    let full = owner.create(pages: 8).first
    for page in 0..<8 {
      XCTAssertEqual(owner.write(full, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    XCTAssertEqual(pressure.freePages, 0)

    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    let outcome = directedFaultWaiting(
      pressure, process: client.process, address: base,
      director: UnsafePointer(fixture.director))
    XCTAssertTrue(outcome.finished, "the directed faulting thread never stopped waiting")
    XCTAssertEqual(outcome.disposition, .resume)
    XCTAssertGreaterThan(outcome.waits, 0)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(owner.read(full, offset: 0, count: 1), [1])
  }

  func testADirectedDeviceFaultThatNeedsAFrameWaitsBeforeItsSinglePublication() {
    let host = Host(objects: 8, pages: 8, pagesPerObject: 8)
    let pressure = Pressure(host)
    var owner = Client(host)
    var client = Client(host, cpu: 1)
    let fixture = DirectedFixture()

    let full = owner.create(pages: 8).first
    for page in 0..<8 {
      XCTAssertEqual(owner.write(full, offset: UInt64(page) * Host.pageSize, [UInt64(page) + 1]), 0)
    }
    XCTAssertEqual(pressure.freePages, 0)

    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)
    guard let map = client.process.pointee.initialMap,
      host.memory.pointee.bindDeviceMemory(device: 9, pasid: 4, ofAddressSpace: map) != nil,
      let epoch = host.memory.pointee.devicePageTableEpoch(device: 9, pasid: 4, process: map)
    else { return XCTFail("bind") }
    let outcome = directedDeviceFaultWaiting(
      pressure,
      request: DevicePageRequest(
        kind: .pageRequestInterface, device: 9, pasid: 4, process: map,
        address: base, write: true, execute: false, pageTableEpoch: epoch),
      director: UnsafePointer(fixture.director))

    XCTAssertTrue(outcome.finished, "the directed device fault never stopped waiting")
    XCTAssertTrue(outcome.answered)
    XCTAssertEqual(outcome.resolution?.permission, .mapWritable)
    XCTAssertGreaterThan(outcome.waits, 0)
    XCTAssertEqual(outcome.publications, 1)
    XCTAssertNotNil(host.translation(client.process, base))
    XCTAssertEqual(owner.read(full, offset: 0, count: 1), [1])
  }

  // MARK: Scale

  /// Nanoseconds for each footprint change stated and applied, among
  /// `processes` admitted processes.
  private func measureChange(processes: Int) -> Double {
    let host = Host()
    let pressure = Pressure(host, processes: processes)
    var generator = SplitMix(state: 0x51CA_1E)
    let tokens = (0..<processes).map {
      pressure.value.admit(
        koid: UInt64($0) + 1, band: UInt8($0 % 6), bytes: generator.next() >> 16)!
    }
    pressure.settle()
    let changes = 512
    var best = UInt64.max
    for _ in 0..<7 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<changes {
        let token = tokens[Int(generator.next() % UInt64(processes))]
        pressure.value.setFootprint(token, to: generator.next() >> 16)
      }
      let step = pressure.step()
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      XCTAssertLessThanOrEqual(step.settled, changes)
    }
    print("pressure: \(processes) processes, \(Double(best) / Double(changes)) ns a change")
    return Double(best) / Double(changes)
  }

  func testAFootprintChangeCostsTheSameHoweverManyProcessesThereAre() {
    let few = measureChange(processes: 1024)
    let many = measureChange(processes: 131_072)
    // A step applies the records that changed and looks at no others; the
    // victim index is a tree, so 128 times the processes is seven more
    // levels, never 128 times the work.
    XCTAssertLessThan(many, few * 6 + 2000)
  }

  /// Nanoseconds for one step that has nothing to apply, among `processes`.
  private func measureIdleStep(processes: Int) -> Double {
    let host = Host()
    let pressure = Pressure(host, processes: processes)
    for index in 0..<processes {
      _ = pressure.value.admit(koid: UInt64(index) + 1, band: UInt8(index % 6), bytes: 1)!
    }
    pressure.settle()
    let rounds = 2000
    var best = UInt64.max
    for _ in 0..<5 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<rounds { _ = pressure.step() }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    print("pressure: \(processes) processes, \(Double(best) / Double(rounds)) ns an idle step")
    return Double(best) / Double(rounds)
  }

  func testAStepWithNothingToDoCostsTheSameHoweverManyProcessesThereAre() {
    let few = measureIdleStep(processes: 1024)
    let many = measureIdleStep(processes: 131_072)
    XCTAssertLessThan(many, few * 4 + 2000)
  }

  // MARK: The thread's body

  /// Kept for the life of the test process: the thread `run` is given
  /// never returns, so what it reads is never freed.
  nonisolated(unsafe) private static var running: [Pressure] = []

  func testTheThreadSleepsUntilAProcessGoesOverTheLimit() {
    let host = Host()
    let pressure = Pressure(host)
    PressureTests.running.append(pressure)
    pressure.value.setFootprintLimit(100)
    let token = pressure.value.admit(koid: 101, band: 3, bytes: 50)!
    Thread.detachNewThread { pressure.pointer.pointee.run(host: host.machine(cpu: 3)) }
    // The thread comes to rest: it waits rather than spins.
    var waited = false
    for _ in 0..<2000 where !waited {
      waited = host.sleepers.waits > 0
      if !waited { usleep(1000) }
    }
    XCTAssertTrue(waited, "the pressure thread never slept")
    XCTAssertTrue(host.pressureLog.terminated.isEmpty)

    XCTAssertTrue(pressure.value.setFootprint(token, to: 101))
    var terminated = false
    for _ in 0..<2000 where !terminated {
      terminated = host.pressureLog.terminated.map(\.koid) == [101]
      if !terminated { usleep(1000) }
    }
    XCTAssertTrue(terminated, "the pressure thread was not woken for the footprint limit")
  }
}

private final class Result: @unchecked Sendable {
  var value: Int? = nil
}

private final class FaultResult: @unchecked Sendable {
  var value: PageFaultDisposition? = nil
}

private final class DeviceFaultResult: @unchecked Sendable {
  var value: ObjectFaultResolution? = nil
  var answered = false
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var total = 0
  func add() { lock.withLock { total += 1 } }
  var count: Int { lock.withLock { total } }
}
