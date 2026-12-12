import XCTest

@testable import TarwinDevice

final class PeerDmaTests: XCTestCase {
  private func leasedSlot(_ group: UInt64, _ process: UInt64) -> DeviceSlotState {
    var slot = DeviceSlotState(group: group)
    XCTAssertTrue(slot.assign(true, process) { _, _ in true })
    return slot
  }

  private func consent(
    id: UInt64 = 90, sourceEpoch: UInt64 = 1, targetEpoch: UInt64 = 1,
    bytes: UInt64 = 4096
  ) -> PeerDmaConsent {
    PeerDmaConsent(
      id: id,
      source: GroupLease(node: 1, group: 10, process: 55, epoch: sourceEpoch),
      target: GroupLease(node: 2, group: 20, process: 77, epoch: targetEpoch),
      aperture: DeviceRange(base: 0x4000_0000, length: bytes), access: .both)!
  }

  func testConsentRequiresTwoDistinctLiveGroupsAndValidAperture() {
    XCTAssertNil(
      PeerDmaConsent(
        id: 1, source: GroupLease(node: 1, group: 10, process: 1, epoch: 1),
        target: GroupLease(node: 2, group: 10, process: 2, epoch: 1),
        aperture: DeviceRange(base: 4096, length: 4096), access: .both))
    XCTAssertNil(
      PeerDmaConsent(
        id: 0, source: GroupLease(node: 1, group: 10, process: 1, epoch: 1),
        target: GroupLease(node: 2, group: 20, process: 2, epoch: 1),
        aperture: DeviceRange(base: 4096, length: 4096), access: .both))
    XCTAssertNil(
      PeerDmaConsent(
        id: 1, source: GroupLease(node: 1, group: 10, process: 1, epoch: 1),
        target: GroupLease(node: 2, group: 20, process: 2, epoch: 1),
        aperture: DeviceRange(base: UInt64.max - 2048, length: 4096), access: .both))
  }

  func testAuthorizedPeerMapUsesRandomIovaAndRecordsSourceEpoch() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 2) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 0x8000),
        page: 4096, storage: storage)
      var validated = 0
      var isolated = 0
      var order: [String] = []
      var installed: (UInt64, UInt64, DeviceRange, DmaAccess)?
      let result = domain.createPeer(
        .init(koid: 200, kind: .iommuDomain, rights: 512), slot, 77, consent(bytes: 4096), 0,
        { id in
          order.append("acquire\(id)")
          return true
        },
        { c in
          validated += 1
          order.append("validate")
          XCTAssertEqual(c.source.group, 10)
          return true
        },
        { c in
          isolated += 1
          order.append("isolate")
          XCTAssertEqual(c.target.group, 20)
          return true
        },
        { domainKoid, iova, aperture, access in
          order.append("install")
          installed = (domainKoid, iova, aperture, access)
          return true
        })
      XCTAssertEqual(result, .mapped(DmaMapping(id: 1, address: 0x1000)))
      XCTAssertEqual(validated, 1)
      XCTAssertEqual(isolated, 1)
      XCTAssertEqual(order, ["validate", "isolate", "acquire90", "install"])
      XCTAssertEqual(installed?.0, 200)
      XCTAssertEqual(installed?.1, 0x1000)
      XCTAssertEqual(installed?.2, DeviceRange(base: 0x4000_0000, length: 4096))
      XCTAssertEqual(installed?.3, .both)
      XCTAssertEqual(
        domain.peerMapping(for: 1),
        PeerDmaReference(
          consent: 90, sourceGroup: 10, sourceEpoch: 1,
          aperture: DeviceRange(base: 0x4000_0000, length: 4096), access: .both))
    }
  }

  func testPeerMapRefusesStaleTargetAndUnauthenticatedOrUnisolatedPaths() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 2) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 0x4000),
        page: 4096, storage: storage)
      let handle = PinnedIoHandle(koid: 200, kind: .iommuDomain, rights: 512)
      let neverInstall: (UInt64, UInt64, DeviceRange, DmaAccess) -> Bool = { _, _, _, _ in
        XCTFail("unauthorized peer aperture reached the IOMMU")
        return false
      }
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 78, consent(), 0, { _ in true }, { _ in true }, { _ in true }, neverInstall), .refused)
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(targetEpoch: 2), 0, { _ in true }, { _ in true }, { _ in true }, neverInstall),
        .refused)
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(bytes: 2048), 0, { _ in true }, { _ in true }, { _ in true }, neverInstall),
        .refused)
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(), 0, { _ in true }, { _ in false }, { _ in true }, neverInstall), .refused)
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(), 0, { _ in true }, { _ in true }, { _ in false }, neverInstall), .refused)
      XCTAssertEqual(domain.count, 0)
    }
  }

  func testConsentAcquisitionFailureRefusesBeforeEntryOrHardware() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 1) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 4096),
        page: 4096, storage: storage)
      let handle = PinnedIoHandle(koid: 200, kind: .iommuDomain, rights: 512)
      var acquisitions: [UInt64] = []
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(), 0,
          { id in
            acquisitions.append(id)
            return false
          },
          { _ in true }, { _ in true },
          { _, _, _, _ in
            XCTFail("a reservationless peer aperture reached the IOMMU")
            return false
          }),
        .refused)
      XCTAssertEqual(acquisitions, [90])
      XCTAssertEqual(domain.count, 0)
      XCTAssertNil(domain.peerMapping(for: 1))
    }
  }

  func testFailedPeerInstallKeepsIovaOccupied() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 2) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 4096),
        page: 4096, storage: storage)
      let handle = PinnedIoHandle(koid: 200, kind: .iommuDomain, rights: 512)
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(), 0, { _ in true }, { _ in true }, { _ in true }, { _, _, _, _ in false }),
        .quarantined(1))
      XCTAssertEqual(
        domain.createPeer(
          handle, slot, 77, consent(id: 91), 0, { _ in true }, { _ in true }, { _ in true }, { _, _, _, _ in true }),
        .retry)
      XCTAssertEqual(domain.count, 1)
    }
  }

  func testSourceRevocationRetiresOnlyExactSourceEpochAfterSynchronousInvalidation() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 3) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 0x4000),
        page: 4096, storage: storage)
      let handle = PinnedIoHandle(koid: 200, kind: .iommuDomain, rights: 512)
      for (id, epoch, random) in [(UInt64(90), UInt64(1), UInt64(0)), (91, 2, 1)] {
        XCTAssertEqual(
          domain.createPeer(
            handle, slot, 77, consent(id: id, sourceEpoch: epoch), random,
            { _ in true }, { _ in true }, { _ in true }, { _, _, _, _ in true }),
          .mapped(DmaMapping(id: id == 90 ? 1 : 2, address: random == 0 ? 0x1000 : 0x2000)))
      }
      var order: [String] = []
      var allowAtc = false
      var retired: [UInt64] = []
      func sweep() -> Bool {
        domain.retirePeerSource(
          sourceGroup: 10, sourceEpoch: 1,
          detach: { _, _, _ in order.append("detach"); return true },
          invalidate: { _, _, _ in order.append("iotlb"); return true },
          drainAtcs: { _, _, _ in order.append("atc"); return allowAtc },
          drainWrites: { _, _, _ in order.append("writes"); return true },
          releaseReservation: { id in order.append("release\(id)"); return true },
          retired: { retired.append($0) })
      }
      XCTAssertFalse(sweep())
      XCTAssertEqual(order, ["detach", "iotlb", "atc"])
      XCTAssertTrue(retired.isEmpty)
      XCTAssertNotNil(domain.peerMapping(for: 1))
      allowAtc = true
      XCTAssertTrue(sweep())
      XCTAssertEqual(
        order, ["detach", "iotlb", "atc", "atc", "writes", "release90"])
      XCTAssertEqual(retired, [1])
      XCTAssertNil(domain.peerMapping(for: 1))
      XCTAssertNotNil(domain.peerMapping(for: 2))
      order.removeAll()
      XCTAssertTrue(sweep())
      XCTAssertTrue(order.isEmpty)
      XCTAssertNotNil(domain.peerMapping(for: 2))
    }
  }

  func testConsentRevocationRetiresEveryMappingOfOnlyThatConsent() {
    withUnsafeTemporaryAllocation(of: DomainEntry.self, capacity: 4) { storage in
      storage.initialize(repeating: .vacant)
      defer { storage.deinitialize() }
      let slot = leasedSlot(20, 77)
      var domain = SlotDomain(
        group: 20, koid: 200, epoch: 1, aperture: DeviceRange(base: 0x1000, length: 0x4000),
        page: 4096, storage: storage)
      let handle = PinnedIoHandle(koid: 200, kind: .iommuDomain, rights: 512)
      for (id, random) in [(UInt64(90), UInt64(0)), (90, 1), (91, 2)] {
        XCTAssertEqual(
          domain.createPeer(
            handle, slot, 77, consent(id: id), random,
            { _ in true }, { _ in true }, { _ in true }, { _, _, _, _ in true }),
          .mapped(DmaMapping(id: random + 1, address: 0x1000 + random * 4096)))
      }

      var releases: [UInt64] = []
      var retired: [UInt64] = []
      var allowAtc = false
      func sweep() -> Bool {
        domain.retirePeerConsent(
          90,
          detach: { _, _, _ in true }, invalidate: { _, _, _ in true },
          drainAtcs: { _, _, _ in allowAtc }, drainWrites: { _, _, _ in true },
          releaseReservation: {
            releases.append($0)
            return true
          },
          retired: { retired.append($0) })
      }
      XCTAssertFalse(sweep())
      XCTAssertEqual(retired, [])
      XCTAssertEqual(domain.count, 3)
      allowAtc = true
      XCTAssertTrue(sweep())
      XCTAssertEqual(releases, [90, 90])
      XCTAssertEqual(retired.count, 2)
      XCTAssertEqual(domain.count, 1)
      XCTAssertNotNil(domain.peerMapping(for: 3))
      XCTAssertTrue(sweep(), "an absent consent is already retired")
    }
  }
}
