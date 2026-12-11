import Foundation
import KCore
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinIPCKernel
import TarwinIPCMemory
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSync
import XCTest

/// The controllable host equivalent of the scheduler's sleep boundary. The
/// token is constant because these tests serialize the memory worker on one
/// thread; contention of the underlying mutex is not what is being measured.
private final class RingSleepControl: @unchecked Sendable {
  let sleepable = Atomic<Bool>(true)
}

private struct RingSleepBackend: KernelSleepLockBackend {
  let control: RingSleepControl
  func currentOwnerToken() -> UInt32? { control.sleepable.load(ordering: .relaxed) ? 1 : nil }
  func ownerCanSpin(_ ownerToken: UInt32) -> Bool { false }
  func spinPause() {}
  func wait32(wordAddress: UInt, expected: UInt32, ownerToken: UInt32) -> Bool { false }
  func wait64(wordAddress: UInt, expected: UInt64) -> Bool { false }
  func wake(wordAddress: UInt, count: UInt32) -> UInt32 { 0 }
}

private typealias ProductionRingGate = KernelMemoryPortRingGate<RingSleepBackend>
private typealias ProductionRings = MemoryPortRings<ProductionRingGate>
private typealias ProductionDrainWorker = MemoryPortRingDrainWorker<ProductionRingGate>

/// The scheduler wake the drain endpoint carries. It is deliberately a C
/// callback over an unretained probe, the same shape a kernel composition
/// uses for its worker queue.
private final class RingWakeProbe: @unchecked Sendable {
  let wakes = Atomic<Int>(0)
}

private func noteRingWorkerWake(_ context: UnsafeRawPointer?) {
  Unmanaged<RingWakeProbe>.fromOpaque(context!).takeUnretainedValue().wakes.wrappingAdd(
    1, ordering: .relaxed)
}

/// A minimal pinned kernel memory space over the ring-test memory
/// composition. The object space is real fixed storage because the memory
/// space's contract names it, although these tests exercise only the memory
/// serialization and composition edge.
private final class ProductionRingFixture {
  let host: Harness
  let sleepControl = RingSleepControl()
  let wakeProbe = RingWakeProbe()
  let objects: UnsafeMutablePointer<KernelObjectSpace>
  let koids: UnsafeMutablePointer<KoidSource>
  let memorySpace: UnsafeMutablePointer<KernelMemorySpace<RingSleepBackend>>
  let drainWake: UnsafeMutablePointer<PortRingDrainWake>
  private var storage: [UnsafeMutableRawPointer] = []

  init(objects objectCount: Int = 8, frames: Int = 32, pins: Int = 8, windowPages: Int = 16) {
    host = Harness(
      objects: objectCount, frames: frames, pins: pins, windowPages: windowPages, objectPages: 2)
    koids = .allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    storage.append(UnsafeMutableRawPointer(koids))
    objects = .allocate(capacity: 1)
    memorySpace = .allocate(capacity: 1)
    drainWake = .allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(objects))
    storage.append(UnsafeMutableRawPointer(memorySpace))
    storage.append(UnsafeMutableRawPointer(drainWake))

    func slab<T: ~Copyable>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T> {
      let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
      return buffer
    }
    func queue() -> UnsafePointer<AddressQueue> {
      let buckets = slab(AddressBucket.self, 16)
      for index in buckets.indices { buckets.initializeElement(at: index, to: AddressBucket()) }
      let sleepers = slab(AddressSleeper.self, 1)
      sleepers.initializeElement(at: 0, to: AddressSleeper())
      let made = UnsafeMutablePointer<AddressQueue>.allocate(capacity: 1)
      storage.append(UnsafeMutableRawPointer(made))
      made.initialize(to: AddressQueue(buckets: buckets, sleepers: sleepers, pageBytes: 4096)!)
      return UnsafePointer(made)
    }

    let readers = slab(EpochReaderSlot.self, 1)
    readers.initializeElement(at: 0, to: EpochReaderSlot())
    objects.initialize(
      to: KernelObjectSpace(
        koids: UnsafePointer(koids), readers: readers, addressWaits: queue(), objectWaits: queue(),
        eventSlots: slab(EventSlot.self, 1), eventHeaders: slab(ObjectHeader.self, 2),
        eventRecords: slab(EventEndpoints.self, 1), eventIndex: slab(Int.self, 2),
        waitPins: slab(WaitPin.self, 1), pinIndex: slab(Int.self, 16))!)

    let deviceBindingIndex = UnsafeMutablePointer<SharedVirtualAddressingIndex>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(deviceBindingIndex))
    deviceBindingIndex.initialize(to: SharedVirtualAddressingIndex())
    memorySpace.initialize(
      to: KernelMemorySpace(
        objects: UnsafePointer(objects), koids: UnsafePointer(koids),
        composition: host.composition, architecture: .x64, userBits: 47,
        backend: RingSleepBackend(control: sleepControl),
        records: slab(MemoryHeaderRecord.self, objectCount),
        headers: slab(ObjectHeader.self, objectCount),
        spaceRecords: slab(AddressSpaceRecord.self, 1), spaces: slab(UserAddressSpace.self, 1),
        shares: slab(ObjectMappingRecord.self, objectCount * 2),
        pairHeads: slab(Int.self, objectCount * 2), objectHeads: slab(Int.self, objectCount * 2),
        deviceBindings: slab(SharedVirtualBinding.self, 1),
        deviceBindingIndex: deviceBindingIndex)!)

    drainWake.initialize(
      to: PortRingDrainWake(
        context: UnsafeRawPointer(Unmanaged.passUnretained(wakeProbe).toOpaque()),
        wake: noteRingWorkerWake))
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
  }

  /// The production gate, rings and worker joined exactly as a kernel
  /// composition joins them: the gate's arbitrary-context wake is the pinned
  /// endpoint, and the worker drains through that same endpoint.
  func ringsAndWorker() -> (rings: ProductionRings, worker: ProductionDrainWorker) {
    let worker = kernelMemoryPortRingDrainWorker(
      pins: host.pins, space: UnsafePointer(memorySpace), drainWake: UnsafePointer(drainWake))
    return (worker.rings, worker)
  }

  /// A Memory object represented by the object layer's pinned header, as the
  /// port machine sees it.
  func memoryObject() -> (header: UnsafeMutablePointer<ObjectHeader>, handle: MemoryObjectHandle) {
    let buffer = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: 1)
    storage.append(UnsafeMutableRawPointer(buffer.baseAddress!))
    buffer.initializeElement(
      at: 0,
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.defaultCreated | TarwinRights.map)!)
    let object = host.object(koid: buffer[0].koid)
    return (buffer.baseAddress!, object.handle)
  }
}

final class KernelMemoryPortRingGateTests: XCTestCase {
  /// The production gate pins only through the real memory serialization,
  /// the release posts the pinned endpoint exactly once, and the worker's
  /// bounded turn drains the release with exact pin/page evidence.
  func testProductionGatePinReleaseAndBoundedWorkerTurn() {
    let fixture = ProductionRingFixture()
    let object = fixture.memoryObject()
    let (rings, worker) = fixture.ringsAndWorker()

    let made = rings.pin(
      memory: UnsafePointer(object.header), offset: UInt64(pageBytes),
      length: UInt64(pageBytes))
    guard case .pinned(let bytes, let pin) = made else { return XCTFail("the pin was refused") }
    bytes.storeBytes(of: 0x71, toByteOffset: 0, as: UInt64.self)
    XCTAssertEqual(fixture.host.read(object.handle, pageBytes), 0x71)
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 0)
    XCTAssertNil(worker.turn(pinBudget: 2, pageBudget: 2))

    rings.unpin(pin)
    rings.unpin(pin)
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)
    guard let turn = worker.turn(pinBudget: 2, pageBudget: 2) else {
      return XCTFail("the posted release did not claim a worker turn")
    }
    XCTAssertEqual(
      turn,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: false), reposted: false))
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(fixture.host.pins.liveCount, 0)
    XCTAssertTrue(fixture.host.mapped.isEmpty)
  }

  /// A caller outside a sleepable kernel thread must not touch the memory
  /// manager outside its serialization. The gate refuses before the pin
  /// body runs, and the operation becomes available again for a sleepable
  /// caller.
  func testProductionGateRefusesPinWhenMemorySerializationCannotBeEntered() {
    let fixture = ProductionRingFixture()
    let object = fixture.memoryObject()
    let (rings, _) = fixture.ringsAndWorker()
    fixture.sleepControl.sleepable.store(false, ordering: .relaxed)

    let refused = rings.pin(
      memory: UnsafePointer(object.header), offset: 0, length: UInt64(pageBytes))
    guard case .refused(let code) = refused else { return XCTFail("the pin unexpectedly succeeded") }
    XCTAssertEqual(code, PortRingPins.exhausted)
    XCTAssertEqual(fixture.host.pins.liveCount, 0)
    XCTAssertTrue(fixture.host.mapped.isEmpty)

    fixture.sleepControl.sleepable.store(true, ordering: .relaxed)
    let made = rings.pin(
      memory: UnsafePointer(object.header), offset: 0, length: UInt64(pageBytes))
    guard case .pinned(_, let pin) = made else { return XCTFail("the sleepable pin was refused") }
    XCTAssertEqual(fixture.host.pins.liveCount, 1)
    rings.unpin(pin)
  }

  /// Releases posted before the worker claims its turn are consumed with
  /// that claim. When the bounded quantum cannot drain the whole backlog,
  /// finishing the turn must nevertheless keep it represented: the turn is
  /// reposted without a redundant scheduler wake, and each following turn
  /// drains exactly one more pin until the backlog is empty.
  func testSpentQuantumKeepsAnAlreadyPostedBacklogRepresented() {
    let fixture = ProductionRingFixture(objects: 8, frames: 32, pins: 8, windowPages: 16)
    let (rings, worker) = fixture.ringsAndWorker()
    var tokens: [UInt64] = []
    for _ in 0..<3 {
      let object = fixture.memoryObject()
      guard case .pinned(_, let pin) = rings.pin(
        memory: UnsafePointer(object.header), offset: 0, length: UInt64(pageBytes))
      else { return XCTFail("a pin was refused") }
      tokens.append(pin)
    }
    for token in tokens { rings.unpin(token) }
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)

    guard let first = worker.turn(pinBudget: 1, pageBudget: 8) else {
      return XCTFail("the posted backlog did not claim a worker turn")
    }
    XCTAssertEqual(
      first,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: true), reposted: true))
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)
    guard let second = worker.turn(pinBudget: 1, pageBudget: 8) else {
      return XCTFail("the reposted backlog did not claim a worker turn")
    }
    XCTAssertEqual(
      second,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: true), reposted: true))
    guard let third = worker.turn(pinBudget: 1, pageBudget: 8) else {
      return XCTFail("the final reposted backlog did not claim a worker turn")
    }
    XCTAssertEqual(
      third,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: false), reposted: false))
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(fixture.host.pins.liveCount, 0)
  }

  /// A release posted while the worker owns the turn is coalesced behind
  /// that ownership rather than invoking another scheduler wake. Finishing
  /// the turn republishes the endpoint, and the next turn drains exactly the
  /// release that arrived too late for the first batch.
  func testReleaseDuringWorkerTurnIsCoalescedAndTakenByTheNextTurn() {
    let fixture = ProductionRingFixture(objects: 8, frames: 32, pins: 8, windowPages: 16)
    let firstObject = fixture.memoryObject()
    let secondObject = fixture.memoryObject()
    let (rings, worker) = fixture.ringsAndWorker()
    guard case .pinned(_, let first) = rings.pin(
      memory: UnsafePointer(firstObject.header), offset: 0, length: UInt64(pageBytes)),
      case .pinned(_, let second) = rings.pin(
        memory: UnsafePointer(secondObject.header), offset: 0, length: UInt64(pageBytes))
    else { return XCTFail("a pin was refused") }

    rings.unpin(first)
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)
    var releasedInSettle = false
    fixture.host.onSettle = {
      guard !releasedInSettle else { return }
      releasedInSettle = true
      rings.unpin(second)
    }

    guard let firstTurn = worker.turn(pinBudget: 1, pageBudget: 8) else {
      return XCTFail("the posted release did not claim a worker turn")
    }
    XCTAssertTrue(releasedInSettle)
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)
    XCTAssertEqual(
      firstTurn,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: true), reposted: true))
    XCTAssertTrue(rings.needsDrain)

    guard let secondTurn = worker.turn(pinBudget: 4, pageBudget: 8) else {
      return XCTFail("the reposted release did not claim another worker turn")
    }
    XCTAssertEqual(
      secondTurn,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: 1, pages: 1, batches: 1, pending: false), reposted: false))
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(fixture.host.pins.liveCount, 0)
    fixture.host.onSettle = nil
  }

  /// Concurrent losing and winning releases coalesce into one initial
  /// scheduler wake. The single posted worker turn still drains every
  /// release exactly once because the pin table, not the wake count, is the
  /// source of truth.
  func testConcurrentReleasesCoalesceTheWakeAndDrainExactlyOnce() {
    let count = 32
    let fixture = ProductionRingFixture(
      objects: count, frames: count * 2, pins: count, windowPages: count * 2)
    let (rings, worker) = fixture.ringsAndWorker()
    var tokens: [UInt64] = []
    for _ in 0..<count {
      let object = fixture.memoryObject()
      guard case .pinned(_, let pin) = rings.pin(
        memory: UnsafePointer(object.header), offset: 0, length: UInt64(2 * pageBytes))
      else { return XCTFail("a pin was refused") }
      tokens.append(pin)
    }

    let threads = 4
    let finished = Atomic<Int>(0)
    let releaseTokens = tokens
    for thread in 0..<threads {
      Thread.detachNewThread {
        for at in stride(from: thread, to: releaseTokens.count, by: threads) {
          rings.unpin(releaseTokens[at])
          rings.unpin(releaseTokens[at])
        }
        finished.wrappingAdd(1, ordering: .relaxed)
      }
    }
    while finished.load(ordering: .relaxed) < threads { Thread.sleep(forTimeInterval: 0) }
    XCTAssertEqual(fixture.wakeProbe.wakes.load(ordering: .relaxed), 1)

    guard let turn = worker.turn(pinBudget: count, pageBudget: count * 2) else {
      return XCTFail("the posted releases did not claim a worker turn")
    }
    XCTAssertEqual(
      turn,
      MemoryPortRingDrainTurn(
        drain: PortRingDrainPass(pins: count, pages: count * 2, batches: 1, pending: false),
        reposted: false))
    XCTAssertEqual(fixture.host.pins.liveCount, 0)
    XCTAssertEqual(fixture.host.pins.windowPagesInUse, 0)
    XCTAssertTrue(fixture.host.mapped.isEmpty)
  }
}
