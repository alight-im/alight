import Foundation
import Synchronization
import TarwinIPCKernel
import TarwinIPCMemory
import TarwinMM
import TarwinObject
import XCTest

/// Tarwin §10.5 rule 1: a port's rings are "in a Memory object shared between
/// the process and the kernel". These tests hold the pin to that over the
/// real memory manager: the kernel's bytes are the object's bytes, in order,
/// and stay so until the port lets go.
final class PortRingPinTests: XCTestCase {
  func testTheKernelsBytesAreTheObjectsBytesInOrder() {
    // Every frame is another object's but five single ones far apart, so
    // the frames the range gets cannot be one run.
    let host = Harness(objects: 4, frames: 16, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    let (_, other) = host.object()
    let (_, third) = host.object()
    for page in 0..<8 {
      XCTAssertTrue(host.write(other, page * pageBytes, 1))
      XCTAssertTrue(host.write(third, page * pageBytes, 2))
    }
    for page in [6, 1, 4] {
      XCTAssertTrue(host.memory.objects.decommit(other, pageRange: page..<page + 1))
    }
    for page in [3, 7] {
      XCTAssertTrue(host.memory.objects.decommit(third, pageRange: page..<page + 1))
    }
    for page in [5, 2, 4, 1, 3] {
      XCTAssertTrue(host.write(handle, page * pageBytes + 8, UInt64(100 + page)))
    }
    guard let (bytes, _) = host.pin(koid, page: 1, pages: 5) else { return XCTFail("refused") }
    XCTAssertEqual(bytes.count, 5 * pageBytes)
    let first = host.mapped.keys.min() ?? 0
    let frames = (0..<5).map { host.mapped[first + $0] ?? -1 }
    XCTAssertNotEqual(frames, Array(frames[0]..<frames[0] + 5), "the test needs frames apart")
    for page in 1...5 {
      // What the process wrote before the port existed is what the kernel reads.
      let at = (page - 1) * pageBytes
      XCTAssertEqual(bytes.load(fromByteOffset: at + 8, as: UInt64.self), UInt64(100 + page))
      // What the kernel writes is what the process's mapping reads.
      bytes.storeBytes(of: UInt64(900 + page), toByteOffset: at + pageBytes - 8, as: UInt64.self)
      XCTAssertEqual(host.read(handle, page * pageBytes + pageBytes - 8), UInt64(900 + page))
      // And what the process writes afterwards reaches the kernel.
      XCTAssertTrue(host.write(handle, page * pageBytes + 64, UInt64(7000 + page)))
      XCTAssertEqual(bytes.load(fromByteOffset: at + 64, as: UInt64.self), UInt64(7000 + page))
    }
    // No other object's page was reached.
    XCTAssertEqual(host.read(other, 2 * pageBytes), 1)
    XCTAssertEqual(host.read(other, 2 * pageBytes + pageBytes - 8), 0)
    XCTAssertEqual(host.read(third, 4 * pageBytes), 2)
    XCTAssertEqual(host.read(third, 4 * pageBytes + 64), 0)
  }

  func testPagesNeverTouchedAreCommittedAndZero() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    guard let (bytes, _) = host.pin(koid, page: 0, pages: 3) else { return XCTFail("refused") }
    XCTAssertTrue(bytes.allSatisfy { $0 == 0 })
    bytes.storeBytes(of: 5, toByteOffset: 2 * pageBytes + 16, as: UInt64.self)
    XCTAssertEqual(host.read(handle, 2 * pageBytes + 16), 5)
  }

  func testALengthThatEndsInsideAPageIsAnsweredExactly() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    let length = pageBytes + 192
    guard let (bytes, pin) = host.pin(koid, offset: UInt64(pageBytes), length: UInt64(length))
    else { return XCTFail("refused") }
    XCTAssertEqual(bytes.count, length)
    XCTAssertEqual(UInt(bitPattern: bytes.baseAddress) % 64, 0)
    bytes.storeBytes(of: 11, toByteOffset: length - 8, as: UInt64.self)
    XCTAssertEqual(host.read(handle, pageBytes + length - 8), 11)
    // Both pages the bytes lie in are held, and no more.
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 2..<3))
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 3..<4))
    host.pins.release(pin)
    host.drain()
  }

  func testTheRangeCannotLeaveWhileItIsPinned() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    guard let (bytes, pin) = host.pin(koid, page: 2, pages: 3) else { return XCTFail("refused") }
    bytes.storeBytes(of: 9, toByteOffset: 0, as: UInt64.self)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 2..<5))
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 4..<5))
    XCTAssertFalse(host.memory.destroyObject(handle))
    XCTAssertEqual(host.read(handle, 2 * pageBytes), 9)
    // A release alone touches neither the memory manager nor the tables.
    host.events = []
    XCTAssertTrue(host.pins.release(pin))
    XCTAssertTrue(host.pins.needsDrain)
    XCTAssertEqual(host.events, [])
    XCTAssertEqual(host.mapped.count, 3)
    XCTAssertFalse(host.memory.destroyObject(handle))
    XCTAssertEqual(host.drain(), 1)
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertTrue(host.mapped.isEmpty)
    // What the port left in the range is still the object's.
    XCTAssertEqual(host.read(handle, 2 * pageBytes), 9)
    XCTAssertTrue(host.memory.destroyObject(handle))
  }

  /// A frame may be given to someone else the moment it is unpinned, so
  /// every processor must have lost the window's translation before that.
  func testNoFrameIsUnpinnedBeforeEveryProcessorLostItsTranslation() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (first, firstHandle) = host.object()
    let (second, secondHandle) = host.object()
    guard let a = host.pin(first, page: 0, pages: 2), let b = host.pin(second, page: 0, pages: 3)
    else { return XCTFail("refused") }
    host.pins.release(a.pin)
    host.pins.release(b.pin)
    host.events = []
    var unpinnedAtSettle: [Bool] = []
    // The harness settles synchronously: observe the pins from inside it.
    host.onSettle = {
      unpinnedAtSettle.append(host.memory.objects.decommit(firstHandle, pageRange: 0..<1))
      unpinnedAtSettle.append(host.memory.objects.decommit(secondHandle, pageRange: 0..<1))
    }
    XCTAssertEqual(host.drain(), 2)
    XCTAssertEqual(unpinnedAtSettle, [false, false])
    XCTAssertEqual(host.events.last, .settle)
    XCTAssertEqual(host.events.filter { $0 == .settle }.count, 1)
    XCTAssertTrue(host.mapped.isEmpty)
    XCTAssertTrue(host.memory.objects.decommit(firstHandle, pageRange: 0..<2))
    XCTAssertTrue(host.memory.objects.decommit(secondHandle, pageRange: 0..<3))
  }

  func testAnObjectRetiredWhileItsPortLivesIsDestroyedAfterTheDrain() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    guard let (bytes, pin) = host.pin(koid, page: 0, pages: 3) else { return XCTFail("refused") }
    // The last handle of the Memory object closes; the port still works.
    host.memory.retireBinding(koid)
    var destroyed = 0
    host.memory.reclaimRetiredBindings {
      let done = host.memory.destroyObject($0)
      if done { destroyed += 1 }
      return done
    }
    XCTAssertEqual(destroyed, 0)
    bytes.storeBytes(of: 3, toByteOffset: pageBytes, as: UInt64.self)
    XCTAssertEqual(host.read(handle, pageBytes), 3)
    host.pins.release(pin)
    host.drain()
    host.memory.reclaimRetiredBindings {
      let done = host.memory.destroyObject($0)
      if done { destroyed += 1 }
      return done
    }
    XCTAssertEqual(destroyed, 1)
    XCTAssertNil(host.memory.object(forKoid: koid))
  }

  func testAFrameSharedWithACloneIsCopiedSoTheRingsAreTheObjectsAlone() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    XCTAssertTrue(host.write(handle, pageBytes, 40))
    guard let clone = host.memory.objects.clone(handle) else { return XCTFail("no clone") }
    guard let (bytes, _) = host.pin(koid, page: 0, pages: 3) else { return XCTFail("refused") }
    XCTAssertEqual(bytes.load(fromByteOffset: pageBytes, as: UInt64.self), 40)
    bytes.storeBytes(of: 41, toByteOffset: pageBytes, as: UInt64.self)
    XCTAssertEqual(host.read(handle, pageBytes), 41)
    XCTAssertEqual(host.read(clone, pageBytes), 40)
  }

  func testAPageHoldsOnePortsRings() {
    let host = Harness(objects: 4, frames: 32, pins: 8, windowPages: 32)
    let (koid, handle) = host.object()
    let (otherKoid, _) = host.object()
    guard let first = host.pin(koid, page: 2, pages: 3) else { return XCTFail("refused") }
    let page = UInt64(pageBytes)
    // The same range, a range inside it, and ranges over either end.
    XCTAssertEqual(host.refusal(koid, offset: 2 * page, length: 3 * page), PortRingPins.alreadyPinned)
    XCTAssertEqual(host.refusal(koid, offset: 3 * page, length: 64), PortRingPins.alreadyPinned)
    XCTAssertEqual(host.refusal(koid, offset: 0, length: 2 * page + 1), PortRingPins.alreadyPinned)
    XCTAssertEqual(host.refusal(koid, offset: 4 * page, length: 3 * page), PortRingPins.alreadyPinned)
    XCTAssertEqual(host.pins.liveCount, 1)
    XCTAssertEqual(host.mapped.count, 3)
    // The pages beside it, and the same pages of another object, are free.
    guard let below = host.pin(koid, page: 0, pages: 2), let above = host.pin(koid, page: 5, pages: 3),
      let elsewhere = host.pin(otherKoid, page: 2, pages: 3)
    else { return XCTFail("refused") }
    below.bytes.storeBytes(of: 1, toByteOffset: 0, as: UInt64.self)
    first.bytes.storeBytes(of: 2, toByteOffset: 0, as: UInt64.self)
    above.bytes.storeBytes(of: 3, toByteOffset: 0, as: UInt64.self)
    elsewhere.bytes.storeBytes(of: 4, toByteOffset: 0, as: UInt64.self)
    XCTAssertEqual(host.read(handle, 0), 1)
    XCTAssertEqual(host.read(handle, 2 * pageBytes), 2)
    XCTAssertEqual(host.read(handle, 5 * pageBytes), 3)
    // A released range holds its pages until the worker drained it.
    host.pins.release(first.pin)
    XCTAssertEqual(host.refusal(koid, offset: 2 * page, length: 3 * page), PortRingPins.alreadyPinned)
    host.drain()
    guard let again = host.pin(koid, page: 3, pages: 2) else { return XCTFail("refused") }
    again.bytes.storeBytes(of: 6, toByteOffset: 0, as: UInt64.self)
    XCTAssertEqual(host.read(handle, 3 * pageBytes), 6)
    XCTAssertEqual(host.read(handle, 2 * pageBytes), 2)
  }

  func testRangesThatCannotHoldRingsAreRefusedAndLeaveNothingPinned() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    let page = UInt64(pageBytes)
    let end = UInt64(host.objectPages) * page
    XCTAssertEqual(host.refusal(koid, offset: 0, length: 0), PortRingPins.invalid)
    XCTAssertEqual(host.refusal(koid, offset: 64, length: page), PortRingPins.invalid)
    XCTAssertEqual(host.refusal(koid, offset: end, length: page), PortRingPins.outOfRange)
    XCTAssertEqual(host.refusal(koid, offset: end - page, length: page + 1), PortRingPins.outOfRange)
    XCTAssertEqual(host.refusal(koid, offset: page, length: UInt64.max), PortRingPins.outOfRange)
    XCTAssertEqual(
      host.refusal(koid, offset: UInt64.max - page + 1, length: page), PortRingPins.outOfRange)
    XCTAssertEqual(host.refusal(koid + 100, offset: 0, length: page), PortRingPins.badState)
    let (sealedKoid, sealed) = host.object()
    XCTAssertTrue(host.memory.objects.seal(sealed))
    XCTAssertEqual(host.refusal(sealedKoid, offset: 0, length: page), PortRingPins.badState)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertTrue(host.mapped.isEmpty)
    XCTAssertTrue(host.memory.destroyObject(handle))
    XCTAssertTrue(host.memory.destroyObject(sealed))
    // The whole object is a range.
    let (whole, _) = host.object()
    XCTAssertNotNil(host.pin(whole, offset: 0, length: end))
  }

  func testNoFreePinWindowOrFrameIsExhaustionAndIsUndoneByADrain() {
    // Two pins, a window of eight pages, frames for six.
    let host = Harness(objects: 4, frames: 6, pins: 2, windowPages: 8)
    let (koid, handle) = host.object()
    let (otherKoid, _) = host.object()
    let page = UInt64(pageBytes)
    // More pages than the window has.
    XCTAssertEqual(host.refusal(koid, offset: 0, length: 8 * page), PortRingPins.exhausted)
    guard let first = host.pin(koid, page: 0, pages: 4) else { return XCTFail("refused") }
    // Window for four more pages, frames for two.
    XCTAssertEqual(host.refusal(otherKoid, offset: 0, length: 3 * page), PortRingPins.exhausted)
    XCTAssertEqual(host.pins.windowPagesInUse, 4)
    XCTAssertEqual(host.mapped.count, 4)
    guard let second = host.pin(otherKoid, page: 0, pages: 2) else { return XCTFail("refused") }
    // No pin left, whatever else is free.
    XCTAssertEqual(host.refusal(koid, offset: 6 * page, length: page), PortRingPins.exhausted)
    XCTAssertEqual(host.pins.liveCount, 2)
    host.pins.release(first.pin)
    // Not before the worker drained.
    XCTAssertEqual(host.refusal(koid, offset: 6 * page, length: page), PortRingPins.exhausted)
    host.drain()
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<4))
    XCTAssertNotNil(host.pin(koid, page: 4, pages: 4))
    host.pins.release(second.pin)
  }

  func testAMappingThatFailsPartWayLeavesNothingBehind() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    let (koid, handle) = host.object()
    XCTAssertTrue(host.write(handle, pageBytes, 77))
    // The kernel has tables for three of the five pages.
    host.mapsLeft = 3
    XCTAssertEqual(
      host.refusal(koid, offset: 0, length: UInt64(5 * pageBytes)), PortRingPins.exhausted)
    XCTAssertTrue(host.mapped.isEmpty)
    XCTAssertEqual(host.events.last, .settle)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertEqual(host.read(handle, pageBytes), 77)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<5))
    // The range is not left marked as a port's.
    host.mapsLeft = nil
    guard let (bytes, _) = host.pin(koid, page: 0, pages: 5) else { return XCTFail("refused") }
    bytes.storeBytes(of: 78, toByteOffset: 4 * pageBytes, as: UInt64.self)
    XCTAssertEqual(host.read(handle, 4 * pageBytes), 78)
  }

  func testTheWindowIsWholeAgainAfterItsPinsLeftInAnyOrder() {
    let host = Harness(objects: 40, frames: 96, pins: 40, windowPages: 37, objectPages: 32)
    var tokens: [UInt64] = []
    // Fill the window with pins of one, two and three pages.
    var sizes = [1, 2, 3, 1, 2, 3, 3, 2, 1, 1, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]
    while let size = sizes.first {
      let (koid, _) = host.object()
      guard let made = host.pin(koid, page: 0, pages: size) else { break }
      tokens.append(made.pin)
      sizes.removeFirst()
    }
    XCTAssertGreaterThan(tokens.count, 8)
    let (large, handle) = host.object()
    XCTAssertEqual(
      host.refusal(large, offset: 0, length: UInt64(32 * pageBytes)), PortRingPins.exhausted)
    // Leave in an order that is neither the order of arrival nor its reverse.
    for at in stride(from: 0, to: tokens.count, by: 2) { host.pins.release(tokens[at]) }
    host.drain()
    for at in stride(from: 1, to: tokens.count, by: 2).reversed() { host.pins.release(tokens[at]) }
    host.drain()
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    // The largest block the window has is one piece again.
    guard let (bytes, _) = host.pin(large, page: 0, pages: 32) else { return XCTFail("refused") }
    bytes.storeBytes(of: 12, toByteOffset: 31 * pageBytes, as: UInt64.self)
    XCTAssertEqual(host.read(handle, 31 * pageBytes), 12)
    // And the pages beyond it are still usable.
    let (small, _) = host.object()
    XCTAssertNotNil(host.pin(small, page: 0, pages: 4))
  }

  func testATokenReleasedTwiceOrOfAnEarlierUseChangesNothing() {
    let host = Harness(objects: 4, frames: 32, pins: 1, windowPages: 16)
    let (koid, handle) = host.object()
    guard let first = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
    XCTAssertTrue(host.pins.release(first.pin))
    XCTAssertFalse(host.pins.release(first.pin))
    XCTAssertEqual(host.drain(), 1)
    XCTAssertFalse(host.pins.release(first.pin))
    XCTAssertEqual(host.drain(), 0)
    // The one slot is used again; the old token must not release the new pin.
    guard let second = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
    XCTAssertNotEqual(second.pin, first.pin)
    XCTAssertFalse(host.pins.release(first.pin))
    XCTAssertFalse(host.pins.release(0))
    XCTAssertFalse(host.pins.release(UInt64.max))
    XCTAssertFalse(host.pins.needsDrain)
    second.bytes.storeBytes(of: 4, toByteOffset: pageBytes, as: UInt64.self)
    XCTAssertEqual(host.read(handle, pageBytes), 4)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<2))
    XCTAssertTrue(host.pins.release(second.pin))
    XCTAssertEqual(host.drain(), 1)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<2))
  }

  /// Ports are destroyed on any processor while the memory worker drains:
  /// every release is unmapped and unpinned exactly once, whatever the
  /// interleaving.
  func testReleasesFromManyThreadsAreEachDrainedOnce() {
    let count = 1024
    let host = Harness(
      objects: count + 1, frames: count * 2, pins: count, windowPages: count * 2, objectPages: 2)
    host.recordsEvents = false
    var tokens: [UInt64] = []
    var handles: [MemoryObjectHandle] = []
    for _ in 0..<count {
      let (koid, handle) = host.object()
      handles.append(handle)
      guard let made = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
      tokens.append(made.pin)
    }
    let pins = host.pins!
    let threads = 8
    let finished = Atomic<Int>(0)
    let won = Atomic<Int>(0)
    let all = tokens
    for thread in 0..<threads {
      Thread.detachNewThread {
        // Each token is released by two threads; one of them wins.
        for at in stride(from: thread % (threads / 2), to: all.count, by: threads / 2) {
          if pins.release(all[at]) { won.add(1, ordering: .relaxed) }
        }
        finished.add(1, ordering: .relaxed)
      }
    }
    var drained = 0
    while finished.load(ordering: .relaxed) < threads || host.pins.needsDrain {
      drained += host.drain()
    }
    XCTAssertEqual(drained, count)
    XCTAssertEqual(won.load(ordering: .relaxed), count)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertTrue(host.mapped.isEmpty)
    for handle in handles { XCTAssertTrue(host.memory.destroyObject(handle)) }
  }

  /// A bounded drain splits exactly that many entries off the released list.
  /// Entries outside the batch remain mapped and pinned, while the batch still
  /// unmaps every one of its own translations before the one settlement and
  /// before any frame is unpinned.
  func testBoundedDrainLeavesTheRestPinnedAndSettlesBeforeUnpinning() {
    let count = 4
    let host = Harness(objects: count * 2, frames: 32, pins: count, windowPages: 16, objectPages: 2)
    var tokens: [UInt64] = []
    var handles: [MemoryObjectHandle] = []
    for _ in 0..<count {
      let (koid, handle) = host.object()
      handles.append(handle)
      guard let made = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
      tokens.append(made.pin)
      XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<2))
    }
    for token in tokens { XCTAssertTrue(host.pins.release(token)) }
    host.events.removeAll()

    let first = host.pins.drain(memory: host.memory, limit: 2)
    XCTAssertEqual(first, PortRingDrainBatch(pins: 2, pages: 4, remaining: true))
    XCTAssertEqual(host.pins.liveCount, 2)
    XCTAssertEqual(host.pins.windowPagesInUse, 4)
    XCTAssertTrue(host.pins.needsDrain)
    // Releases stack newest first: the first batch is tokens 3 and 2, while
    // tokens 1 and 0 are the entries left mapped and pinned outside it.
    XCTAssertFalse(host.memory.objects.decommit(handles[0], pageRange: 0..<2))
    XCTAssertFalse(host.memory.objects.decommit(handles[1], pageRange: 0..<2))
    XCTAssertTrue(host.memory.objects.decommit(handles[2], pageRange: 0..<2))
    XCTAssertTrue(host.memory.objects.decommit(handles[3], pageRange: 0..<2))
    guard let settle = host.events.firstIndex(of: .settle) else { return XCTFail("no settlement") }
    XCTAssertEqual(settle, 2)
    XCTAssertEqual(host.events.prefix(settle).count, 2)
    for event in host.events.prefix(settle) {
      guard case .unmap = event else { return XCTFail("a batch unpin preceded settlement") }
    }

    let empty = host.pins.drain(memory: host.memory, limit: 0)
    XCTAssertEqual(empty, PortRingDrainBatch(pins: 0, pages: 0, remaining: true))
    XCTAssertEqual(host.pins.liveCount, 2)
    let second = host.pins.drain(memory: host.memory, limit: 1)
    XCTAssertEqual(second, PortRingDrainBatch(pins: 1, pages: 2, remaining: true))
    XCTAssertEqual(host.pins.liveCount, 1)
    let last = host.pins.drain(memory: host.memory, limit: 8)
    XCTAssertEqual(last, PortRingDrainBatch(pins: 1, pages: 2, remaining: false))
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertTrue(host.memory.objects.decommit(handles[0], pageRange: 0..<2))
    XCTAssertTrue(host.memory.objects.decommit(handles[1], pageRange: 0..<2))
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertTrue(host.mapped.isEmpty)
    for handle in handles { XCTAssertTrue(host.memory.destroyObject(handle)) }

    // Every drained slot can be used again, and the stale tokens still cannot
    // release those new uses.
    for token in tokens { XCTAssertFalse(host.pins.release(token)) }
    for _ in 0..<count {
      let fresh = host.object()
      XCTAssertNotNil(host.pin(fresh.koid, page: 0, pages: 2))
    }
  }

  /// Page budgets are enforced before admission rather than merely accounted
  /// afterwards: a batch stops before the first entry that would exceed the
  /// remaining page budget. The one exception is progress of the first entry
  /// itself, so a ring larger than the budget is expensive but never
  /// undrainable.
  func testBoundedDrainAdmitsEntriesWithinThePageBudget() {
    let host = Harness(objects: 3, frames: 32, pins: 3, windowPages: 16, objectPages: 4)
    let oneObject = host.object()
    let twoObject = host.object()
    let fourObject = host.object()
    guard let one = host.pin(oneObject.koid, page: 0, pages: 1),
      let two = host.pin(twoObject.koid, page: 0, pages: 2),
      let four = host.pin(fourObject.koid, page: 0, pages: 4)
    else { return XCTFail("refused") }
    // Newest first: four, then two, then one.
    XCTAssertTrue(host.pins.release(one.pin))
    XCTAssertTrue(host.pins.release(two.pin))
    XCTAssertTrue(host.pins.release(four.pin))

    let empty = host.pins.drain(memory: host.memory, pinLimit: 3, pageLimit: 0)
    XCTAssertEqual(empty, PortRingDrainBatch(pins: 0, pages: 0, remaining: true))
    let first = host.pins.drain(memory: host.memory, pinLimit: 3, pageLimit: 5)
    XCTAssertEqual(first, PortRingDrainBatch(pins: 1, pages: 4, remaining: true))
    XCTAssertFalse(host.memory.objects.decommit(oneObject.handle, pageRange: 0..<1))
    XCTAssertFalse(host.memory.objects.decommit(twoObject.handle, pageRange: 0..<2))
    XCTAssertTrue(host.memory.objects.decommit(fourObject.handle, pageRange: 0..<4))

    let second = host.pins.drain(memory: host.memory, pinLimit: 3, pageLimit: 5)
    XCTAssertEqual(second, PortRingDrainBatch(pins: 2, pages: 3, remaining: false))
    XCTAssertTrue(host.memory.objects.decommit(oneObject.handle, pageRange: 0..<1))
    XCTAssertTrue(host.memory.objects.decommit(twoObject.handle, pageRange: 0..<2))
    XCTAssertFalse(host.pins.needsDrain)
  }

  func testAFirstRingLargerThanThePageBudgetStillDrainsOnce() {
    let host = Harness(objects: 1, frames: 16, pins: 1, windowPages: 8, objectPages: 4)
    let object = host.object()
    guard let large = host.pin(object.koid, page: 0, pages: 4) else { return XCTFail("refused") }
    XCTAssertTrue(host.pins.release(large.pin))
    let batch = host.pins.drain(memory: host.memory, pinLimit: 1, pageLimit: 1)
    XCTAssertEqual(batch, PortRingDrainBatch(pins: 1, pages: 4, remaining: false))
    XCTAssertTrue(host.memory.objects.decommit(object.handle, pageRange: 0..<4))
    XCTAssertFalse(host.pins.needsDrain)
  }

  /// `MemoryPortRings.drainPass` spends exactly its pin budget. It enters the
  /// memory serialization once for one contiguous batch, reports exact page
  /// work, and leaves the rest pending rather than letting a destruction
  /// burst monopolize the memory worker.
  func testDrainPassSpendsItsBudgetAndReportsExactWork() {
    let count = 5
    let host = Harness(objects: count, frames: 32, pins: count, windowPages: 16, objectPages: 2)
    var tokens: [UInt64] = []
    for _ in 0..<count {
      let (koid, _) = host.object()
      guard let made = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
      tokens.append(made.pin)
    }
    let gate = Gate(host: host)
    let rings = MemoryPortRings(pins: host.pins, gate: gate)
    for token in tokens { rings.unpin(token) }
    XCTAssertEqual(gate.woken.load(ordering: .relaxed), count)
    let enteredBefore = gate.entered.load(ordering: .relaxed)

    let rest = rings.drainPass(pinBudget: 0)
    XCTAssertEqual(rest, PortRingDrainPass(pins: 0, pages: 0, batches: 0, pending: true))
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), enteredBefore)
    let noBudget = rings.drainBatch(pinLimit: 0, pageLimit: 8)
    XCTAssertEqual(noBudget, PortRingDrainBatch(pins: 0, pages: 0, remaining: true))
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), enteredBefore)
    let first = rings.drainPass(pinBudget: 2)
    XCTAssertEqual(first, PortRingDrainPass(pins: 2, pages: 4, batches: 1, pending: true))
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), enteredBefore + 1)
    XCTAssertEqual(host.pins.liveCount, 3)
    let second = rings.drainPass(pinBudget: 3)
    XCTAssertEqual(second, PortRingDrainPass(pins: 3, pages: 6, batches: 1, pending: false))
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), enteredBefore + 2)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertTrue(host.mapped.isEmpty)
  }

  /// The pass's page budget is a real stop condition: once it is spent the
  /// worker yields even when its pin budget and released backlog remain, and
  /// the next pass resumes the still-mapped, still-pinned remainder.
  func testDrainPassStopsWhenItsPageBudgetIsSpent() {
    let count = 3
    let host = Harness(objects: count, frames: 16, pins: count, windowPages: 8, objectPages: 2)
    var tokens: [UInt64] = []
    for _ in 0..<count {
      let object = host.object()
      guard let made = host.pin(object.koid, page: 0, pages: 2) else { return XCTFail("refused") }
      tokens.append(made.pin)
    }
    let gate = Gate(host: host)
    let rings = MemoryPortRings(pins: host.pins, gate: gate)
    for token in tokens { rings.unpin(token) }

    let first = rings.drainPass(pinBudget: 8, pageBudget: 4)
    XCTAssertEqual(first, PortRingDrainPass(pins: 2, pages: 4, batches: 1, pending: true))
    XCTAssertEqual(host.pins.liveCount, 1)
    XCTAssertTrue(rings.needsDrain)
    let second = rings.drainPass(pinBudget: 8, pageBudget: 4)
    XCTAssertEqual(second, PortRingDrainPass(pins: 1, pages: 2, batches: 1, pending: false))
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertFalse(rings.needsDrain)
  }

  /// A release that completes while one batch is settling is not squeezed
  /// into that batch after its translation ordering was fixed. The pass
  /// observes it afterwards and drains it as a second serialized batch, so
  /// each batch keeps the rule that every unmap precedes the settlement that
  /// precedes its unpins.
  func testDrainPassTakesAReleaseArrivingDuringSettleAsAnotherBatch() {
    let host = Harness(objects: 2, frames: 16, pins: 2, windowPages: 8, objectPages: 2)
    let firstObject = host.object()
    let secondObject = host.object()
    guard let first = host.pin(firstObject.koid, page: 0, pages: 2),
      let second = host.pin(secondObject.koid, page: 0, pages: 2)
    else { return XCTFail("refused") }
    let gate = Gate(host: host)
    let rings = MemoryPortRings(pins: host.pins, gate: gate)
    rings.unpin(first.pin)
    var releasedInSettle = false
    host.onSettle = {
      guard !releasedInSettle else { return }
      releasedInSettle = true
      rings.unpin(second.pin)
    }

    let pass = rings.drainPass(pinBudget: 4)
    XCTAssertTrue(releasedInSettle)
    XCTAssertEqual(pass, PortRingDrainPass(pins: 2, pages: 4, batches: 2, pending: false))
    XCTAssertEqual(gate.woken.load(ordering: .relaxed), 2)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertTrue(host.mapped.isEmpty)
    host.onSettle = nil
  }

  /// Bounded passes preserve exactly-once draining under concurrent releases:
  /// a batch is split off atomically, no winner's release is left behind by a
  /// full pass budget, and stale second releases still change nothing.
  func testBoundedPassesDrainConcurrentReleasesExactlyOnce() {
    let count = 96
    let host = Harness(
      objects: count, frames: count * 2, pins: count, windowPages: count * 2, objectPages: 2)
    host.recordsEvents = false
    var tokens: [UInt64] = []
    for _ in 0..<count {
      let (koid, _) = host.object()
      guard let made = host.pin(koid, page: 0, pages: 2) else { return XCTFail("refused") }
      tokens.append(made.pin)
    }
    let gate = Gate(host: host)
    let rings = MemoryPortRings(pins: host.pins, gate: gate)
    let threads = 4
    let finished = Atomic<Int>(0)
    let all = tokens
    for thread in 0..<threads {
      Thread.detachNewThread {
        for at in stride(from: thread, to: all.count, by: threads) {
          rings.unpin(all[at])
          // A second release of the same token must be the losing edge.
          rings.unpin(all[at])
        }
        finished.add(1, ordering: .relaxed)
      }
    }
    var drained = 0
    var pages = 0
    var batches = 0
    while finished.load(ordering: .relaxed) < threads || rings.needsDrain {
      let pass = rings.drainPass(pinBudget: 3)
      drained += pass.pins
      pages += pass.pages
      batches += pass.batches
      if pass.pins == 0, finished.load(ordering: .relaxed) == threads, !rings.needsDrain { break }
    }
    XCTAssertEqual(drained, count)
    XCTAssertEqual(pages, count * 2)
    XCTAssertGreaterThanOrEqual(batches, (count + 2) / 3)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertEqual(host.pins.windowPagesInUse, 0)
    XCTAssertTrue(host.mapped.isEmpty)
  }

  func testAMachinesTwoCallsReachThePinsThroughTheGate() {
    let host = Harness(objects: 4, frames: 32, pins: 4, windowPages: 16)
    // The Memory object as the object layer has it: a header with its koid.
    let koids = KoidSource()
    let header = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    defer { header.deallocate() }
    header.initialize(
      to: ObjectHeader(
        source: koids, ownerJob: 1, kind: TarwinKind.memory,
        maximumRights: TarwinRights.read | TarwinRights.write)!)
    let (_, handle) = host.object(koid: header.pointee.koid)
    let gate = Gate(host: host)
    let rings = MemoryPortRings(pins: host.pins, gate: gate)
    let made = rings.pin(
      memory: UnsafePointer(header), offset: UInt64(pageBytes), length: UInt64(3 * pageBytes))
    guard case .pinned(let bytes, let pin) = made else { return XCTFail("refused") }
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), 1)
    bytes.storeBytes(of: 21, toByteOffset: 0, as: UInt64.self)
    XCTAssertEqual(host.read(handle, pageBytes), 21)
    // The worker is woken once for the release, and not for a stale token.
    XCTAssertFalse(rings.needsDrain)
    rings.unpin(pin)
    rings.unpin(pin)
    XCTAssertTrue(rings.needsDrain)
    XCTAssertEqual(gate.woken.load(ordering: .relaxed), 1)
    XCTAssertEqual(rings.drain(), 1)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), 2)

    // A later pin of the same range is a new use of the table: its release
    // wakes the worker again and drains independently of the first use.
    let remade = rings.pin(
      memory: UnsafePointer(header), offset: UInt64(pageBytes), length: UInt64(3 * pageBytes))
    guard case .pinned(_, let secondPin) = remade else { return XCTFail("refused") }
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), 3)
    rings.unpin(pin)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(gate.woken.load(ordering: .relaxed), 1)
    rings.unpin(secondPin)
    XCTAssertTrue(rings.needsDrain)
    XCTAssertEqual(gate.woken.load(ordering: .relaxed), 2)
    XCTAssertEqual(rings.drain(), 1)
    XCTAssertFalse(rings.needsDrain)
    XCTAssertEqual(gate.entered.load(ordering: .relaxed), 4)
    XCTAssertTrue(host.memory.destroyObject(handle))
  }
}
