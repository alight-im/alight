import TarwinDevice
import TarwinGPU
import TarwinGPUKernel
import XCTest

/// The fixed table from which production kernel machines answer what stands
/// behind a designated doorbell page.
final class DoorbellBackingTableTests: XCTestCase {
  private func table(capacity: Int) -> GpuDoorbellBackingTable {
    let storage = UnsafeMutableBufferPointer<GpuDoorbellBackingEntry>.allocate(
      capacity: capacity)
    return GpuDoorbellBackingTable(entries: storage)
  }

  private func pinned<T>(_ values: [T]) -> UnsafeBufferPointer<T> {
    let storage = UnsafeMutableBufferPointer<T>.allocate(capacity: values.count)
    for index in values.indices { storage.initializeElement(at: index, to: values[index]) }
    return UnsafeBufferPointer(storage)
  }

  private func node(
    _ id: UInt64, group: UInt64, base: UInt64 = 0x4000_0000,
    length: UInt64 = 4 * registerPage
  ) -> RegistryNode {
    RegistryNode(
      id: id, parentID: 0,
      device: function(
        UInt16(id), group: group,
        mmio: [MmioAperture(range: DeviceRange(base: base, length: length), frameBuffer: false)]))
  }

  func testRegisteredEvidenceReachesARealDoorbellGrant() {
    let host = Host(slots: 2, processes: 4, doorbells: 4)
    XCTAssertTrue(host.plug([gpu(1, group: 7)]))
    var driver = DoorbellKernel(host, host.process(handles: 16))
    let nodeID = host.node(1)
    let slot = driver.slot(nodeID)
    let ranges = driver.ranges(slot)
    let epoch = host.board.note { state -> UInt64 in
      state.isolated.last(where: { $0.group == 7 })?.epoch ?? 0
    }
    let lease = GroupLease(
      node: nodeID, group: 7, process: driver.process.pointee.koid, epoch: epoch)
    let offsets = pinned([2 * registerPage, 3 * registerPage])
    let backing = pinned([
      DoorbellBacking.trapped(loadsFault: true, fetchesFault: true),
      .trapped(loadsFault: true, fetchesFault: true),
    ])
    XCTAssertNotEqual(epoch, 0)
    let registered = host.devices.pointee.reconcile { registry -> Bool in
      guard let machineNode = registry.node(nodeID) else { return false }
      return host.doorbellBackingTable.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: offsets, backing: backing)
    }
    XCTAssertTrue(registered)

    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(host.board.maps.count, 1)
    XCTAssertEqual(host.board.note { $0.doorbellEnforcements }, [.deviceModel])
    XCTAssertTrue(
      host.board.note { $0.doorbellPages.isEmpty },
      "the grant came from registered table evidence, not the board's adaptive fallback")
  }

  func testRegistrationPublishesExactLeaseApertureAndPageEvidence() {
    let table = table(capacity: 2)
    let backingValues = [
      DoorbellBacking.trapped(loadsFault: true, fetchesFault: true), .memoryMapped,
    ]
    let offsets = pinned([2 * registerPage, 3 * registerPage])
    let backing = pinned(backingValues)
    let machineNode = node(11, group: 7)
    let lease = GroupLease(node: 11, group: 7, process: 77, epoch: 3)

    XCTAssertTrue(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: offsets, backing: backing))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: offsets, backing: backing),
      "one aperture of one lease registers exactly once")

    XCTAssertEqual(
      table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 2 * registerPage),
      backingValues[0])
    XCTAssertEqual(
      table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 3 * registerPage),
      backingValues[1])
    XCTAssertNil(
      table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 0),
      "an undesignated aligned page has no backing evidence")
    XCTAssertNil(
      table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 2 * registerPage + 1),
      "a non-page offset has no backing evidence")

    for wrong in [2, 4] as [UInt64] {
      let stale = GroupLease(node: 11, group: 7, process: 77, epoch: wrong)
      XCTAssertNil(table.backing(lease: stale, node: machineNode, apertureIndex: 0, offset: 2 * registerPage))
    }
    XCTAssertNil(
      table.backing(
        lease: lease, node: node(12, group: 7), apertureIndex: 0, offset: 2 * registerPage),
      "a foreign registry node is not the registered enumeration")
    XCTAssertNil(
      table.backing(lease: lease, node: machineNode, apertureIndex: 1, offset: 2 * registerPage),
      "a foreign aperture index is not the registered enumeration")
  }

  func testMalformedEnumerationPublishesNothing() {
    let table = table(capacity: 1)
    let machineNode = node(11, group: 7)
    let lease = GroupLease(node: 11, group: 7, process: 77, epoch: 3)
    let trapped = DoorbellBacking.trapped(loadsFault: true, fetchesFault: true)

    let unaligned = pinned([2 * registerPage + 1])
    let descending = pinned([3 * registerPage, 2 * registerPage])
    let outside = pinned([4 * registerPage])
    let empty = pinned([UInt64]())
    let one = pinned([2 * registerPage])
    let valid = pinned([2 * registerPage, 3 * registerPage])
    let oneBacking = pinned([trapped])
    let validBacking = pinned([trapped, trapped])

    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: unaligned, backing: oneBacking))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: descending, backing: validBacking))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: outside, backing: oneBacking))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: empty, backing: pinned([DoorbellBacking]())))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: valid, backing: oneBacking))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: 0,
        offsets: one, backing: oneBacking))
    XCTAssertFalse(
      table.register(
        lease: GroupLease(node: 11, group: 7, process: 77, epoch: 0), node: machineNode,
        apertureIndex: 0, pageBytes: registerPage, offsets: one, backing: oneBacking))
    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 1, pageBytes: registerPage,
        offsets: one, backing: oneBacking))
    let wrappingNode = node(11, group: 7, base: 0xffff_ffff_ffff_f000)
    XCTAssertFalse(
      table.register(
        lease: lease, node: wrappingNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: one, backing: oneBacking),
      "an aperture whose end wraps is not valid enumeration geometry")
    XCTAssertNil(table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 2 * registerPage))

    XCTAssertTrue(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: valid, backing: validBacking),
      "failed validation did not consume the fixed entry")
    XCTAssertEqual(
      table.backing(lease: lease, node: machineNode, apertureIndex: 0, offset: 2 * registerPage),
      trapped)
  }

  func testFixedCapacityAndEmptyTableRefuseWithoutDisturbingLiveEntries() {
    let empty = table(capacity: 0)
    let table = table(capacity: 1)
    let firstNode = node(11, group: 7)
    let secondNode = node(12, group: 8)
    let first = GroupLease(node: 11, group: 7, process: 77, epoch: 3)
    let second = GroupLease(node: 12, group: 8, process: 77, epoch: 1)
    let pages = pinned([2 * registerPage])
    let backing = pinned([DoorbellBacking.memoryMapped])

    XCTAssertFalse(
      empty.register(
        lease: first, node: firstNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: pages, backing: backing))
    XCTAssertNil(empty.backing(lease: first, node: firstNode, apertureIndex: 0, offset: 2 * registerPage))

    XCTAssertTrue(
      table.register(
        lease: first, node: firstNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: pages, backing: backing))
    XCTAssertFalse(
      table.register(
        lease: second, node: secondNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: pages, backing: backing),
      "fixed storage was full")
    XCTAssertEqual(
      table.backing(lease: first, node: firstNode, apertureIndex: 0, offset: 2 * registerPage),
      .memoryMapped)
    XCTAssertNil(table.backing(lease: second, node: secondNode, apertureIndex: 0, offset: 2 * registerPage))
  }

  func testExactWithdrawalRepairsAFullProbeClusterAndAllowsReuse() {
    let table = table(capacity: 3)
    let nodes = (0..<3).map { node(UInt64(11 + $0), group: UInt64(7 + $0)) }
    let leases = (0..<3).map {
      GroupLease(node: UInt64(11 + $0), group: UInt64(7 + $0), process: 77, epoch: 3)
    }
    let pages = pinned([2 * registerPage])
    let backing = pinned([DoorbellBacking.trapped(loadsFault: true, fetchesFault: true)])
    for index in 0..<3 {
      XCTAssertTrue(
        table.register(
          lease: leases[index], node: nodes[index], apertureIndex: 0, pageBytes: registerPage,
          offsets: pages, backing: backing))
    }

    XCTAssertTrue(table.withdraw(lease: leases[1], node: nodes[1], apertureIndex: 0))
    XCTAssertFalse(
      table.withdraw(lease: leases[1], node: nodes[1], apertureIndex: 0),
      "withdrawal is exact, not idempotent success")
    XCTAssertNil(table.backing(lease: leases[1], node: nodes[1], apertureIndex: 0, offset: 2 * registerPage))
    for index in [0, 2] {
      XCTAssertEqual(
        table.backing(lease: leases[index], node: nodes[index], apertureIndex: 0, offset: 2 * registerPage),
        .trapped(loadsFault: true, fetchesFault: true),
        "repairing the full probe cluster kept the other registrations reachable")
    }

    let replacement = GroupLease(node: 12, group: 8, process: 77, epoch: 4)
    XCTAssertTrue(
      table.register(
        lease: replacement, node: nodes[1], apertureIndex: 0, pageBytes: registerPage,
        offsets: pages, backing: backing),
      "the withdrawn fixed entry is reusable by a later lease")
    XCTAssertNil(table.backing(lease: leases[1], node: nodes[1], apertureIndex: 0, offset: 2 * registerPage))
    XCTAssertEqual(
      table.backing(lease: replacement, node: nodes[1], apertureIndex: 0, offset: 2 * registerPage),
      .trapped(loadsFault: true, fetchesFault: true))
    XCTAssertFalse(table.withdraw(lease: leases[1], node: nodes[1], apertureIndex: 0))
    XCTAssertTrue(table.withdraw(lease: replacement, node: nodes[1], apertureIndex: 0))
  }

  func testRandomizedWithdrawalAndReuseMatchesAReferenceModel() {
    let count = 8
    let table = table(capacity: count)
    let nodes = (0..<count).map { node(UInt64(20 + $0), group: UInt64(30 + $0)) }
    let pages = pinned([2 * registerPage])
    let backing = pinned([DoorbellBacking.trapped(loadsFault: true, fetchesFault: true)])
    var generations = Array(repeating: UInt64(0), count: count)
    var active: [Int: GroupLease] = [:]
    var withdrawn: [Int: GroupLease] = [:]
    var state: UInt64 = 0x243f_6a88_85a3_08d3

    for _ in 0..<240 {
      state = state &* 6364_1362_2384_6793_005 &+ 1_442_695_040_888_963_407
      let index = Int(state % UInt64(count))
      if let lease = active[index] {
        XCTAssertTrue(table.withdraw(lease: lease, node: nodes[index], apertureIndex: 0))
        active[index] = nil
        withdrawn[index] = lease
        XCTAssertNil(
          table.backing(lease: lease, node: nodes[index], apertureIndex: 0, offset: 2 * registerPage))
      } else {
        generations[index] += 1
        let lease = GroupLease(
          node: UInt64(20 + index), group: UInt64(30 + index), process: 77,
          epoch: generations[index])
        XCTAssertTrue(
          table.register(
            lease: lease, node: nodes[index], apertureIndex: 0, pageBytes: registerPage,
            offsets: pages, backing: backing))
        active[index] = lease
        withdrawn[index] = nil
      }

      for (liveIndex, lease) in active {
        XCTAssertEqual(
          table.backing(lease: lease, node: nodes[liveIndex], apertureIndex: 0, offset: 2 * registerPage),
          .trapped(loadsFault: true, fetchesFault: true),
          "a live registration became unreachable after probe-cluster repair")
      }
      for (oldIndex, lease) in withdrawn where active[oldIndex] == nil {
        XCTAssertNil(
          table.backing(lease: lease, node: nodes[oldIndex], apertureIndex: 0, offset: 2 * registerPage),
          "a withdrawn lease remained visible")
      }
    }
  }

  func testApertureBaseMisalignmentAndPageOutsideEndAreRefused() {
    let table = table(capacity: 2)
    let unalignedBase = 0x4000_0000 + 2048
    let machineNode = node(11, group: 7, base: unalignedBase)
    let lease = GroupLease(node: 11, group: 7, process: 77, epoch: 3)
    let one = pinned([UInt64(0)])
    let backing = pinned([DoorbellBacking.memoryMapped])

    XCTAssertFalse(
      table.register(
        lease: lease, node: machineNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: one, backing: backing),
      "the aperture base must be a whole device page")

    let exactEndNode = node(12, group: 8)
    let exactEndLease = GroupLease(node: 12, group: 8, process: 77, epoch: 1)
    let finalPage = pinned([3 * registerPage])
    XCTAssertTrue(
      table.register(
        lease: exactEndLease, node: exactEndNode, apertureIndex: 0, pageBytes: registerPage,
        offsets: finalPage, backing: backing),
      "the last whole page of the aperture is inside it")
    XCTAssertEqual(
      table.backing(lease: exactEndLease, node: exactEndNode, apertureIndex: 0, offset: 3 * registerPage),
      .memoryMapped)
  }
}
