import XCTest
@testable import TarwinHV
import TarwinMM
import TarwinSyscall

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func guestAddressClockNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class GuestAddressSpaceFixture {
  let radix: UnsafeMutablePointer<UInt64>
  let extents: UnsafeMutablePointer<GuestExtent>
  let radixWords: Int
  let extentCount: Int

  init(nodes: Int = 160, extents: Int = 64) {
    radixWords = nodes * GuestAddressSpace.nodeSlots
    extentCount = extents
    radix = .allocate(capacity: radixWords)
    radix.initialize(repeating: 0, count: radixWords)
    self.extents = .allocate(capacity: extentCount)
    self.extents.initialize(repeating: GuestExtent(), count: extentCount)
  }

  deinit {
    radix.deinitialize(count: radixWords)
    radix.deallocate()
    extents.deinitialize(count: extentCount)
    extents.deallocate()
  }

  func space(
    addressBits: UInt64 = 40,
    pageSize: UInt64 = 4096,
    confidentialGeometry: ConfidentialGuestGeometry? = nil
  ) -> GuestAddressSpace? {
    GuestAddressSpace(
      radixStorage: UnsafeMutableBufferPointer(start: radix, count: radixWords),
      extentStorage: UnsafeMutableBufferPointer(start: extents, count: extentCount),
      pageSize: pageSize, addressBits: addressBits,
      confidentialGeometry: confidentialGeometry)
  }
}

private final class GuestAddressBacking {
  var nextPin: UInt64 = 0x100
  var failPin = false
  var failInstall = false
  var pinned: [UInt64: (offset: UInt64, length: UInt64)] = [:]
  var installed: [(guest: UInt64, length: UInt64, pin: UInt64, permissions: UInt64)] = []
  var operations: [String] = []

  func pin(_ offset: UInt64, _ length: UInt64) -> UInt64 {
    guard !failPin else { return 0 }
    let token = nextPin
    nextPin += 1
    pinned[token] = (offset, length)
    operations.append("pin")
    return token
  }

  func install(_ guest: UInt64, _ length: UInt64, _ pin: UInt64, _ permissions: UInt64) -> Bool {
    operations.append("install")
    guard !failInstall else { return false }
    installed.append((guest, length, pin, permissions))
    return true
  }

  func unpin(_ pin: UInt64) {
    operations.append("unpin")
    pinned.removeValue(forKey: pin)
  }

  func detach(_ guest: UInt64, _ length: UInt64) -> Bool {
    operations.append("detach")
    return installed.contains { $0.guest == guest && $0.length == length }
  }

  func shootdown(_ guest: UInt64, _ length: UInt64) -> Bool {
    operations.append("shootdown")
    return true
  }
}

final class GuestAddressSpaceTests: XCTestCase {
  private func map(
    _ space: inout GuestAddressSpace, _ backing: GuestAddressBacking,
    guest: UInt64, offset: UInt64 = 0, length: UInt64 = 4096,
    permissions: UInt64 = 3
  ) -> GuestAddressSpaceMapOutcome {
    space.map(
      guest: guest, offset: offset, length: length,
      memorySize: 1 << 30, permissions: permissions, rights: 7,
      pinMemory: { backing.pin($0, $1) },
      install: { backing.install($0, $1, $2, $3) },
      unpin: { backing.unpin($0) })
  }

  func testMultipleSparseMappingsResolveWithoutOverlapOrAliasing() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0, length: 0x3000), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x100000, length: 0x2000), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x80000000, length: 0x1000), .mapped)
    XCTAssertEqual(space.liveMappingCount, 3)

    guard case .occupied(let first) = space.mapping(at: 0x1fff) else {
      XCTFail("first mapping missing")
      return
    }
    XCTAssertEqual(first.start, 0)
    XCTAssertEqual(first.size, 0x3000)
    XCTAssertEqual(first.phase, .mapped)
    guard case .occupied(let second) = space.mapping(at: 0x101000) else {
      XCTFail("second mapping missing")
      return
    }
    XCTAssertEqual(second.start, 0x100000)
    XCTAssertEqual(second.size, 0x2000)
    guard case .occupied(let high) = space.mapping(at: 0x80000abc) else {
      XCTFail("high mapping missing")
      return
    }
    XCTAssertEqual(high.start, 0x80000000)
    if case .empty = space.mapping(at: 0x3000) {} else {
      XCTFail("the hole after the first mapping resolved")
    }

    let installCount = backing.installed.count
    XCTAssertEqual(map(&space, backing, guest: 0x1000, length: 0x1000), .overlap)
    XCTAssertEqual(backing.installed.count, installCount)
    guard case .occupied(let unchanged) = space.mapping(at: 0x1000) else {
      XCTFail("overlap destroyed the original mapping")
      return
    }
    XCTAssertEqual(unchanged.start, 0)
    XCTAssertEqual(space.liveMappingCount, 3)
  }

  func testBackingRefusalRollsBackEveryRadixLeafAndPermitsLaterMapping() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    backing.failInstall = true
    XCTAssertEqual(map(&space, backing, guest: 0x4000, length: 0x2000), .backingRefused)
    XCTAssertEqual(space.liveMappingCount, 0)
    if case .empty = space.mapping(at: 0x4000) {} else {
      XCTFail("failed backing publication left the first page indexed")
    }
    if case .empty = space.mapping(at: 0x5000) {} else {
      XCTFail("failed backing publication left the second page indexed")
    }
    XCTAssertEqual(backing.pinned.count, 0, "GuestExtent unpinned the refused installation")

    backing.failInstall = false
    XCTAssertEqual(map(&space, backing, guest: 0x4000, length: 0x2000), .mapped)
    guard case .occupied(let retry) = space.mapping(at: 0x5000) else {
      XCTFail("rolled-back index refused a later valid mapping")
      return
    }
    XCTAssertEqual(retry.start, 0x4000)
  }

  func testSixteenKilobyteGuestPagesUseTheSameSparseOwnershipRules() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space(pageSize: 16384) else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0, length: 0x8000), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x4000, length: 0x4000), .overlap)
    XCTAssertEqual(map(&space, backing, guest: 0x8000, length: 0x4000), .mapped)
    guard case .occupied(let first) = space.mapping(at: 0x7fff) else {
      XCTFail("first 16 KiB extent missing")
      return
    }
    XCTAssertEqual(first.size, 0x8000)
    guard case .occupied(let adjacent) = space.mapping(at: 0x8000) else {
      XCTFail("adjacent 16 KiB extent missing")
      return
    }
    XCTAssertEqual(adjacent.start, 0x8000)
    XCTAssertEqual(adjacent.size, 0x4000)
    XCTAssertEqual(space.liveMappingCount, 2)
  }

  func testRadixCapacityFailureIsExactAndDoesNotRetainPartialMetadata() {
    // Root plus four descendants is enough for one sparse page path but not
    // an independent top-level path. The first page consumes four nodes; the
    // second needs new nodes beneath a different level-four slot.
    let fixture = GuestAddressSpaceFixture(nodes: 5, extents: 2)
    guard var space = fixture.space(addressBits: 52) else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x2000, length: 0x1000), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x1000000000000, length: 0x1000), .capacity)
    if case .empty = space.mapping(at: 0x1000000000000) {} else {
      XCTFail("capacity failure left a partial high-page publication")
    }
    guard case .occupied(let survivor) = space.mapping(at: 0x2000) else {
      XCTFail("capacity rollback damaged the earlier mapping")
      return
    }
    XCTAssertEqual(survivor.start, 0x2000)
    XCTAssertEqual(space.liveMappingCount, 1)
  }

  func testExtentSlotCapacityIsExactAndDoesNotDisturbResidentMappings() {
    let fixture = GuestAddressSpaceFixture(nodes: 32, extents: 1)
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x10000), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x20000), .capacity)
    XCTAssertEqual(backing.installed.count, 1)
    guard case .occupied(let resident) = space.mapping(at: 0x10000) else {
      XCTFail("extent-slot capacity damaged the resident mapping")
      return
    }
    XCTAssertEqual(resident.start, 0x10000)
  }

  func testUnmapRequiresTheExactWholeBackingExtentAndRetiresInOrder() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x10000, length: 0x3000), .mapped)
    backing.operations = []
    XCTAssertEqual(
      space.unmap(
        guest: 0x10000, length: 0x1000,
        detach: { backing.detach($0, $1) },
        shootdown: { backing.shootdown($0, $1) },
        unpin: { backing.unpin($0) }),
      .notFound)
    XCTAssertEqual(backing.operations, [], "a partial unmap must not detach or unpin backing")

    XCTAssertEqual(
      space.unmap(
        guest: 0x10000, length: 0x3000,
        detach: { backing.detach($0, $1) },
        shootdown: { backing.shootdown($0, $1) },
        unpin: { backing.unpin($0) }),
      .unmapped)
    XCTAssertEqual(backing.operations, ["detach", "shootdown", "unpin"])
    if case .empty = space.mapping(at: 0x11000) {} else {
      XCTFail("retired pages remained indexed")
    }
    XCTAssertEqual(space.liveMappingCount, 0)

    XCTAssertEqual(map(&space, backing, guest: 0x10000, length: 0x1000), .mapped,
      "the extent slot and radix leaves are reusable after exact retirement")
  }

  func testRadixCorruptionIsProvenBeforeBackingCanBeReleased() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x60000, length: 0x2000), .mapped)
    // With only this mapping present, levels four through one select slot zero
    // and allocate nodes one through four in order. The first leaf still
    // identifies the extent while fault injection removes the second; unlike
    // corrupting the first leaf to a plausible absence, this is distinguishable
    // corruption of a range the exact extent proves must be complete.
    fixture.radix[4 * GuestAddressSpace.nodeSlots + 0x61] = 0
    let operationCount = backing.operations.count
    XCTAssertEqual(
      space.unmap(
        guest: 0x60000, length: 0x2000,
        detach: { backing.detach($0, $1) },
        shootdown: { backing.shootdown($0, $1) },
        unpin: { backing.unpin($0) }),
      .corrupt)
    XCTAssertEqual(backing.operations.count, operationCount)
    XCTAssertFalse(backing.pinned.isEmpty)
    XCTAssertTrue(space.corrupt)
  }

  func testAsyncUnmapKeepsBackingQuarantinedUntilTheSameTicketCompletes() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x20000, length: 0x2000), .mapped)
    guard let firstInstall = backing.installed.first else {
      XCTFail("mapping was not installed")
      return
    }
    let pin = firstInstall.pin

    var beginCount = 0
    var completion: TranslationShootdownCompletion = .pending(3)
    func begin(_: UInt64, _: UInt64) -> TranslationShootdownStart {
      beginCount += 1
      return beginCount == 1 ? .busy : .pending(3)
    }
    func detach(_ guest: UInt64, _ length: UInt64) -> Bool {
      backing.detach(guest, length)
    }
    func unpin(_ token: UInt64) {
      backing.unpin(token)
    }

    XCTAssertEqual(
      space.unmapAsync(
        guest: 0x20000, length: 0x2000,
        detach: detach, begin: begin, completion: { completion }, unpin: unpin),
      .busy)
    XCTAssertTrue(backing.pinned[pin] != nil, "busy shootdown never releases backing")
    XCTAssertEqual(backing.operations.contains("unpin"), false)

    XCTAssertEqual(
      space.unmapAsync(
        guest: 0x20000, length: 0x2000,
        detach: detach, begin: begin, completion: { completion }, unpin: unpin),
      .pending)
    XCTAssertTrue(backing.pinned[pin] != nil)
    guard case .occupied(let retiring) = space.mapping(at: 0x20000) else {
      XCTFail("pending shootdown lost occupancy evidence")
      return
    }
    XCTAssertEqual(retiring.phase, .detached)

    completion = .complete(2)
    XCTAssertEqual(
      space.unmapAsync(
        guest: 0x20000, length: 0x2000,
        detach: detach, begin: begin, completion: { completion }, unpin: unpin),
      .failed, "completion of another ticket is not retirement evidence")
    XCTAssertTrue(backing.pinned[pin] != nil)

    // The extent deliberately remains quarantined after mismatched evidence.
    // This separate fresh mapping proves the matching-ticket completion path.
    let secondFixture = GuestAddressSpaceFixture()
    guard var secondSpace = secondFixture.space() else {
      XCTFail("second address-space construction failed")
      return
    }
    let secondBacking = GuestAddressBacking()
    XCTAssertEqual(map(&secondSpace, secondBacking, guest: 0x20000, length: 0x2000), .mapped)
    let secondPin = secondBacking.installed[0].pin
    var secondCompletion: TranslationShootdownCompletion = .pending(5)
    XCTAssertEqual(
      secondSpace.unmapAsync(
        guest: 0x20000, length: 0x2000,
        detach: { secondBacking.detach($0, $1) },
        begin: { _, _ in .pending(5) },
        completion: { secondCompletion },
        unpin: { secondBacking.unpin($0) }),
      .pending)
    XCTAssertTrue(secondBacking.pinned[secondPin] != nil)
    secondCompletion = .complete(5)
    XCTAssertEqual(
      secondSpace.unmapAsync(
        guest: 0x20000, length: 0x2000,
        detach: { secondBacking.detach($0, $1) },
        begin: { _, _ in .pending(5) },
        completion: { secondCompletion },
        unpin: { secondBacking.unpin($0) }),
      .complete)
    XCTAssertFalse(secondBacking.pinned[secondPin] != nil)
    if case .empty = secondSpace.mapping(at: 0x21000) {} else {
      XCTFail("completed asynchronous retirement left metadata")
    }
    secondCompletion = .idle
  }

  func testConfidentialMachineAdmitsOnlyWholeSharedRanges() {
    guard let geometry = ConfidentialGuestGeometry(
      pageBytes: 4096, privateLimit: UInt64(1) << 39, addressBits: 40)
    else {
      XCTFail("geometry construction failed")
      return
    }
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space(confidentialGeometry: geometry) else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x1000), .invalid,
      "ordinary stage-two memory cannot occupy the private half")
    XCTAssertEqual(
      map(&space, backing, guest: geometry.privateLimit - 4096, length: 8192), .invalid,
      "a mapping cannot straddle the private/shared boundary")
    XCTAssertEqual(map(&space, backing, guest: geometry.privateLimit), .mapped)
    guard case .occupied(let shared) = space.mapping(at: geometry.privateLimit) else {
      XCTFail("shared mapping missing")
      return
    }
    XCTAssertEqual(shared.start, geometry.privateLimit)
  }

  func testWriteTrapMutationSelectsTheContainingExtentExactly() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x10000, length: 0x2000, permissions: 3), .mapped)
    XCTAssertEqual(map(&space, backing, guest: 0x40000, length: 0x1000, permissions: 3), .mapped)
    var transitioned: [(guest: UInt64, length: UInt64, pin: UInt64, permissions: UInt64)] = []
    XCTAssertEqual(
      space.trapWrites(
        containing: 0x41000, enabled: true,
        detach: { backing.detach($0, $1) },
        invalidate: { _, _ in true },
        install: { guest, length, pin, permissions in
          transitioned.append((guest, length, pin, permissions))
          return true
        }),
      .applied)
    XCTAssertEqual(transitioned.count, 1)
    XCTAssertEqual(transitioned[0].guest, 0x40000)
    XCTAssertEqual(transitioned[0].length, 0x1000)
    XCTAssertEqual(transitioned[0].permissions, 1)
    guard case .occupied(let first) = space.mapping(at: 0x10000) else {
      XCTFail("first mapping missing")
      return
    }
    XCTAssertFalse(first.writeTrapped, "the unrelated mapping was not transitioned")
    guard case .occupied(let second) = space.mapping(at: 0x40000) else {
      XCTFail("second mapping missing")
      return
    }
    XCTAssertTrue(second.writeTrapped)
  }

  func testPageWriteTrackingIsGranularInsideAMultiPageExtent() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x10000, length: 0x3000, permissions: 3), .mapped)
    guard let firstInstall = backing.installed.first else {
      XCTFail("mapping was not installed")
      return
    }
    let pin = firstInstall.pin
    var changes: [(extent: UInt64, page: UInt64, pin: UInt64, permissions: UInt64)] = []
    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x11001, enabled: true,
        change: { extent, page, token, permissions in
          changes.append((extent: extent, page: page, pin: token, permissions: permissions))
          return true
        }),
      .applied)
    XCTAssertEqual(changes.count, 1)
    XCTAssertEqual(changes[0].extent, 0x10000)
    XCTAssertEqual(changes[0].page, 0x11000)
    XCTAssertEqual(changes[0].pin, pin)
    XCTAssertEqual(changes[0].permissions, 1)
    XCTAssertEqual(space.pageWriteTrap(at: 0x10000), .untrapped)
    XCTAssertEqual(space.pageWriteTrap(at: 0x11000), .trapped)
    XCTAssertEqual(space.pageWriteTrap(at: 0x12000), .untrapped)

    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x11000, enabled: true,
        change: { _, _, _, _ in
          XCTFail("re-arming an already trapped page invoked architecture")
          return false
        }),
      .applied)
    XCTAssertEqual(changes.count, 1)

    var markedPages: [UInt64] = []
    XCTAssertEqual(
      space.retryWriteForPage(
        at: 0x110ff,
        mark: { page in
          markedPages.append(page)
          return true
        },
        change: { extent, page, token, permissions in
          changes.append((extent: extent, page: page, pin: token, permissions: permissions))
          return true
        }),
      .writeAllowed)
    XCTAssertEqual(markedPages, [0x11])
    XCTAssertEqual(changes.count, 2)
    XCTAssertEqual(changes[1].page, 0x11000)
    XCTAssertEqual(changes[1].permissions, 3)
    XCTAssertEqual(space.pageWriteTrap(at: 0x11000), .untrapped)
    XCTAssertEqual(
      space.retryWriteForPage(
        at: 0x11000,
        mark: { _ in
          XCTFail("an untrapped write was logged again")
          return true
        },
        change: { _, _, _, _ in false }),
      .notTrapped)
    XCTAssertEqual(markedPages.count, 1)
  }

  func testPageWriteTrackingPreservesExecutePermission() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x30000, length: 0x1000, permissions: 7), .mapped)
    var permissionsSeen: [UInt64] = []
    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x30000, enabled: true,
        change: { _, _, _, permissions in
          permissionsSeen.append(permissions)
          return true
        }),
      .applied)
    XCTAssertEqual(
      space.retryWriteForPage(
        at: 0x30000,
        mark: { _ in true },
        change: { _, _, _, permissions in
          permissionsSeen.append(permissions)
          return true
        }),
      .writeAllowed)
    XCTAssertEqual(permissionsSeen, [5, 7])
  }

  func testDirtyLogRefusalAndTranslationFailurePreservePageWriteTrapEvidence() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x20000, length: 0x2000, permissions: 3), .mapped)
    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x21000, enabled: true, change: { _, _, _, _ in true }),
      .applied)

    var changeCount = 0
    XCTAssertEqual(
      space.retryWriteForPage(
        at: 0x21000,
        mark: { _ in false },
        change: { _, _, _, _ in
          changeCount += 1
          return true
        }),
      .dirtyLogRefused)
    XCTAssertEqual(changeCount, 0, "dirty backpressure must not alter translations")
    XCTAssertEqual(space.pageWriteTrap(at: 0x21000), .trapped)

    var marked = 0
    XCTAssertEqual(
      space.retryWriteForPage(
        at: 0x21000,
        mark: { _ in
          marked += 1
          return true
        },
        change: { _, _, _, _ in false }),
      .changeFailed)
    XCTAssertEqual(marked, 1, "the conservative dirty mark remains even when hardware refuses")
    XCTAssertEqual(space.pageWriteTrap(at: 0x21000), .trapped)
  }

  func testDirtyBitmapAndRingAdaptersConsumeSparsePageFaults() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    XCTAssertEqual(map(&space, backing, guest: 0x20000, length: 0x2000, permissions: 3), .mapped)
    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x21000, enabled: true, change: { _, _, _, _ in true }),
      .applied)

    var bitmapWords: [UInt64] = [0]
    let bitmap = DirtyPages(first: 0x20, pages: 2)
    XCTAssertEqual(
      bitmap.retryWrite(
        ipa: 0x21000, space: &space,
        load: { bitmapWords[Int($0)] },
        store: { bitmapWords[Int($0)] = $1 },
        change: { _, _, _, _ in true }),
      .writeAllowed)
    XCTAssertNotEqual(bitmapWords[0] & 2, 0)
    XCTAssertEqual(space.pageWriteTrap(at: 0x21000), .untrapped)

    XCTAssertEqual(
      space.trapWritesForPage(
        containing: 0x21000, enabled: true, change: { _, _, _, _ in true }),
      .applied)
    let ringWords = UnsafeMutablePointer<UInt64>.allocate(capacity: 128)
    ringWords.initialize(repeating: 0, count: 128)
    defer {
      ringWords.deinitialize(count: 128)
      ringWords.deallocate()
    }
    let ringStorage = UnsafeMutableBufferPointer(start: ringWords, count: 128)
    guard var ring = DirtyRing(storage: ringStorage, pages: 0x100) else {
      XCTFail("dirty-ring construction failed")
      return
    }
    for page in 0..<64 {
      XCTAssertTrue(ring.publish(firstPage: 0x40 + UInt64(page), count: 1))
    }
    var ringChanges = 0
    XCTAssertEqual(
      ring.retryWrite(
        ipa: 0x21000, space: &space,
        change: { _, _, _, _ in
          ringChanges += 1
          return true
        }),
      .dirtyLogRefused)
    XCTAssertEqual(ringChanges, 0)
    XCTAssertEqual(space.pageWriteTrap(at: 0x21000), .trapped)
    XCTAssertTrue(ring.drain(limit: 64) { _, _ in true })
    XCTAssertEqual(
      ring.retryWrite(
        ipa: 0x21000, space: &space, change: { _, _, _, _ in true }),
      .writeAllowed)
    XCTAssertEqual(space.pageWriteTrap(at: 0x21000), .untrapped)
    XCTAssertEqual(ring.used, 1)
  }

  func testTypedMappingDispatchUsesTheWholeAddressSpace() {
    let fixture = GuestAddressSpaceFixture()
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    let outcome = changeAddressSpaceMapping(
      TarwinCall.virtualMachineMap, &space, 0x60000, 0, 0x2000, 1 << 30, 3, 7,
      { backing.pin($0, $1) },
      { backing.install($0, $1, $2, $3) },
      { backing.unpin($0) },
      { backing.detach($0, $1) },
      { backing.shootdown($0, $1) })
    XCTAssertEqual(outcome, .map(.mapped))

    let partial = changeAddressSpaceMapping(
      TarwinCall.virtualMachineUnmap, &space, 0x60000, 0, 0x1000, 1 << 30, 3, 7,
      { backing.pin($0, $1) },
      { backing.install($0, $1, $2, $3) },
      { backing.unpin($0) },
      { backing.detach($0, $1) },
      { backing.shootdown($0, $1) })
    XCTAssertEqual(partial, .unmap(.notFound))
    guard case .occupied = space.mapping(at: 0x61000) else {
      XCTFail("a typed partial unmap mutated the extent")
      return
    }

    let exact = changeAddressSpaceMapping(
      TarwinCall.virtualMachineUnmap, &space, 0x60000, 0, 0x2000, 1 << 30, 3, 7,
      { backing.pin($0, $1) },
      { backing.install($0, $1, $2, $3) },
      { backing.unpin($0) },
      { backing.detach($0, $1) },
      { backing.shootdown($0, $1) })
    XCTAssertEqual(exact, .unmap(.unmapped))
    XCTAssertEqual(
      changeAddressSpaceMapping(
        0xffff, &space, 0, 0, 0x1000, 1 << 30, 3, 7,
        { backing.pin($0, $1) },
        { backing.install($0, $1, $2, $3) },
        { backing.unpin($0) },
        { backing.detach($0, $1) },
        { backing.shootdown($0, $1) }),
      .notMappingCall)
  }

  func testSparseRadixIndexAgreesWithAnIndependentPageModel() {
    let fixture = GuestAddressSpaceFixture(nodes: 512, extents: 64)
    guard var space = fixture.space(addressBits: 52) else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    var state: UInt64 = 0x9e3779b97f4a7c15
    func random() -> UInt64 {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return state >> 11
    }
    var model: [UInt64: Int] = [:]
    var extents: [(page: UInt64, pages: UInt64)] = []
    var chosenPages: [UInt64] = []
    let pageLimit = UInt64(1) << 40

    for attempt in 0..<48 {
      if attempt % 7 == 3, let existing = chosenPages.last {
        let guest = existing << 12
        XCTAssertEqual(
          map(&space, backing, guest: guest, length: 4096), .overlap,
          "an already occupied page must never be replaced")
        continue
      }
      let lengthPages: UInt64 = attempt % 5 == 0 ? 2 : 1
      var page = random() & (pageLimit - 3)
      var collision = false
      for probe in page..<(page + lengthPages) where model[probe] != nil {
        collision = true
      }
      if collision {
        page = (page &+ 257) & (pageLimit - 3)
        collision = false
        for probe in page..<(page + lengthPages) where model[probe] != nil {
          collision = true
        }
        if collision { continue }
      }
      let extentIndex = extents.count
      XCTAssertEqual(
        map(&space, backing, guest: page << 12, length: lengthPages << 12), .mapped)
      extents.append((page, lengthPages))
      chosenPages.append(page)
      for probe in page..<(page + lengthPages) { model[probe] = extentIndex }
    }
    XCTAssertGreaterThan(extents.count, 32)

    for (page, extentIndex) in model {
      let expected = extents[extentIndex]
      guard case .occupied(let actual) = space.mapping(at: (page << 12) + 257) else {
        XCTFail("sparse page missing from radix index")
        return
      }
      XCTAssertEqual(actual.start, expected.page << 12)
      XCTAssertEqual(actual.size, expected.pages << 12)
      XCTAssertEqual(actual.phase, .mapped)
    }

    for extentIndex in stride(from: 0, to: extents.count, by: 2) {
      let extent = extents[extentIndex]
      XCTAssertEqual(
        space.unmap(
          guest: extent.page << 12, length: extent.pages << 12,
          detach: { _, _ in true }, shootdown: { _, _ in true }, unpin: { _ in }),
        .unmapped)
      for page in extent.page..<(extent.page + extent.pages) {
        model.removeValue(forKey: page)
      }
    }
    for (page, extentIndex) in model {
      let expected = extents[extentIndex]
      guard case .occupied(let actual) = space.mapping(at: page << 12) else {
        XCTFail("unrelated sparse page was removed")
        return
      }
      XCTAssertEqual(actual.start, expected.page << 12)
    }
    for extentIndex in stride(from: 0, to: extents.count, by: 2) {
      let extent = extents[extentIndex]
      for page in extent.page..<(extent.page + extent.pages) {
        if case .empty = space.mapping(at: page << 12) {} else {
          XCTFail("retired sparse page remained visible")
          return
        }
      }
    }
  }

  func testMapUnmapCostDoesNotGrowWithUnrelatedMappingsOrHistory() {
    let fixture = GuestAddressSpaceFixture(nodes: 512, extents: 96)
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    for index in 0..<80 {
      let guest = UInt64(index + 1) << 22
      XCTAssertEqual(map(&space, backing, guest: guest, length: 4096), .mapped)
    }
    let target: UInt64 = 0xf0000000
    let iterations = 2_000
    let batch = 250
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = guestAddressClockNanoseconds()
    for iteration in 0..<iterations {
      let mapped = space.map(
        guest: target, offset: 0, length: 4096, memorySize: 1 << 30,
        permissions: 3, rights: 7,
        pinMemory: { _, _ in 0x9000 }, install: { _, _, _, _ in true }, unpin: { _ in })
      if mapped != .mapped { failures += 1 }
      let unmapped = space.unmap(
        guest: target, length: 4096,
        detach: { _, _ in true }, shootdown: { _, _ in true }, unpin: { _ in })
      if unmapped != .unmapped { failures += 1 }
      if (iteration + 1) % batch == 0 {
        let end = guestAddressClockNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("guest address-space map/unmap batch times (ns per \(batch) pairs): \(batchTimes)")
    XCTAssertLessThanOrEqual(late, max(early * 3, 1_000_000))
  }

  func testPageWriteTrapCostDoesNotGrowWithUnrelatedMappingsOrHistory() {
    let fixture = GuestAddressSpaceFixture(nodes: 512, extents: 96)
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    for index in 0..<80 {
      let guest = UInt64(index + 1) << 22
      XCTAssertEqual(map(&space, backing, guest: guest, length: 4096), .mapped)
    }
    let target: UInt64 = 41 << 22
    let iterations = 3_000
    let batch = 300
    var batchTimes: [UInt64] = []
    var failures = 0
    var start = guestAddressClockNanoseconds()
    for iteration in 0..<iterations {
      let enabled = iteration & 1 == 0
      let outcome = space.trapWritesForPage(
        containing: target, enabled: enabled, change: { _, _, _, _ in true })
      if outcome != .applied { failures += 1 }
      if (iteration + 1) % batch == 0 {
        let end = guestAddressClockNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("guest page write-trap batch times (ns per \(batch) transitions): \(batchTimes)")
    XCTAssertLessThanOrEqual(late, max(early * 3, 1_000_000))
  }

  func testLookupCostDoesNotGrowWithUnrelatedMappings() {
    let fixture = GuestAddressSpaceFixture(nodes: 512, extents: 96)
    guard var space = fixture.space() else {
      XCTFail("address-space construction failed")
      return
    }
    let backing = GuestAddressBacking()
    // Populate widely separated single-page extents. Their high radix slots
    // differ, so later lookup of the target cannot reuse a trivially shallow
    // tree nor be proportional to the number of live mappings.
    for index in 0..<80 {
      let guest = UInt64(index + 1) << 22
      XCTAssertEqual(map(&space, backing, guest: guest, length: 4096), .mapped)
    }
    let target: UInt64 = 41 << 22
    guard case .occupied = space.mapping(at: target) else {
      XCTFail("target mapping missing")
      return
    }

    let iterations = 4_000
    let batch = 500
    var batchTimes: [UInt64] = []
    var checksum: UInt64 = 0
    var start = guestAddressClockNanoseconds()
    for iteration in 0..<iterations {
      switch space.mapping(at: target + UInt64(iteration & 0xfff)) {
      case .occupied(let location): checksum &+= UInt64(location.slot) &+ location.start
      case .empty, .corrupt:
        XCTFail("live mapping lookup failed")
        return
      }
      if (iteration + 1) % batch == 0 {
        let end = guestAddressClockNanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertNotEqual(checksum, 0)
    let halves = batchTimes.count / 2
    let early = batchTimes[..<halves].sorted()[halves / 2]
    let late = batchTimes[halves...].sorted()[halves / 2]
    print("guest address-space lookup batch times (ns per \(batch) operations): \(batchTimes)")
    XCTAssertLessThanOrEqual(late, max(early * 3, 1_000_000))
  }
}
