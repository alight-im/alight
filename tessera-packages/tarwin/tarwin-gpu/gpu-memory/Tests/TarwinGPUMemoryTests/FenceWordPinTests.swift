import Synchronization
import TarwinGPUKernel
import TarwinGPUMemory
import TarwinMM
import XCTest

/// Tarwin §22.2: a fence's value is "a 64-bit value in memory visible to CPUs
/// and devices". These tests hold the pin to that over the real memory
/// manager: the kernel's word is the object's word, and stays so.
final class FenceWordPinTests: XCTestCase {
  func testThePinnedWordIsTheWordTheObjectsMappingsRead() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    XCTAssertTrue(host.write(handle, pageBytes + 24, 7))
    guard let (word, _) = host.pin(koid, UInt64(pageBytes + 24)) else { return XCTFail("refused") }
    // What the object held before the pin is the fence's first value.
    XCTAssertEqual(word.pointee.load(ordering: .relaxed), 7)
    // The kernel's signal is what a client's mapping reads.
    word.pointee.store(0x1122_3344_5566_7788, ordering: .relaxed)
    XCTAssertEqual(host.read(handle, pageBytes + 24), 0x1122_3344_5566_7788)
    // The neighbouring words of the page are not the fence's.
    XCTAssertEqual(host.read(handle, pageBytes + 16), 0)
    XCTAssertEqual(host.read(handle, pageBytes + 32), 0)
  }

  func testAWordOfAPageNeverTouchedIsCommittedAndZero() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    guard let (word, _) = host.pin(koid, 8) else { return XCTFail("refused") }
    XCTAssertEqual(word.pointee.load(ordering: .relaxed), 0)
    word.pointee.store(5, ordering: .relaxed)
    XCTAssertEqual(host.read(handle, 8), 5)
  }

  func testThePageCannotLeaveWhileItIsPinned() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    guard let (word, pin) = host.pin(koid, 0) else { return XCTFail("refused") }
    word.pointee.store(9, ordering: .relaxed)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<1))
    XCTAssertFalse(host.memory.destroyObject(handle))
    XCTAssertEqual(host.read(handle, 0), 9)
    // A release alone does not touch the memory manager: the page is still
    // pinned until the worker drains.
    host.pins.release(pin)
    XCTAssertTrue(host.pins.needsDrain)
    XCTAssertFalse(host.memory.destroyObject(handle))
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertTrue(host.memory.destroyObject(handle))
  }

  func testAnObjectRetiredWhileAFenceLivesIsDestroyedAfterTheDrain() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    guard let (word, pin) = host.pin(koid, 0) else { return XCTFail("refused") }
    // The last handle of the Memory object closes; the fence still signals.
    host.memory.retireBinding(koid)
    var destroyed = 0
    host.memory.reclaimRetiredBindings {
      let done = host.memory.destroyObject($0)
      if done { destroyed += 1 }
      return done
    }
    XCTAssertEqual(destroyed, 0)
    word.pointee.store(3, ordering: .relaxed)
    XCTAssertEqual(host.read(handle, 0), 3)
    host.pins.release(pin)
    host.pins.drain(memory: host.memory)
    host.memory.reclaimRetiredBindings {
      let done = host.memory.destroyObject($0)
      if done { destroyed += 1 }
      return done
    }
    XCTAssertEqual(destroyed, 1)
    XCTAssertNil(host.memory.object(forKoid: koid))
  }

  func testAFrameSharedWithACloneIsCopiedSoTheFenceIsTheObjectsAlone() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    XCTAssertTrue(host.write(handle, 0, 40))
    guard let clone = host.memory.objects.clone(handle) else { return XCTFail("no clone") }
    guard let (word, _) = host.pin(koid, 0) else { return XCTFail("refused") }
    XCTAssertEqual(word.pointee.load(ordering: .relaxed), 40)
    word.pointee.store(41, ordering: .relaxed)
    XCTAssertEqual(host.read(handle, 0), 41)
    XCTAssertEqual(host.read(clone, 0), 40)
  }

  func testTwoFencesOfOnePageShareItAndEachHoldsIt() {
    let host = Harness(objects: 4, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    guard let first = host.pin(koid, 0), let second = host.pin(koid, 8) else {
      return XCTFail("refused")
    }
    XCTAssertEqual(second.word, first.word + 1)
    host.pins.release(first.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<1))
    second.word.pointee.store(2, ordering: .relaxed)
    XCTAssertEqual(host.read(handle, 8), 2)
    host.pins.release(second.pin)
    host.pins.drain(memory: host.memory)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<1))
  }

  func testWordsAFenceMayNotUseAreRefusedAndLeaveNothingPinned() {
    let host = Harness(objects: 6, frames: 16, pins: 4)
    let (koid, handle) = host.object()
    let end = UInt64(host.objectPages * pageBytes)
    XCTAssertEqual(host.refusal(koid, 4), FenceWordPins.invalid)
    XCTAssertEqual(host.refusal(koid, end), FenceWordPins.invalid)
    XCTAssertEqual(host.refusal(koid, UInt64.max - 7), FenceWordPins.invalid)
    XCTAssertEqual(host.refusal(koid + 100, 0), FenceWordPins.invalid)
    let (sealedKoid, sealed) = host.object()
    XCTAssertTrue(host.memory.objects.seal(sealed))
    XCTAssertEqual(host.refusal(sealedKoid, 0), FenceWordPins.invalid)
    // File backing is not fence memory even when its hole could be made
    // resident: the pager, not the object alone, owns those bytes. This
    // applies equally to a copy-on-write clone that still names the file.
    let fileKoid = UInt64(0x7100)
    guard let file = host.memory.objects.create(
      kind: .file, pages: host.objectPages,
      fileObject: 0x51, fileSize: UInt64(host.objectPages * pageBytes))
    else { return XCTFail("no file object") }
    XCTAssertTrue(host.memory.bind(koid: fileKoid, object: file, options: 0))
    XCTAssertEqual(host.refusal(fileKoid, 0), FenceWordPins.invalid)
    guard let fileClone = host.memory.objects.clone(file) else { return XCTFail("no file clone") }
    let cloneKoid = fileKoid + 1
    XCTAssertTrue(host.memory.bind(koid: cloneKoid, object: fileClone, options: 0))
    XCTAssertEqual(host.refusal(cloneKoid, 0), FenceWordPins.invalid)
    // A shared window has no file metadata of its own; its authority is the
    // backing object it writes through to. That indirection must not launder
    // pager-owned bytes into fence memory.
    guard let fileView = host.memory.objects.sliceShared(
      file, offset: 1, count: host.objectPages - 1)
    else { return XCTFail("no shared file window") }
    let fileViewKoid = fileKoid + 2
    XCTAssertTrue(host.memory.bind(koid: fileViewKoid, object: fileView, options: 0))
    XCTAssertEqual(host.refusal(fileViewKoid, 0), FenceWordPins.invalid)
    XCTAssertEqual(host.pins.liveCount, 0)
    XCTAssertTrue(host.memory.destroyObject(handle))
    XCTAssertTrue(host.memory.destroyObject(sealed))
    XCTAssertTrue(host.memory.destroyObject(fileView))
    XCTAssertTrue(host.memory.destroyObject(fileClone))
    XCTAssertTrue(host.memory.destroyObject(file))
  }

  func testContiguousRAMMayBackAFenceButPhysicalDeviceMemoryMayNot() {
    let host = Harness(
      objects: 8, frames: 24, pins: 2,
      contiguousPages: 0..<4, physicalPages: 4..<8)
    let (contiguousKoid, contiguous) = host.object(kind: .contiguous)
    guard let contiguousView = host.memory.objects.sliceShared(
      contiguous, offset: 1, count: host.objectPages - 1)
    else { return XCTFail("no shared contiguous window") }
    let contiguousViewKoid = contiguousKoid + 0x100
    XCTAssertTrue(host.memory.bind(koid: contiguousViewKoid, object: contiguousView, options: 0))

    guard let pinned = host.pin(contiguousKoid, 0) else {
      return XCTFail("DMA-contiguous RAM was refused")
    }
    pinned.word.pointee.store(17, ordering: .relaxed)
    XCTAssertEqual(host.read(contiguous, 0), 17)
    host.pins.release(pinned.pin)
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)

    // A shared window of ordinary DMA-contiguous RAM remains RAM: resolving
    // the backing for the refusal rule does not reject the view itself.
    guard let viewPinned = host.pin(contiguousViewKoid, 8) else {
      return XCTFail("a shared contiguous RAM window was refused")
    }
    viewPinned.word.pointee.store(19, ordering: .relaxed)
    XCTAssertEqual(host.read(contiguous, pageBytes + 8), 19)
    XCTAssertEqual(host.read(contiguousView, 8), 19)
    host.pins.release(viewPinned.pin)
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertTrue(host.memory.destroyObject(contiguousView))
    XCTAssertTrue(host.memory.destroyObject(contiguous))

    for (firstPage, use) in [(4, PhysicalMemoryUse.mmioRange), (6, .firmwareTable)] {
      guard let physical = host.memory.objects.create(
        kind: .physical, pages: host.objectPages,
        physicalBase: UInt64(firstPage * pageBytes), physicalUse: use)
      else { return XCTFail("no physical object") }
      let koid = UInt64(0x7200 + firstPage)
      XCTAssertTrue(host.memory.bind(koid: koid, object: physical, options: 0))
      XCTAssertEqual(host.refusal(koid, 0), FenceWordPins.invalid)

      // MMIO was already refused through the shared-backing device-memory
      // query; firmware memory needs the same backing resolution so a window
      // cannot hide its `PhysicalMemoryUse` in the view's empty metadata.
      guard let physicalView = host.memory.objects.sliceShared(
        physical, offset: 1, count: host.objectPages - 1)
      else { return XCTFail("no shared physical window") }
      let viewKoid = koid + 1
      XCTAssertTrue(host.memory.bind(koid: viewKoid, object: physicalView, options: 0))
      XCTAssertEqual(host.refusal(viewKoid, 0), FenceWordPins.invalid)
      XCTAssertTrue(host.memory.destroyObject(physicalView))
      XCTAssertTrue(host.memory.destroyObject(physical))
    }
    XCTAssertEqual(host.pins.liveCount, 0)
  }

  func testNoFreePinOrFrameIsExhaustionAndIsUndoneByARelease() {
    // Two pins, and frames for one page only.
    let host = Harness(objects: 4, frames: 1, pins: 2)
    let (koid, _) = host.object()
    guard let first = host.pin(koid, 0) else { return XCTFail("refused") }
    XCTAssertEqual(host.refusal(koid, UInt64(pageBytes)), FenceWordPins.exhausted)
    guard let second = host.pin(koid, 16) else { return XCTFail("refused") }
    XCTAssertEqual(host.refusal(koid, 24), FenceWordPins.exhausted)
    XCTAssertEqual(host.pins.liveCount, 2)
    host.pins.release(first.pin)
    // Not before the worker drained.
    XCTAssertEqual(host.refusal(koid, 24), FenceWordPins.exhausted)
    host.pins.drain(memory: host.memory)
    XCTAssertNotNil(host.pin(koid, 24))
    host.pins.release(second.pin)
  }

  func testATokenReleasedTwiceOrOfAnEarlierUseChangesNothing() {
    let host = Harness(objects: 4, frames: 16, pins: 1)
    let (koid, handle) = host.object()
    guard let first = host.pin(koid, 0) else { return XCTFail("refused") }
    host.pins.release(first.pin)
    host.pins.release(first.pin)
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    host.pins.release(first.pin)
    XCTAssertEqual(host.pins.drain(memory: host.memory), 0)
    // The one slot is used again; the old token must not release the new pin.
    guard let second = host.pin(koid, 0) else { return XCTFail("refused") }
    XCTAssertNotEqual(second.pin, first.pin)
    host.pins.release(first.pin)
    host.pins.release(0)
    host.pins.release(UInt64.max)
    XCTAssertFalse(host.pins.needsDrain)
    XCTAssertFalse(host.memory.objects.decommit(handle, pageRange: 0..<1))
    host.pins.release(second.pin)
    XCTAssertEqual(host.pins.drain(memory: host.memory), 1)
    XCTAssertTrue(host.memory.objects.decommit(handle, pageRange: 0..<1))
  }

  /// Fences are destroyed on any processor while the memory worker drains:
  /// every release is unpinned exactly once, whatever the interleaving.
  func testReleasesFromManyThreadsAreEachDrainedOnce() {
    let count = 2048
    let host = Harness(objects: count / 2 + 1, frames: count, pins: count, objectPages: 2)
    var tokens: [UInt64] = []
    var handles: [MemoryObjectHandle] = []
    for _ in 0..<count / 2 {
      let (koid, handle) = host.object()
      handles.append(handle)
      for page in 0..<2 {
        guard let made = host.pin(koid, UInt64(page * pageBytes)) else { return XCTFail("refused") }
        tokens.append(made.pin)
      }
    }
    let pins = host.pins
    let threads = 8
    let finished = Atomic<Int>(0)
    let all = tokens
    for thread in 0..<threads {
      Thread.detachNewThread {
        // Each token is released by two threads; one of them wins.
        for at in stride(from: thread % (threads / 2), to: all.count, by: threads / 2) {
          pins.release(all[at])
        }
        finished.add(1, ordering: .relaxed)
      }
    }
    var drained = 0
    while finished.load(ordering: .relaxed) < threads || host.pins.needsDrain {
      drained += host.pins.drain(memory: host.memory)
    }
    XCTAssertEqual(drained, count)
    XCTAssertEqual(host.pins.liveCount, 0)
    for handle in handles { XCTAssertTrue(host.memory.destroyObject(handle)) }
  }
}
