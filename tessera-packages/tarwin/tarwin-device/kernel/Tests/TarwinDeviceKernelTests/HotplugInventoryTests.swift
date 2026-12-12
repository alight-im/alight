import Foundation
import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func absentHotplugInventory(_ value: consuming KernelHotplugInventory?) -> Bool {
  switch consume value {
  case .none: true
  case .some: false
  }
}

/// The hot-plug publication buffer is the fixed-storage handoff into
/// `KernelDeviceSpace.publishHotplug` (Tarwin §19.1): enumeration fills it
/// without allocating while admission is frozen, replacement evidence comes
/// from the event port's topology, and the generation rule decides whether
/// identical hardware at an identical address is the same device or a new
/// one.
final class HotplugInventoryTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func handoff(
    _ limit: Int, _ storage: inout [UnsafeMutableRawBufferPointer]
  ) -> UnsafeMutablePointer<KernelHotplugInventory> {
    let bytes = UnsafeMutableRawBufferPointer.allocate(
      byteCount: KernelHotplugInventory.storageBytes(limit: limit)!, alignment: 16)
    storage.append(bytes)
    let buffer = UnsafeMutablePointer<KernelHotplugInventory>.allocate(capacity: 1)
    buffer.initialize(to: KernelHotplugInventory(limit: limit, storage: bytes)!)
    return buffer
  }

  /// Sizing refuses both a useless capacity and one beyond the registry's
  /// own, so a composition mistake is boot-time evidence rather than a
  /// runtime truncation of the machine.
  func testSizingRefusesOutOfRangeLimits() {
    XCTAssertNil(KernelHotplugInventory.storageBytes(limit: 0))
    XCTAssertNil(KernelHotplugInventory.storageBytes(limit: HardwareRegistry.maximumLimit + 1))
    XCTAssertNotNil(KernelHotplugInventory.storageBytes(limit: HardwareRegistry.maximumLimit))
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 16)
    defer { storage.deallocate() }
    XCTAssertTrue(
      absentHotplugInventory(KernelHotplugInventory(limit: 64, storage: storage)),
      "undersized storage constructed a publication buffer")
  }

  /// A filled publication vends exactly the appended devices in order and
  /// exactly the downstream locations as replacements; a device outside the
  /// event port's hierarchy is not replacement evidence.
  func testPublicationCarriesExactDevicesAndReplacementLocations() {
    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(8, &storage)
    handoff.pointee.begin()
    let port = function(0x10, group: 3)
    let card = function(0x20, group: 7)
    let elsewhere = function(0x30, group: 9)
    XCTAssertTrue(handoff.pointee.append(port))
    XCTAssertTrue(handoff.pointee.append(card))
    XCTAssertTrue(handoff.pointee.append(elsewhere))
    handoff.pointee.markReplaced { location in
      location == .pci(segment: 0, requester: 0x20)
    }
    let publication = handoff.pointee.publication(reason: .surprise)
    XCTAssertEqual(publication.devices.count, 3)
    XCTAssertEqual(publication.devices[0], port)
    XCTAssertEqual(publication.devices[1], card)
    XCTAssertEqual(publication.devices[2], elsewhere)
    XCTAssertEqual(publication.replaced.count, 1)
    XCTAssertEqual(publication.replaced[0], .pci(segment: 0, requester: 0x20))
    XCTAssertEqual(publication.removalReason, .surprise)
  }

  /// The composition fill adapter copies an already enumerated complete
  /// machine without allocating and applies replacement evidence in the same
  /// step. Capacity failure resets the handoff rather than leaving a partial
  /// machine that a caller could stage by mistake.
  func testFillCopiesCompleteInventoryAndOverflowResets() {
    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(2, &storage)
    let first = function(0x10, group: 3)
    let second = function(0x20, group: 7)
    let devices = [first, second]
    let filled = devices.withUnsafeBufferPointer { buffer in
      handoff.pointee.fill(devices: buffer) { $0 == second.location }
    }
    XCTAssertTrue(filled)
    let publication = handoff.pointee.publication(reason: .surprise)
    XCTAssertEqual(Array(publication.devices), devices)
    XCTAssertEqual(Array(publication.replaced), [second.location])

    let tooMany = [first, second, function(0x30, group: 9)]
    let refused = tooMany.withUnsafeBufferPointer { buffer in
      handoff.pointee.fill(devices: buffer) { _ in true }
    }
    XCTAssertFalse(refused)
    XCTAssertEqual(handoff.pointee.count, 0)
    XCTAssertEqual(handoff.pointee.replacedCount, 0)
  }

  /// Enumeration that cannot fit the boot-time capacity is exact refusal
  /// evidence: the accepted prefix is unchanged and nothing pretends the
  /// machine was represented.
  func testOverflowIsExactRefusalEvidence() {
    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(2, &storage)
    handoff.pointee.begin()
    XCTAssertTrue(handoff.pointee.append(function(0x10, group: 3)))
    XCTAssertTrue(handoff.pointee.append(function(0x20, group: 7)))
    XCTAssertFalse(handoff.pointee.append(function(0x30, group: 9)))
    XCTAssertEqual(handoff.pointee.count, 2)
    XCTAssertEqual(handoff.pointee.publication(reason: .orderly).devices.count, 2)
    // A fresh generation does not inherit the overflow.
    handoff.pointee.begin()
    XCTAssertEqual(handoff.pointee.count, 0)
    XCTAssertTrue(handoff.pointee.append(function(0x30, group: 9)))
  }

  /// The generation rule end to end: a card removed and reinserted at the
  /// same address with identical enumeration evidence is a new hardware
  /// generation when the publication marks the port's hierarchy replaced.
  /// Its open slot is withdrawn and the registry assigns the device a new
  /// node identity, while the control publication of the same inventory
  /// without replacement evidence changes nothing.
  func testIdenticalReinsertedHardwareIsANewGenerationOnlyWhenReplaced() {
    let card = function(0x20, group: 7)
    let host = Host(slots: 4, devices: 16)
    XCTAssertTrue(host.plug([card]))
    let original = host.node(0x20)
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(original)

    // Control: the same inventory with no replacement evidence is no
    // machine change at all — no events, same node, the slot keeps working.
    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(16, &storage)
    handoff.pointee.begin()
    XCTAssertTrue(handoff.pointee.append(card))
    handoff.pointee.markReplaced { _ in false }
    let unchanged = publish(host, handoff)
    XCTAssertEqual(unchanged, .committed)
    XCTAssertEqual(host.node(0x20), original)
    XCTAssertEqual(driver.read(slot, 0).status, 0)

    // The swap: identical content, but the port says the generation is new.
    handoff.pointee.begin()
    XCTAssertTrue(handoff.pointee.append(card))
    handoff.pointee.markReplaced { $0 == card.location }
    let swapped = publish(host, handoff)
    XCTAssertEqual(swapped, .committed)
    let replacement = host.node(0x20)
    XCTAssertNotEqual(replacement, original)
    // The old generation's lease died with it even though the hardware
    // evidence is byte-identical; the driver learns the device is lost.
    XCTAssertEqual(driver.read(slot, 0).status, syscallStatus(70, 5))
    host.settleAll()
    // The new generation can be assigned: the machine really did change.
    let newSlot = driver.slot(replacement)
    XCTAssertEqual(driver.read(newSlot, 0).status, 0)
  }

  /// Replacement evidence for a location the committed machine never had
  /// is inert: no removal is invented for hardware that was never there,
  /// and the arrival is an ordinary addition.
  func testReplacementEvidenceForAbsentHardwareIsInert() {
    let standing = function(0x30, group: 9)
    let host = Host(slots: 4, devices: 16)
    XCTAssertTrue(host.plug([standing]))
    let standingNode = host.node(0x30)
    var driver = DeviceKernel(host, host.process(handles: 16))
    let standingSlot = driver.slot(standingNode)

    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(16, &storage)
    handoff.pointee.begin()
    XCTAssertTrue(handoff.pointee.append(standing))
    XCTAssertTrue(handoff.pointee.append(function(0x20, group: 7)))
    // The predicate names both, but only the standing device exists in the
    // committed machine and it is unchanged, so nothing is torn down.
    handoff.pointee.markReplaced { location in
      if case .pci(_, let requester) = location { return requester == 0x20 }
      return false
    }
    let arrived = publish(host, handoff)
    XCTAssertEqual(arrived, .committed)
    XCTAssertEqual(host.node(0x30), standingNode)
    XCTAssertEqual(driver.read(standingSlot, 0).status, 0)
  }

  private func publish(
    _ host: Host, _ handoff: UnsafeMutablePointer<KernelHotplugInventory>
  ) -> DeviceHotplugPublication {
    var dma = HostDma(board: host.board)
    var doorbells = BoardDoorbells(board: host.board)
    return host.devices.pointee.publishHotplug(
      restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
      hardware: BoardRestart(board: host.board), dma: &dma, doorbells: &doorbells
    ) { _ in
      handoff.pointee.publication(reason: .surprise)
    }
  }

  /// One fill and replacement pass is enumeration work, not machine-wide
  /// reconciliation: its per-device cost does not grow with how many
  /// devices the machine already has.
  func testFillAndReplacementPassIsFlatPerDevice() {
    func measure(_ count: Int) -> Double {
      var best = UInt64.max
      for _ in 0..<3 {
        var storage: [UnsafeMutableRawBufferPointer] = []
        let handoff = handoff(count, &storage)
        let start = Self.nanoseconds()
        handoff.pointee.begin()
        for index in 0..<count {
          guard handoff.pointee.append(function(UInt16(index % 0x100), group: UInt64(index + 1)))
          else {
            XCTFail("the append failed")
            storage.forEach { $0.deallocate() }
            return .infinity
          }
        }
        handoff.pointee.markReplaced { location in
          if case .pci(_, let requester) = location { return requester & 1 == 0 }
          return false
        }
        best = min(best, Self.nanoseconds() - start)
        storage.forEach { $0.deallocate() }
      }
      return Double(best) / Double(count)
    }
    _ = measure(64)
    let small = measure(64)
    let large = measure(4_096)
    print("hot-plug inventory fill: \(small) ns/device at 64, \(large) ns/device at 4096")
    XCTAssertLessThan(large, small * 4)
  }

  /// The downstream window is exact register evidence: a one-bus card
  /// covers only its bus, a switch hierarchy every reserved bus, and an
  /// empty or never-enumerated window cannot be constructed at all.
  func testDownstreamWindowIsExactBusEvidence() {
    XCTAssertNil(PciHotPlugDownstreamWindow(segment: 0, secondary: 0, subordinate: 5))
    XCTAssertNil(PciHotPlugDownstreamWindow(segment: 0, secondary: 6, subordinate: 5))
    let card = PciHotPlugDownstreamWindow(segment: 0, secondary: 5, subordinate: 5)
    XCTAssertNotNil(card)
    XCTAssertEqual(card?.contains(.pci(segment: 0, requester: 5 << 8)), true)
    XCTAssertEqual(card?.contains(.pci(segment: 0, requester: 5 << 8 | 3 << 3 | 1)), true)
    XCTAssertEqual(card?.contains(.pci(segment: 0, requester: 4 << 8)), false)
    XCTAssertEqual(card?.contains(.pci(segment: 0, requester: 6 << 8)), false)
    XCTAssertEqual(card?.contains(.pci(segment: 1, requester: 5 << 8)), false)
    XCTAssertEqual(card?.contains(.firmware(5)), false)
    let hierarchy = PciHotPlugDownstreamWindow(segment: 0, secondary: 5, subordinate: 9)
    XCTAssertEqual(hierarchy?.contains(.pci(segment: 0, requester: 9 << 8 | 0xff)), true)
    XCTAssertEqual(hierarchy?.contains(.pci(segment: 0, requester: 10 << 8)), false)
  }

  /// The generation rule decides restart's terminal meaning (Tarwin §19.6
  /// rule 5): when identical hardware reinserted at the same address is
  /// published as a new generation, the old generation's pending operations
  /// complete as removed and nothing is replayed — the card that left can
  /// never receive work meant for its replacement.
  func testReinsertedHardwareCompletesTheOldGenerationsWorkAsRemoved() {
    let card = function(0x20, group: 7)
    let host = Host(slots: 4, devices: 16)
    host.restartBudget = .other(100)
    XCTAssertTrue(host.plug([card]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    _ = driver.slot(host.node(0x20))
    XCTAssertEqual(host.restarts.pointee.trackedCount, 1)

    var storage: [UnsafeMutableRawBufferPointer] = []
    defer { storage.forEach { $0.deallocate() } }
    let handoff = handoff(16, &storage)
    handoff.pointee.begin()
    XCTAssertTrue(handoff.pointee.append(card))
    handoff.pointee.markReplaced { $0 == card.location }
    XCTAssertEqual(publish(host, handoff), .committed)
    let done = host.board.note { $0.teardown.filter { $0.hasSuffix("-7") } }
    XCTAssertEqual(done.last, "removed-7")
    XCTAssertFalse(done.contains("replay-7"))
    XCTAssertNil(host.restarts.pointee.phase(of: 7))
    // The reinserted card is a fresh device: assigning it tracks a new
    // restart generation rather than resuming the dead one.
    _ = driver.slot(host.node(0x20))
    XCTAssertEqual(host.board.admissions.last, .tracked)
    XCTAssertFalse(host.board.teardown.contains("replay-7"))
  }
}
