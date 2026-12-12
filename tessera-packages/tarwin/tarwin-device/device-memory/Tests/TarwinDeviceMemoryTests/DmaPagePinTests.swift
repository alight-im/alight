import Foundation
import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceMemory
import TarwinMM
import TarwinObject
import XCTest

final class DmaPagePinTests: XCTestCase {
  func testThePinnedFramesAreThePagesTheObjectsMappingsRead() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    for page in 0..<4 { XCTAssertTrue(host.write(handle, page * pageBytes + 16, UInt64(70 + page))) }
    let made = host.prepare(koid, page: 1, pages: 3)
    XCTAssertNotEqual(made.pin, 0)
    XCTAssertEqual(made.bytes, UInt64(4 * pageBytes))
    var seen = Set<UInt64>()
    for page in 0..<3 {
      guard let physical = host.pins.frame(pin: made.pin, page: UInt64(page)),
        let word = host.deviceWord(physical, 16)
      else { return XCTFail("page \(page) has no frame") }
      seen.insert(physical)
      XCTAssertEqual(word.pointee, UInt64(71 + page))
      // What the device writes is what the object reads.
      word.pointee = UInt64(900 + page)
      XCTAssertEqual(host.read(handle, (1 + page) * pageBytes + 16), UInt64(900 + page))
    }
    XCTAssertEqual(seen.count, 3)
    XCTAssertNil(host.pins.frame(pin: made.pin, page: 3))
    XCTAssertNil(host.pins.frame(pin: made.pin, page: UInt64.max))
  }

  func testPagesNeverTouchedAreCommittedAndZero() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let made = host.prepare(koid, pages: 2)
    guard let physical = host.pins.frame(pin: made.pin, page: 1),
      let word = host.deviceWord(physical)
    else { return XCTFail("no frame") }
    XCTAssertEqual(word.pointee, 0)
    word.pointee = 5
    XCTAssertEqual(host.read(handle, pageBytes), 5)
  }

  func testThePagesCannotLeaveUntilTheReleaseWasDrained() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let made = host.prepare(koid, pages: 2)
    XCTAssertNotEqual(made.pin, 0)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 1..<2))
    XCTAssertFalse(host.memory.destroyObject(handle))
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertTrue(host.pins.release(made.pin))
    // Released under the device lock: the memory manager has not been told.
    XCTAssertTrue(host.pins.needsDrain)
    XCTAssertNil(host.pins.frame(pin: made.pin, page: 0))
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 1..<2))
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.chunksInUse, 0)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 1..<2))
    XCTAssertTrue(host.memory.destroyObject(handle))
  }

  func testAnObjectWhoseLastHandleClosedIsDestroyedAfterTheDrain() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let made = host.prepare(koid, pages: 1)
    guard let physical = host.pins.frame(pin: made.pin, page: 0),
      let word = host.deviceWord(physical)
    else { return XCTFail("no frame") }
    host.memory.retireBinding(koid)
    XCTAssertEqual(host.reclaim(), 0)
    // The device still writes its buffer.
    word.pointee = 3
    XCTAssertEqual(host.read(handle, 0), 3)
    host.pins.release(made.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertEqual(host.reclaim(), 1)
    XCTAssertNil(host.memory.object(forKoid: koid))
  }

  func testAFrameSharedWithACloneIsCopiedSoTheDeviceWritesTheObjectAlone() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    XCTAssertTrue(host.write(handle, 0, 40))
    guard let clone = host.memory.objects.clone(handle) else { return XCTFail("no clone") }
    let made = host.prepare(koid, pages: 1)
    guard let physical = host.pins.frame(pin: made.pin, page: 0),
      let word = host.deviceWord(physical)
    else { return XCTFail("no frame") }
    XCTAssertEqual(word.pointee, 40)
    word.pointee = 41
    XCTAssertEqual(host.read(handle, 0), 41)
    XCTAssertEqual(host.read(clone, 0), 40)
  }

  func testTwoPinsOfOnePageEachHoldIt() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let first = host.prepare(koid, pages: 2)
    let second = host.prepare(koid, page: 1, pages: 1)
    XCTAssertNotEqual(first.pin, 0)
    XCTAssertNotEqual(second.pin, 0)
    XCTAssertEqual(
      host.pins.frame(pin: first.pin, page: 1), host.pins.frame(pin: second.pin, page: 0))
    host.pins.release(first.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 1..<2))
    XCTAssertNotNil(host.pins.frame(pin: second.pin, page: 0))
    host.pins.release(second.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 1..<2))
  }

  func testSpansADeviceMayNotHaveAreRefusedAndLeaveNothingPinned() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let page = UInt64(pageBytes)
    let end = UInt64(host.objectPages) * page
    for (offset, bytes) in [
      (UInt64(0), UInt64(0)), (8, page), (0, page + 8), (end, page), (end - page, 2 * page),
      (page, UInt64.max - page + 1), (UInt64.max - page + 1, page),
    ] {
      let refused = host.prepare(koid, offset: offset, bytes: bytes)
      XCTAssertEqual(refused.pin, 0, "\(offset)+\(bytes)")
      XCTAssertEqual(refused.refusal, DmaPagePins.outOfRange, "\(offset)+\(bytes)")
    }
    XCTAssertEqual(host.prepare(koid + 100, pages: 1).refusal, DmaPagePins.badState)
    let (sealedKoid, sealed) = host.object()
    XCTAssertTrue(host.memory.objects.seal(sealed))
    let refused = host.prepare(sealedKoid, pages: 1, access: .deviceRead)
    XCTAssertEqual(refused.pin, 0)
    XCTAssertEqual(refused.refusal, DmaPagePins.badState)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.chunksInUse, 0)
    XCTAssertTrue(host.memory.destroyObject(handle))
    XCTAssertTrue(host.memory.destroyObject(sealed))
  }

  func testAPinLargerThanAChunkKeepsEveryFrame() {
    let host = Harness(
      objects: 2, frames: 32, pins: 2, objectPages: 16, chunkWords: 4, chunks: 5)
    XCTAssertEqual(host.pins.largestPin, 16)
    let (koid, handle) = host.object()
    for page in 0..<16 { XCTAssertTrue(host.write(handle, page * pageBytes, UInt64(100 + page))) }
    let made = host.prepare(koid, page: 1, pages: 14)
    XCTAssertNotEqual(made.pin, 0)
    XCTAssertEqual(host.pins.chunksInUse, 5)
    for page in 0..<14 {
      guard let physical = host.pins.frame(pin: made.pin, page: UInt64(page)),
        let word = host.deviceWord(physical)
      else { return XCTFail("page \(page) has no frame") }
      XCTAssertEqual(word.pointee, UInt64(101 + page))
    }
    XCTAssertNil(host.pins.frame(pin: made.pin, page: 14))
    host.pins.release(made.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertEqual(host.pins.chunksInUse, 0)
    // Every chunk came back: the whole object fits again.
    let again = host.prepare(koid, pages: 16)
    XCTAssertNotEqual(again.pin, 0)
    XCTAssertNotNil(host.pins.frame(pin: again.pin, page: 15))
  }

  func testNoFreePinFrameWordOrPageIsExhaustionAndIsUndoneByARelease() {
    // Two pins; frame words for one large pin or two small ones.
    let host = Harness(objects: 4, frames: 6, pins: 2, objectPages: 8, chunkWords: 4, chunks: 3)
    let (koid, handle) = host.object()
    let (other, _) = host.object()
    // More pages than one pin can hold in the words that are free.
    let large = host.prepare(koid, pages: 5)
    XCTAssertNotEqual(large.pin, 0)
    let refused = host.prepare(koid, pages: 1)
    XCTAssertEqual(refused.pin, 0)
    XCTAssertEqual(refused.refusal, DmaPagePins.exhausted)
    host.pins.release(large.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<5))

    let first = host.prepare(koid, pages: 4)
    let second = host.prepare(koid, page: 4, pages: 2)
    XCTAssertNotEqual(first.pin, 0)
    XCTAssertNotEqual(second.pin, 0)
    // No slot.
    XCTAssertEqual(host.prepare(koid, pages: 1).refusal, DmaPagePins.exhausted)
    host.pins.release(second.pin)
    host.pins.drain(memory: host.memory)
    // A slot, but no frame of the machine is free for the other object, and
    // the refusal pins nothing.
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 4..<6))
    XCTAssertNotEqual(host.prepare(koid, page: 4, pages: 2).pin, 0)
    host.pins.release(first.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertEqual(host.prepare(other, pages: 4).refusal, DmaPagePins.exhausted)
    XCTAssertEqual(host.pins.liveCount, 1)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<4))
    XCTAssertNotEqual(host.prepare(other, pages: 4).pin, 0)
  }

  func testATokenReleasedTwiceOrOfAnEarlierUseChangesNothing() {
    let host = Harness(objects: 4, frames: 16, pins: 1)
    let (koid, handle) = host.object()
    let old = host.prepare(koid, pages: 1)
    XCTAssertTrue(host.pins.release(old.pin))
    XCTAssertFalse(host.pins.release(old.pin))
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertFalse(host.pins.release(old.pin))
    let new = host.prepare(koid, pages: 1)
    XCTAssertNotEqual(new.pin, 0)
    XCTAssertNotEqual(new.pin, old.pin)
    XCTAssertFalse(host.pins.release(old.pin))
    XCTAssertNil(host.pins.frame(pin: old.pin, page: 0))
    XCTAssertFalse(host.pins.release(0))
    XCTAssertFalse(host.pins.release(UInt64.max))
    XCTAssertEqual(host.pins.drain(memory: host.memory), 0)
    XCTAssertNotNil(host.pins.frame(pin: new.pin, page: 0))
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<1))
  }

  func testReleasesFromManyThreadsAreEachDrainedOnce() {
    let count = 512
    let host = Harness(
      objects: count, frames: count, pins: count, objectPages: 1, chunkWords: 2, chunks: count)
    var tokens: [UInt64] = []
    var handles: [MemoryObjectHandle] = []
    for _ in 0..<count {
      let (koid, handle) = host.object()
      handles.append(handle)
      tokens.append(host.prepare(koid, pages: 1).pin)
    }
    XCTAssertFalse(tokens.contains(0))
    let pins = host.pins
    let released = tokens
    let accepted = UnsafeMutablePointer<Int>.allocate(capacity: 8)
    accepted.initialize(repeating: 0, count: 8)
    nonisolated(unsafe) let counts = accepted
    // Every thread tries every token: each is accepted exactly once.
    DispatchQueue.concurrentPerform(iterations: 8) { thread in
      var mine = 0
      for token in released where pins.release(token) { mine += 1 }
      counts[thread] = mine
    }
    XCTAssertEqual((0..<8).reduce(0) { $0 + accepted[$1] }, count)
    XCTAssertEqual(host.pins.drain(memory: host.memory), count)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.chunksInUse, 0)
    for handle in handles { XCTAssertTrue(host.memory.destroyObject(handle)) }
  }

  func testAPinTableWithoutRoomForOnePinIsNotMade() {
    let slots = UnsafeMutableBufferPointer<DmaPagePinSlot>.allocate(capacity: 2)
    let index = UnsafeMutablePointer<DmaPagePinIndex>.allocate(capacity: 1)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    XCTAssertNil(
      DmaPagePins(
        slots: .init(start: nil, count: 0), index: index, frameWords: words, chunkWords: 4,
        frameBase: 0))
    XCTAssertNil(
      DmaPagePins(slots: slots, index: index, frameWords: words, chunkWords: 1, frameBase: 0))
    XCTAssertNil(
      DmaPagePins(slots: slots, index: index, frameWords: words, chunkWords: 16, frameBase: 0))
    XCTAssertNotNil(
      DmaPagePins(slots: slots, index: index, frameWords: words, chunkWords: 8, frameBase: 0))
  }
}

/// The kernel's side of the pins: the memory serialization is the harness.
struct Gate: DmaMemoryGate {
  let host: Harness
  let wakes: UnsafeMutablePointer<Int>
  var consents: [UInt64] = []
  mutating func withMemory(_ body: (borrowing MemoryComposition) -> DmaPrepared) -> DmaPrepared {
    body(host.memory)
  }
  mutating func memoryNeedsDrain() { wakes.pointee += 1 }
  mutating func randomWord() -> UInt64? { 0x1234 }
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool {
    consents.append(consent)
    return consent != 0
  }
  mutating func releasePeerConsent(_ consent: UInt64) -> Bool {
    consents.append(consent)
    return consent != 0
  }
}

final class MemoryDmaPinsTests: XCTestCase {
  func testTheMemoryManagerPinsAheadOfTheLocksAndNeverUnderThem() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let koids = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
    koids.initialize(to: KoidSource())
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    // The Memory object's header carries the koid the composition bound.
    var issued: UInt64 = 0
    while issued + 1 < koid { issued = koids.pointee.issue()! }
    header.initialize(
      to: ObjectHeader(
        source: koids.pointee, ownerJob: 1, kind: TarwinKind.memory, maximumRights: 12)!)
    XCTAssertEqual(header.pointee.koid, koid)
    let wakes = UnsafeMutablePointer<Int>.allocate(capacity: 1)
    wakes.initialize(to: 0)
    var pins = MemoryDmaPins(pins: host.pins, gate: Gate(host: host, wakes: wakes))
    let span = DmaSpan(offset: UInt64(pageBytes), bytes: UInt64(2 * pageBytes), access: .both)

    // Under the device lock nothing is read from the memory manager.
    XCTAssertNil(pins.bytes(of: header))
    XCTAssertEqual(pins.pin(header, span: span), 0)
    XCTAssertEqual(host.pins.liveCount, 0)

    guard let made = pins.prepare(header, span: span) else { return XCTFail("not prepared") }
    XCTAssertNotEqual(made.pin, 0)
    XCTAssertEqual(made.bytes, UInt64(host.objectPages * pageBytes))
    guard let physical = pins.frame(pin: made.pin, page: 1), let word = host.deviceWord(physical)
    else { return XCTFail("no frame") }
    word.pointee = 77
    XCTAssertEqual(host.read(handle, 2 * pageBytes), 77)

    XCTAssertEqual(wakes.pointee, 0)
    XCTAssertTrue(pins.unpin(made.pin))
    XCTAssertEqual(wakes.pointee, 1)
    // A token that is not a pin wakes nobody.
    XCTAssertFalse(pins.unpin(made.pin))
    XCTAssertEqual(wakes.pointee, 1)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 1..<3))
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 1..<3))

    let refused = pins.prepare(
      header, span: DmaSpan(offset: 0, bytes: UInt64(64 * pageBytes), access: .deviceRead))
    XCTAssertEqual(refused?.pin, 0)
    XCTAssertEqual(refused?.refusal, DmaPagePins.outOfRange)
    XCTAssertEqual(pins.randomWord(), 0x1234)
    XCTAssertTrue(pins.releasePeerConsent(9))
    XCTAssertEqual(pins.gate.consents, [9])
  }
}
