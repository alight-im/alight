import TarwinDevice
import TarwinObject
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// The kernel forms of the registry, recorder, SVA domain and vector
// allocator run over storage their owner supplies and never allocate. These
// tests drive those forms directly, the way the kernel does, and measure
// that their lookups do not grow with population.

private struct Teardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}

private func nanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func storage(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
}

private func device(
  _ id: UInt16, parent: UInt16? = nil, group: UInt64? = nil, apertures: MmioApertureList? = nil
) -> HardwareDevice {
  var mmio = MmioApertureList()
  mmio.append(
    MmioAperture(range: DeviceRange(base: UInt64(id) * 4096, length: 4096), frameBuffer: false))
  if let apertures { mmio = apertures }
  return HardwareDevice(
    location: .pci(segment: 0, requester: id),
    parent: parent.map { .pci(segment: 0, requester: $0) },
    stable: StableDeviceID(high: 7, low: UInt64(id)), identity: UInt64(id), deviceClass: 0,
    group: group ?? UInt64(id), mmio: mmio, wiredInterrupts: 1,
    powerStates: DevicePowerState.d0.bit, wakeCapable: false)
}

/// The best of several timings: scheduling noise only ever adds time.
private func fastest(_ runs: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<runs {
    let start = nanoseconds()
    body()
    best = min(best, nanoseconds() - start)
  }
  return best
}

final class CallerStorageTests: XCTestCase {
  func testRegistryRefusesStorageItCannotLiveIn() {
    XCTAssertNil(HardwareRegistry.storageBytes(limit: 0))
    XCTAssertNil(HardwareRegistry.storageBytes(limit: HardwareRegistry.maximumLimit + 1))
    guard let bytes = HardwareRegistry.storageBytes(limit: 8) else { return XCTFail("size") }
    let short = storage(bytes - 16)
    defer { short.deallocate() }
    XCTAssertTrue(HardwareRegistry(limit: 8, storage: short) == nil)
    let misaligned = storage(bytes + 16)
    defer { misaligned.deallocate() }
    let shifted = UnsafeMutableRawBufferPointer(rebasing: misaligned[1...])
    XCTAssertTrue(HardwareRegistry(limit: 8, storage: shifted) == nil)
    XCTAssertTrue(HardwareRegistry(limit: 8, storage: misaligned) != nil)
  }

  func testRegistryReconcilesAndPagesOverCallerStorage() {
    guard let bytes = HardwareRegistry.storageBytes(limit: 8) else { return XCTFail("size") }
    let memory = storage(bytes)
    defer { memory.deallocate() }
    guard var registry = HardwareRegistry(limit: 8, storage: memory) else { return XCTFail("init") }
    var teardown = Teardown()
    let none = UnsafeBufferPointer<DeviceLocation>(start: nil, count: 0)

    let first = immortal([device(1), device(2, parent: 1), device(3, parent: 2)])
    XCTAssertTrue(registry.stage(UnsafeBufferPointer(first), replaced: none, reason: .orderly))
    XCTAssertTrue(registry.commit(&teardown))
    guard case .snapshot(let revision, let nodes) = registry.change(deviceRoot: true, after: nil)
    else { return XCTFail("snapshot") }
    XCTAssertEqual(nodes, 3)
    // The snapshot pages parent first and stops exactly at its end.
    var seen: [DeviceLocation] = []
    for index in 0..<nodes {
      guard let node = registry.snapshotNode(at: index) else { return XCTFail("page") }
      if let parent = node.device.parent { XCTAssertTrue(seen.contains(parent)) }
      seen.append(node.device.location)
      XCTAssertEqual(registry.node(node.id), node)
    }
    XCTAssertNil(registry.snapshotNode(at: nodes))
    XCTAssertNil(registry.snapshotNode(at: -1))
    XCTAssertEqual(registry.change(deviceRoot: true, after: revision), .unchanged)
    XCTAssertEqual(registry.change(deviceRoot: false, after: nil), .denied)

    // Dropping the leaf yields exactly one removal for a current consumer.
    guard let leaf = registry.snapshotNode(at: 2) else { return XCTFail("leaf") }
    let lease = registry.assign(deviceRoot: true, node: leaf.id, process: 5) { _, _ in true }
    XCTAssertNotNil(lease)
    let second = immortal([device(1), device(2, parent: 1)])
    XCTAssertTrue(registry.stage(UnsafeBufferPointer(second), replaced: none, reason: .surprise))
    XCTAssertEqual(registry.change(deviceRoot: true, after: revision), .transitioning)
    XCTAssertTrue(registry.commit(&teardown))
    guard case .changes(_, let events) = registry.change(deviceRoot: true, after: revision)
    else { return XCTFail("delta") }
    XCTAssertEqual(events, 1)
    XCTAssertEqual(registry.event(at: 0), .removed(leaf.id, .surprise))
    XCTAssertNil(registry.event(at: 1))
    XCTAssertNil(registry.node(leaf.id))
    if let lease { XCTAssertFalse(registry.permits(lease, process: 5, node: leaf.id)) }
    // A consumer two revisions behind resnapshots instead of missing it.
    guard case .snapshot(_, let remaining) = registry.change(deviceRoot: true, after: 0)
    else { return XCTFail("lapped consumer must resnapshot") }
    XCTAssertEqual(remaining, 2)
  }

  func testRegistryRejectsMoreAperturesThanADeviceCanCarry() {
    var list = MmioApertureList()
    var accepted = 0
    for index in 0..<64 {
      let aperture = MmioAperture(
        range: DeviceRange(base: UInt64(index + 1) << 20, length: 4096), frameBuffer: false)
      if list.append(aperture) { accepted += 1 }
    }
    XCTAssertEqual(list.count, accepted)
    XCTAssertLessThan(accepted, 64)
    XCTAssertTrue(list.overflowed)
    // Enumeration that lost apertures must not publish a truncated device.
    var registry = HardwareRegistry(limit: 4)!
    XCTAssertFalse(registry.stage([device(1, apertures: list)], reason: .orderly))
    XCTAssertTrue(registry.stage([device(1)], reason: .orderly))
  }

  /// Slot authorization and node lookup run on every mediated device call.
  /// They probe an index: a full registry answers as fast as a small one.
  func testRegistryLookupBenchmarkIsFlatInPopulation() {
    func measure(_ count: UInt16) -> UInt64 {
      var registry = HardwareRegistry(limit: 4096)!
      var teardown = Teardown()
      XCTAssertTrue(
        registry.stage(
          (1...count).map { device($0, parent: $0 == 1 ? nil : $0 - 1) }, reason: .orderly))
      XCTAssertTrue(registry.commit(&teardown))
      guard case .snapshot(_, let nodes) = registry.changes(deviceRoot: true, after: nil) else {
        XCTFail("snapshot")
        return 0
      }
      // Probe the same number of nodes at either size, spread over the set.
      let probes = stride(from: 0, to: nodes.count, by: nodes.count / 32).map { nodes[$0] }
      let leases = probes.map { node in
        registry.assign(deviceRoot: true, node: node.id, process: 9) { _, _ in true }!
      }
      return fastest(9) {
        for _ in 0..<2000 {
          for (node, lease) in zip(probes, leases) {
            precondition(registry.node(node.id) != nil)
            precondition(registry.permits(lease, process: 9, node: node.id))
          }
        }
      }
    }
    let small = measure(64)
    let large = measure(4096)
    print("registry lookup benchmark: \(small) ns at 64 devices, \(large) ns at 4096")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 2_000_000, "registry lookup grew with the number of devices")
  }

  func testRecorderOverCallerStorageKeepsSessionsApartAndPagesItsRing() {
    XCTAssertNil(DeviceRecorder.storageBytes(capacity: 0, sessionLimit: 4))
    XCTAssertNil(DeviceRecorder.storageBytes(capacity: 16, sessionLimit: 0))
    guard let bytes = DeviceRecorder.storageBytes(capacity: 16, sessionLimit: 4) else {
      return XCTFail("size")
    }
    let short = storage(bytes - 16)
    defer { short.deallocate() }
    XCTAssertTrue(DeviceRecorder(capacity: 16, sessionLimit: 4, storage: short) == nil)
    let memory = storage(bytes)
    defer { memory.deallocate() }
    guard var recorder = DeviceRecorder(capacity: 16, sessionLimit: 4, storage: memory) else {
      return XCTFail("init")
    }
    func lease(_ group: UInt64, epoch: UInt64 = 1) -> GroupLease {
      GroupLease(node: group, group: group, process: 3, epoch: epoch)
    }
    var ids: [UInt64] = []
    for group in 1...4 as ClosedRange<UInt64> {
      guard
        case .success(let session) = recorder.start(
          deviceRoot: true, developerMode: true, lease: lease(group), filter: .all, at: group,
          activate: { _, _ in true })
      else { return XCTFail("start \(group)") }
      ids.append(session.id)
    }
    XCTAssertEqual(
      recorder.start(
        deviceRoot: true, developerMode: true, lease: lease(5), filter: .all, at: 5,
        activate: { _, _ in true }), .failure(.sessionLimit))
    // Stopping one in the middle leaves every other session findable.
    XCTAssertTrue(recorder.stop(ids[1]) { _ in true })
    XCTAssertFalse(recorder.stop(ids[1]) { _ in true })
    XCTAssertNil(recorder.session(for: lease(2)))
    for group in [1, 3, 4] as [UInt64] {
      XCTAssertEqual(recorder.session(for: lease(group))?.lease, lease(group))
      XCTAssertNil(recorder.session(for: lease(group, epoch: 2)))
    }
    // The freed place is reusable, and the ring pages oldest first.
    guard
      case .success = recorder.start(
        deviceRoot: true, developerMode: true, lease: lease(2, epoch: 2), filter: .mmio, at: 9,
        activate: { _, _ in true })
    else { return XCTFail("restart") }
    for value in 0..<20 as Range<UInt64> {
      XCTAssertTrue(
        recorder.recordMmioWrite(
          lease: lease(1 + value % 4, epoch: value % 4 == 1 ? 2 : 1), address: 0x1000, width: 4,
          value: value, outcome: .completed, timestamp: value))
    }
    XCTAssertEqual(recorder.eventCount, 16)
    XCTAssertEqual(recorder.overwritten, 4)
    var previous: UInt64 = 0
    for index in 0..<recorder.eventCount {
      guard let event = recorder.event(at: index) else { return XCTFail("page") }
      XCTAssertGreaterThan(event.sequence, previous)
      previous = event.sequence
    }
    XCTAssertNil(recorder.event(at: recorder.eventCount))
    XCTAssertEqual(recorder.event(at: 0)?.timestamp, 4)
  }

  /// Every trapped register access asks the recorder for its session.
  func testRecorderSessionLookupBenchmarkIsFlatInSessions() {
    func measure(_ sessions: UInt64) -> UInt64 {
      var recorder = DeviceRecorder(capacity: 64, sessionLimit: 256)!
      for group in 1...sessions {
        guard
          case .success = recorder.start(
            deviceRoot: true, developerMode: true,
            lease: GroupLease(node: group, group: group, process: 3, epoch: 1), filter: .all,
            at: group, activate: { _, _ in true })
        else {
          XCTFail("start")
          return 0
        }
      }
      return fastest(9) {
        for round in 0..<40_000 as Range<UInt64> {
          let group = 1 + round % 4
          precondition(
            recorder.recordMmioRead(
              lease: GroupLease(node: group, group: group, process: 3, epoch: 1),
              address: 0x1000, width: 4, value: round & 0xffff, outcome: .completed, timestamp: round))
        }
      }
    }
    let small = measure(4)
    let large = measure(256)
    print("recorder session benchmark: \(small) ns at 4 sessions, \(large) ns at 256")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 2_000_000, "recording grew with the number of active sessions")
  }

  func testSvaDomainOverCallerStorageReusesRetiredPasids() {
    XCTAssertNil(SvaDomain.storageBytes(capacity: 0))
    XCTAssertNil(SvaDomain.storageBytes(capacity: SvaDomain.maximumCapacity + 1))
    guard let bytes = SvaDomain.storageBytes(capacity: 3) else { return XCTFail("size") }
    let short = storage(bytes - 16)
    defer { short.deallocate() }
    XCTAssertTrue(SvaDomain(group: 4, capacity: 3, storage: short) == nil)
    let memory = storage(bytes)
    defer { memory.deallocate() }
    guard var domain = SvaDomain(group: 4, capacity: 3, storage: memory) else {
      return XCTFail("init")
    }
    for process in 10...12 as ClosedRange<UInt64> {
      guard case .success = bindTestProcess(&domain, process: process, attach: { _ in true }) else {
        return XCTFail("bind")
      }
    }
    guard case .failure(.capacity) = bindTestProcess(&domain, process: 13, attach: { _ in true })
    else { return XCTFail("bound beyond capacity") }
    guard let middle = domain.binding(forProcess: 11) else { return XCTFail("lookup") }
    XCTAssertEqual(domain.binding(forPasid: middle.pasid), middle)
    let done: (UInt64, UInt32) -> SvaCompletion = { _, _ in .complete }
    domain.retire(
      pasid: middle.pasid, stopRequests: done, detach: done, invalidateIotlb: done,
      invalidateAtc: done, drainWrites: done, releasePageTables: done)
    XCTAssertNil(domain.binding(forProcess: 11))
    XCTAssertNil(domain.binding(forPasid: middle.pasid))
    XCTAssertNotNil(domain.binding(forProcess: 10))
    XCTAssertNotNil(domain.binding(forProcess: 12))
    // The kernel picks the freed PASID for the next process.
    guard case .success(let next) = bindTestProcess(&domain, process: 13, attach: { _ in true })
    else { return XCTFail("rebind") }
    XCTAssertEqual(next.pasid, middle.pasid)
    XCTAssertEqual(domain.binding(forProcess: 13), next)
  }

  /// A page request names a PASID, a bind names a process and consent
  /// revocation names its exact identifier; none may walk the domain's
  /// bindings.
  func testSvaLookupBenchmarkIsFlatInBindings() {
    func measure(_ bindings: UInt64) -> UInt64 {
      var domain = SvaDomain(group: 4, capacity: SvaDomain.maximumCapacity)!
      for process in 1...bindings {
        bindTestProcess(&domain, process: process &* 0x9e37, attach: { _ in true })
      }
      return fastest(9) {
        for round in 0..<60_000 as Range<UInt64> {
          let process = (1 + round % 8) &* 0x9e37
          guard let binding = domain.binding(forProcess: process),
            domain.binding(forPasid: binding.pasid) != nil,
            domain.binding(forConsent: binding.consent.id) != nil
          else { preconditionFailure("binding lost") }
        }
      }
    }
    let small = measure(8)
    let large = measure(1000)
    print("sva lookup benchmark: \(small) ns at 8 bindings, \(large) ns at 1000")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 2_000_000, "SVA lookup grew with the number of bindings")
  }

  func testVectorAllocatorFillsCallerBuffersAtomically() {
    guard var allocator = MsiXVectorAllocator(tableSize: 8) else { return XCTFail("init") }
    let five = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 5)
    let four = UnsafeMutableBufferPointer<UInt16>.allocate(capacity: 4)
    defer {
      five.deallocate()
      four.deallocate()
    }
    XCTAssertTrue(allocator.allocate(into: five))
    XCTAssertEqual(Array(five), [0, 1, 2, 3, 4])
    // Not enough left: nothing is taken.
    let before = allocator
    XCTAssertFalse(allocator.allocate(into: four))
    XCTAssertEqual(allocator, before)
    // A batch naming a free vector, or one vector twice, retires nothing.
    four.initialize(repeating: 0)
    four[1] = 1
    four[2] = 1
    four[3] = 2
    XCTAssertFalse(allocator.retire(UnsafeBufferPointer(four)))
    four[2] = 7
    XCTAssertFalse(allocator.retire(UnsafeBufferPointer(four)))
    XCTAssertEqual(allocator, before)
    four[2] = 3
    XCTAssertTrue(allocator.retire(UnsafeBufferPointer(four)))
    XCTAssertFalse(allocator.isAllocated(0))
    XCTAssertTrue(allocator.isAllocated(4))
    // Lowest free first, skipping the vector still held.
    XCTAssertTrue(allocator.allocate(into: five))
    XCTAssertEqual(Array(five), [0, 1, 2, 3, 5])
  }

  func testInterruptInventoriesRejectRepeatsAtFullScale() {
    let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2050)
    defer { headers.deallocate() }
    let ids = KoidSource()
    for index in 0..<2050 {
      (headers + index).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 1,
          kind: index == 0 ? TarwinKind.deviceSlot : TarwinKind.interrupt,
          maximumRights: 0x7ff)!)
    }
    let lease = GroupLease(node: 1, group: 1, process: 1, epoch: 1)
    var objects = (1...2048).map { UnsafePointer(headers + $0) }
    XCTAssertNotNil(
      SlotInterruptInventory(slot: UnsafePointer(headers), lease: lease, interrupts: objects))
    // One repeat anywhere in a full inventory is found.
    objects[2047] = objects[3]
    XCTAssertNil(
      SlotInterruptInventory(slot: UnsafePointer(headers), lease: lease, interrupts: objects))
    // Validation scratch smaller than the inventory is refused, not overrun.
    objects[2047] = UnsafePointer(headers + 2048)
    XCTAssertNil(
      SlotInterruptInventory(
        slot: UnsafePointer(headers), lease: lease,
        interrupts: UnsafeBufferPointer(immortal(objects)), scratch: scratchWords(2047)))

    var vectors = (0..<2048).map {
      DeviceVectorObject(vector: UInt32(100 + $0), object: UnsafePointer(headers + 1 + $0))!
    }
    XCTAssertNotNil(SlotVectorAllocation(lease: lease, vectors: vectors, count: 2048))
    vectors[2047] = DeviceVectorObject(vector: 100, object: UnsafePointer(headers + 2048))!
    XCTAssertNil(SlotVectorAllocation(lease: lease, vectors: vectors, count: 2048))
    vectors[2047] = DeviceVectorObject(vector: 5000, object: UnsafePointer(headers + 1))!
    XCTAssertNil(SlotVectorAllocation(lease: lease, vectors: vectors, count: 2048))
  }

  func testFirmwareWordsHoldAtMostTheMediatedArity() {
    var words = FirmwareWords()
    for value in 0..<UInt64(maximumFirmwareServiceWords) { words.append(value) }
    XCTAssertEqual(words.count, maximumFirmwareServiceWords)
    XCTAssertFalse(words.overflowed)
    words.append(99)
    XCTAssertEqual(words.count, maximumFirmwareServiceWords)
    XCTAssertTrue(words.overflowed)
    var copied: [UInt64] = []
    words.withWords { copied = Array($0) }
    XCTAssertEqual(copied, Array(0..<UInt64(maximumFirmwareServiceWords)))
    XCTAssertNotEqual(words, FirmwareWords(copied))
    XCTAssertEqual(FirmwareWords(copied), FirmwareWords(copied))
  }
}
