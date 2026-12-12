import Foundation
import TarwinABI
import TarwinMM
import TarwinMemoryKernel
import TarwinObject
import TarwinSyscall
import XCTest

final class MemorySpaceTests: XCTestCase {
  private let base: UInt64 = 0x800_0040_0000

  private func objectHandle(
    _ host: Host, _ client: inout Client, _ handle: UInt64
  ) -> MemoryObjectHandle? {
    var koid: UInt64 = 0
    _ = client.calls.withObject(named: handle, need: 0) { header in
      koid = header.pointee.koid
    }
    guard koid != 0 else { return nil }
    return host.composition.pointee.object(forKoid: koid)
  }

  /// Channel page capture uses the memory context outside the Memory
  /// provider, so the context itself must derive the same current-CPU first
  /// touch node that the provider installs for a synchronous call.
  func testMemoryContextAnswersTheCallingProcessorsMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    let local = Client(host, cpu: 0)
    let remote = Client(host, cpu: 7)
    XCTAssertEqual(
      KernelMemoryContext(calls: local.calls, space: UnsafePointer(host.memory))?
        .firstTouchMemoryNode(), 0)
    XCTAssertEqual(
      KernelMemoryContext(calls: remote.calls, space: UnsafePointer(host.memory))?
        .firstTouchMemoryNode(), 1)
  }

  func testMemoryObjectWriteUsesTheCallingProcessorsMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    var local = Client(host, cpu: 0)
    var remote = Client(host, cpu: 7)
    let localHandle = local.create(pages: 1).first
    let remoteHandle = remote.create(pages: 1).first
    XCTAssertNotEqual(localHandle, 0)
    XCTAssertNotEqual(remoteHandle, 0)
    XCTAssertEqual(local.write(localHandle, [1]), 0)
    XCTAssertEqual(remote.write(remoteHandle, [2]), 0)

    guard let localObject = objectHandle(host, &local, localHandle),
      let remoteObject = objectHandle(host, &remote, remoteHandle),
      case .frame(let localFrame)? = host.composition.pointee.objects.translationFrame(
        localObject, page: 0)?.location,
      case .frame(let remoteFrame)? = host.composition.pointee.objects.translationFrame(
        remoteObject, page: 0)?.location
    else {
      XCTFail("written memory objects did not have resident backing")
      return
    }
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(localFrame), 0)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(remoteFrame), 1)
  }

  func testLegacyPageFaultAllocatesInTheFaultingMemoryNode() {
    let host = Host(pages: 32, twoMemoryNodes: true)
    var client = Client(host)
    let object = client.create(pages: 1).first
    XCTAssertEqual(client.map(object, pages: 1, at: base).status, 0)

    XCTAssertEqual(
      host.fault(client.process, base, .write, preferredNode: 1), .resume)

    guard let leaf = host.translation(client.process, base) else {
      return XCTFail("the legacy fault did not publish the faulting page")
    }
    let frame = Int((leaf.physical - Host.frameBase) / Host.pageSize)
    XCTAssertEqual(host.composition.pointee.objects.frameMemoryNode(frame), 1)
  }

  func testAnObjectKeepsWhatWasWrittenThroughItsHandle() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 2)
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(client.write(made.first, offset: 4096, [7, 11, 13]), 0)
    XCTAssertEqual(client.read(made.first, offset: 4096, count: 3), [7, 11, 13])
    XCTAssertEqual(client.read(made.first, count: 3), [0, 0, 0])
    // Past the object's end nothing is read.
    XCTAssertNil(client.read(made.first, offset: 2 * 4096, count: 1))
  }

  func testAHandleOfAnotherProcessNamesTheSameObject() {
    let host = Host()
    var first = Client(host)
    var second = Client(host)
    let made = first.create(pages: 1).first
    let shared = second.receive(made, from: &first)
    XCTAssertNotEqual(shared, 0)
    XCTAssertEqual(first.write(made, [42]), 0)
    XCTAssertEqual(second.read(shared, count: 1), [42])
    // The object lives while either handle does.
    first.close(made)
    host.tick()
    XCTAssertEqual(second.read(shared, count: 1), [42])
  }

  func testClosingTheLastHandleFreesTheObject() {
    let host = Host(objects: 4, pages: 8, pagesPerObject: 2)
    var client = Client(host)
    var names: [UInt64] = []
    while true {
      let made = client.create(pages: 2)
      guard made.status == 0 else { break }
      names.append(made.first)
    }
    XCTAssertFalse(names.isEmpty)
    XCTAssertNotEqual(client.create(pages: 2).status, 0)
    for name in names { client.close(name) }
    // Every object's worth of room is back, round after round: the header
    // slots return through the read epoch as well as the pages.
    for _ in 0..<12 {
      host.tick()
      var again: [UInt64] = []
      for _ in names {
        let made = client.create(pages: 2)
        XCTAssertEqual(made.status, 0)
        again.append(made.first)
      }
      for name in again { client.close(name) }
    }
    host.tick()
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
    XCTAssertEqual(host.destroyedElsewhere, 0)
  }

  func testAMappingKeepsTheObjectAfterItsHandleIsClosed() {
    let host = Host(objects: 1, pages: 4, pagesPerObject: 4)
    var client = Client(host)
    let made = client.create(pages: 4).first
    let mapped = client.map(made, pages: 4, at: 0x800_0040_0000)
    XCTAssertEqual(mapped.status, 0)
    XCTAssertEqual(mapped.first, 0x800_0040_0000)
    client.close(made)
    host.tick()
    // The mapping still holds the object, and there is room for one.
    XCTAssertNotEqual(client.create(pages: 4).status, 0)
    XCTAssertEqual(client.unmap(0x800_0040_0000, pages: 4), 0)
    host.tick()
    XCTAssertEqual(client.create(pages: 4).status, 0)
  }

  func testAnAddressRangeIsMappedOnce() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 2).first
    XCTAssertEqual(client.map(made, pages: 2, at: 0x800_0040_0000).first, 0x800_0040_0000)
    // What is asked for over a mapping goes above it.
    let second = client.map(made, pages: 1, at: 0x800_0040_1000)
    XCTAssertEqual(second.status, 0)
    XCTAssertGreaterThanOrEqual(second.first, 0x800_0040_2000)
    // The same address in another process is that process's own.
    var other = Client(host)
    let shared = other.receive(made, from: &client)
    XCTAssertEqual(other.map(shared, pages: 2, at: 0x800_0040_0000).first, 0x800_0040_0000)
  }

  func testAnObjectDoesNotShrinkUnderAnotherProcesssMapping() {
    let host = Host()
    var owner = Client(host)
    var other = Client(host)
    let made = owner.create(pages: 4, options: MemoryCallConstants.optionResizable).first
    let shared = other.receive(made, from: &owner)
    // Only the other process maps the tail.
    XCTAssertEqual(other.map(shared, from: 2, pages: 2, at: 0x800_0080_0000).status, 0)
    XCTAssertNotEqual(owner.resize(made, pages: 2), 0)
    XCTAssertEqual(owner.resize(made, pages: 4), 0)
    // A mapping of the part that stays does not hold the tail.
    XCTAssertEqual(owner.map(made, pages: 2, at: 0x800_0040_0000).status, 0)
    XCTAssertEqual(other.unmap(0x800_0080_0000, pages: 1), 0)
    XCTAssertNotEqual(owner.resize(made, pages: 2), 0)
    XCTAssertEqual(other.unmap(0x800_0080_1000, pages: 1), 0)
    XCTAssertEqual(owner.resize(made, pages: 2), 0)
    XCTAssertNil(owner.read(made, offset: 2 * 4096, count: 1))
  }

  func testAnEndedProcesssMappingsNoLongerHoldAnything() {
    let host = Host(objects: 2, pages: 4, pagesPerObject: 4)
    var owner = Client(host)
    var gone = Client(host)
    let made = owner.create(pages: 4, options: MemoryCallConstants.optionResizable).first
    let shared = gone.receive(made, from: &owner)
    XCTAssertEqual(gone.map(shared, pages: 4, at: 0x800_0040_0000).status, 0)
    gone.close(shared)
    XCTAssertNotEqual(owner.resize(made, pages: 1), 0)
    let before = host.memory.pointee.addressSpaceCount
    gone.exit()
    host.tick()
    XCTAssertEqual(host.memory.pointee.addressSpaceCount, before - 1)
    XCTAssertEqual(host.releasedCount, 1)
    XCTAssertEqual(owner.resize(made, pages: 1), 0)
    // And when the owner's handle goes too, the pages are free.
    owner.close(made)
    host.tick()
    XCTAssertEqual(owner.create(pages: 4).status, 0)
  }

  func testAnObjectOnlyAnEndedProcessMappedIsFreed() {
    let host = Host(objects: 2, pages: 4, pagesPerObject: 4)
    var gone = Client(host)
    var other = Client(host)
    let made = gone.create(pages: 4).first
    XCTAssertEqual(gone.map(made, pages: 4, at: 0x800_0040_0000).status, 0)
    // A private view owns a copy-on-write clone no handle names.
    XCTAssertEqual(
      gone.map(made, pages: 4, at: 0x800_0080_0000, options: MemoryCallConstants.mapPrivate).status, 0)
    gone.close(made)
    host.tick()
    XCTAssertNotEqual(other.create(pages: 4).status, 0)
    gone.exit()
    host.tick()
    XCTAssertEqual(other.create(pages: 4).status, 0)
  }

  func testTheNameOfAnEndedAddressSpaceResolvesToNothing() {
    let host = Host(processes: 2)
    var gone = Client(host)
    let made = gone.create(pages: 1).first
    gone.exit()
    host.tick()
    // The slot has a new tenant; the old name does not reach it.
    var next = Client(host)
    let mine = next.create(pages: 1).first
    XCTAssertEqual(next.map(mine, pages: 1, at: 0x800_0040_0000).status, 0)
    XCTAssertNotEqual(gone.map(made, pages: 1, at: 0x800_0050_0000).status, 0)
    XCTAssertNotEqual(gone.unmap(0x800_0040_0000, pages: 1), 0)
    XCTAssertEqual(next.unmap(0x800_0040_0000, pages: 1), 0)
    XCTAssertFalse(host.memory.pointee.releaseAddressSpace(gone.process.pointee.initialMap!))
  }

  func testAProcessWithoutAnAddressSpaceIsRefused() {
    let host = Host()
    var client = Client(host, addressSpace: false)
    XCTAssertNotEqual(client.create(pages: 1).status, 0)
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
  }

  func testNoMoreAddressSpacesThanThereIsRoomFor() {
    let host = Host(processes: 2)
    let first = host.memory.pointee.adoptAddressSpace(host.addressSpaceStorage())
    let second = host.memory.pointee.adoptAddressSpace(host.addressSpaceStorage())
    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertNotEqual(first, second)
    XCTAssertNil(host.memory.pointee.adoptAddressSpace(host.addressSpaceStorage()))
    XCTAssertTrue(host.memory.pointee.releaseAddressSpace(first!))
    XCTAssertFalse(host.memory.pointee.releaseAddressSpace(first!))
    host.tick()
    let third = host.memory.pointee.adoptAddressSpace(host.addressSpaceStorage())
    XCTAssertNotNil(third)
    XCTAssertNotEqual(third, first)
  }

  func testContiguousMemoryIsRefusedDifferentlyWithoutTheDriverEntitlement() {
    // This host reserves no contiguous memory, so the request fails either
    // way: for want of the entitlement first, for want of memory once the
    // caller holds it.
    let host = Host()
    var client = Client(host)
    let unentitled = client.create(pages: 2, options: MemoryCallConstants.optionContiguous).status
    host.entitlements = TarwinEntitlement.driver
    let entitled = client.create(pages: 2, options: MemoryCallConstants.optionContiguous).status
    XCTAssertNotEqual(unentitled, 0)
    XCTAssertNotEqual(entitled, 0)
    XCTAssertNotEqual(unentitled, entitled)
    XCTAssertEqual(client.create(pages: 2).status, 0)
  }

  func testAMappingIsNotPlacedWithoutEntropy() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 1).first
    host.entropySeeded = false
    XCTAssertNotEqual(client.map(made, pages: 1).status, 0)
    // An address the caller named needs none.
    XCTAssertEqual(client.map(made, pages: 1, at: 0x800_0040_0000).status, 0)
    host.entropySeeded = true
    let placed = client.map(made, pages: 1)
    XCTAssertEqual(placed.status, 0)
    XCTAssertEqual(client.unmap(placed.first, pages: 1), 0)
  }

  func testTheHolderOfTheMemoryLockEntersAgain() {
    let host = Host()
    let inner = host.memory.pointee.serialized {
      host.memory.pointee.serialized { 5 } ?? 0
    }
    XCTAssertEqual(inner, 5)
    // And the lock is free afterwards.
    var client = Client(host)
    XCTAssertEqual(client.create(pages: 1).status, 0)
  }

  func testFreezingAProcessMarksExactlyItsMappedResidentFramesAtTheKernelBoundary() {
    let host = Host()
    var client = Client(host)
    let made = client.create(pages: 2).first
    XCTAssertEqual(client.write(made, [0x11]), 0)
    XCTAssertEqual(client.write(made, offset: Host.pageSize, [0x22]), 0)
    let map = client.process.pointee.initialMap!
    XCTAssertEqual(client.map(made, pages: 2, at: 0x800_0040_0000).status, 0)

    XCTAssertEqual(host.memory.pointee.setFrozen(true, ofAddressSpace: map), 2)
    XCTAssertEqual(host.memory.pointee.setFrozen(true, ofAddressSpace: map), 0)
    XCTAssertEqual(host.memory.pointee.setFrozen(false, ofAddressSpace: map), 2)
    XCTAssertEqual(host.memory.pointee.setFrozen(false, ofAddressSpace: map), 0)
    XCTAssertNil(host.memory.pointee.setFrozen(true, ofAddressSpace: 0))
    XCTAssertNil(host.memory.pointee.setFrozen(true, ofAddressSpace: map ^ (UInt64(1) << 32)))

    XCTAssertEqual(host.memory.pointee.setFrozen(true, ofAddressSpace: map), 2)
    client.exit()
    XCTAssertNil(host.memory.pointee.setFrozen(false, ofAddressSpace: map))
    host.tick()
  }

  func testCallsOfManyThreadsAreSerialized() {
    let host = Host(objects: 64, pages: 64, pagesPerObject: 1, processes: 4, threads: 8)
    let threads = 4
    let rounds = 2000
    let failures = NSLock()
    nonisolated(unsafe) var failed = 0
    // What the lock protects, counted without it: any overlap shows.
    nonisolated(unsafe) var inside = 0
    nonisolated(unsafe) var overlaps = 0
    let group = DispatchGroup()
    for index in 0..<threads {
      nonisolated(unsafe) var client = Client(host, handles: 16, cpu: index)
      let thread = Thread {
        var bad = 0
        for _ in 0..<rounds {
          let made = client.create(pages: 1)
          guard made.status == 0 else {
            bad += 1
            continue
          }
          _ = host.memory.pointee.serialized {
            inside += 1
            if inside != 1 { overlaps += 1 }
            inside -= 1
          }
          let base = 0x800_0040_0000 + UInt64(index) * 0x10_0000
          if client.map(made.first, pages: 1, at: base).status != 0 { bad += 1 }
          if client.unmap(base, pages: 1) != 0 { bad += 1 }
          if client.handles.call(TarwinCall.handleClose, [made.first]).status != 0 { bad += 1 }
          host.memory.pointee.reclaim()
        }
        failures.lock()
        failed += bad
        failures.unlock()
        group.leave()
      }
      group.enter()
      thread.start()
    }
    group.wait()
    XCTAssertEqual(failed, 0)
    XCTAssertEqual(overlaps, 0)
    host.tick()
    host.tick()
    XCTAssertEqual(host.memory.pointee.objectCount, 0)
    XCTAssertEqual(host.memory.pointee.pendingCount, 0)
    XCTAssertEqual(host.memory.pointee.retiredCount, 0)
  }
}
