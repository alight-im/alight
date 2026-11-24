import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Host pages aligned to a block of `1 << order` pages; page `n` is
/// filled with `n + 1`.
private final class AlignedPages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes = hostPageBytes()
  init(_ count: Int, order: Int) {
    base = UnsafeMutableRawPointer.allocate(
      byteCount: count * pageBytes, alignment: pageBytes << order)
    for index in 0..<count {
      (base + index * pageBytes).initializeMemory(
        as: UInt8.self, repeating: UInt8(truncatingIfNeeded: index + 1), count: pageBytes)
    }
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
}

/// Section 13.2 on the hosted translation hardware: a large page is one
/// entry and one cached translation, and the kernel splits and merges.
final class LargePageTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000
  private let small = 2
  private let big = 4

  private func make(cpus: Int = 1) throws -> (HostedMachine, HostedTranslationUnit) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, largePageOrders: [small, big]))
    return (machine, unit)
  }

  private func load(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
  }

  private func store(_ unit: HostedTranslationUnit, _ value: UInt8, _ address: UInt64) -> Bool {
    withUnsafeBytes(of: value) { unit.copyOut($0, to: address) }
  }

  func testAUnitTakesOnlyAscendingSizesInsideTheAddressRange() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertNil(HostedTranslationUnit(machine: machine, largePageOrders: [0]))
    XCTAssertNil(HostedTranslationUnit(machine: machine, largePageOrders: [4, 4]))
    XCTAssertNil(HostedTranslationUnit(machine: machine, largePageOrders: [4, 2]))
    XCTAssertNil(HostedTranslationUnit(machine: machine, largePageOrders: [60]))
    XCTAssertNil(
      HostedTranslationUnit(
        machine: machine,
        largePageOrders: Array(1...HostedTranslationUnit.maximumLargePageSizes + 1)))
    let plain = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let memory = AlignedPages(4, order: small)
    XCTAssertFalse(
      plain.makeTable().mapLarge(user, host: memory.base, order: small, access: .read),
      "a unit without large pages has none")
    let orders = HostedTranslationUnit.largePageOrders(forPageBytes: plain.pageBytes)
    let unit = try XCTUnwrap(HostedTranslationUnit(machine: machine, largePageOrders: orders))
    XCTAssertEqual(unit.makeTable().largePageOrders, orders)
  }

  func testALargePageIsOneTranslationForAllOfItsPages() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(4, order: small)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: small, access: [.read, .write]))
    XCTAssertEqual(table.mappedPageCount, 4)
    XCTAssertEqual(table.largePageCount(order: small), 1)
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 3))
      let before = unit.translationCacheCounts
      for index in 0..<4 { XCTAssertEqual(load(unit, user + UInt64(index) * page), UInt8(index + 1)) }
      XCTAssertNil(load(unit, user + 4 * page), "past its end")
      let after = unit.translationCacheCounts
      XCTAssertEqual(after.misses - before.misses, 2, "the first page and the one past the end")
      XCTAssertEqual(after.hits - before.hits, 3, "the other three pages")
      XCTAssertTrue(store(unit, 77, user + 3 * page + 5))
      XCTAssertEqual(
        unit.translationCacheCounts.misses, after.misses + 1, "the first store marks it dirty")
      XCTAssertTrue(store(unit, 77, user + 2 * page + 5))
      XCTAssertEqual(unit.translationCacheCounts.misses, after.misses + 1, "once for all of it")
    }
    XCTAssertEqual((memory.page(3) + 5).load(as: UInt8.self), 77)
  }

  func testALargePageNeedsAnAlignedEmptyBlockAndIsEditedWhole() throws {
    let (_, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(32, order: big)
    let table = unit.makeTable()
    XCTAssertFalse(table.mapLarge(user + page, host: memory.base, order: small, access: .read))
    XCTAssertFalse(table.mapLarge(user, host: memory.page(1), order: small, access: .read))
    XCTAssertFalse(table.mapLarge(user, host: memory.base, order: 3, access: .read))
    XCTAssertFalse(table.mapLarge(user, host: memory.base, order: small, access: .shadowStack))
    XCTAssertFalse(table.mapLarge(user, host: memory.base, order: small, access: []))

    XCTAssertTrue(table.map(user + page, host: memory.page(1), pageCount: 1, access: .read))
    XCTAssertFalse(
      table.mapLarge(user, host: memory.base, order: small, access: .read), "a page is inside")
    XCTAssertFalse(
      table.mapLarge(user, host: memory.base, order: big, access: .read), "a page is inside")
    XCTAssertEqual(table.unmap(user + page, pageCount: 1), 1)

    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: small, access: .read))
    XCTAssertFalse(table.mapLarge(user, host: memory.base, order: small, access: .read))
    XCTAssertFalse(
      table.mapLarge(user, host: memory.base, order: big, access: .read),
      "a smaller large page is inside")
    XCTAssertFalse(table.map(user + 2 * page, host: memory.page(9), pageCount: 1, access: .read))
    XCTAssertFalse(
      table.map(user + 3 * page, host: memory.page(9), pageCount: 2, access: .read),
      "the range starts in the large page")
    XCTAssertNil(table.unmap(user + page, pageCount: 1), "not part of a large page")
    XCTAssertNil(table.unmap(user + 3 * page, pageCount: 4))
    XCTAssertFalse(table.protect(user, pageCount: 4, access: [.read, .write]))
    XCTAssertEqual(table.mappedPageCount, 4, "nothing changed")

    XCTAssertFalse(table.unmapLarge(user, order: big))
    XCTAssertFalse(table.protectLarge(user, order: big, access: .read))
    XCTAssertTrue(table.unmapLarge(user, order: small))
    XCTAssertFalse(table.unmapLarge(user, order: small))
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: big, access: .read))
    XCTAssertFalse(
      table.mapLarge(user + 4 * page, host: memory.page(4), order: small, access: .read),
      "inside a larger one")
    XCTAssertEqual(table.mappedPageCount, 16)
    table.removeAll()
    XCTAssertEqual(table.mappedPageCount, 0)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 16, access: .read))
  }

  func testASplitLargePageStaysCachedWholeUntilItIsInvalidated() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(4, order: small)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: small, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertEqual(load(unit, user), 1)
      XCTAssertTrue(store(unit, 1, user))
      XCTAssertEqual(unit.staleTranslationCount, 0)

      XCTAssertFalse(table.split(user, order: small, into: small))
      XCTAssertFalse(table.split(user, order: big))
      XCTAssertTrue(table.split(user, order: small))
      XCTAssertFalse(table.split(user, order: small), "already split")
      XCTAssertEqual(table.largePageCount(order: small), 0)
      XCTAssertEqual(table.mappedPageCount, 4)
      XCTAssertEqual(unit.staleTranslationCount, 1, "the large page is still cached")

      XCTAssertEqual(table.unmap(user + 2 * page, pageCount: 1), 1)
      XCTAssertEqual(load(unit, user + 2 * page), 3, "reached through the cached large page")
      XCTAssertTrue(store(unit, 50, user + 2 * page))

      // Invalidating any page of it drops the whole cached large page.
      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user + 2 * page, pageCount: 1))
      XCTAssertEqual(unit.staleTranslationCount, 0)
      XCTAssertNil(load(unit, user + 2 * page))
      XCTAssertEqual(load(unit, user + page), 2)
      XCTAssertEqual(load(unit, user + 3 * page), 4)
      XCTAssertEqual(unit.translationConflictCount(cpu: 0), 0)
    }
  }

  func testMergingNeedsAWholeContiguousUniformBlock() throws {
    let (_, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(12, order: small)
    let table = unit.makeTable()
    XCTAssertFalse(table.merge(user, order: small), "nothing there")
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 3, access: .read))
    XCTAssertFalse(table.merge(user, order: small), "a page is missing")
    XCTAssertTrue(table.map(user + 3 * page, host: memory.page(7), pageCount: 1, access: .read))
    XCTAssertFalse(table.merge(user, order: small), "not contiguous")
    XCTAssertEqual(table.unmap(user + 3 * page, pageCount: 1), 1)
    XCTAssertTrue(table.map(user + 3 * page, host: memory.page(3), pageCount: 1, access: [.read, .write]))
    XCTAssertFalse(table.merge(user, order: small), "not one access")
    XCTAssertTrue(table.protect(user + 3 * page, pageCount: 1, access: .read))
    XCTAssertFalse(table.merge(user + page, order: small), "not a block's address")
    XCTAssertFalse(table.merge(user, order: 3), "not a size of the unit")
    XCTAssertTrue(table.merge(user, order: small))
    XCTAssertFalse(table.merge(user, order: small), "already one")
    XCTAssertEqual(table.largePageCount(order: small), 1)
    XCTAssertEqual(table.mappedPageCount, 4)

    // Contiguous, but the host memory is not aligned to the block.
    let other = user + 16 * page
    XCTAssertTrue(table.map(other, host: memory.page(5), pageCount: 4, access: .read))
    XCTAssertFalse(table.merge(other, order: small))
    XCTAssertEqual(table.mappedPageCount, 8)
  }

  func testAMergeWithoutInvalidationIsAConflictOnTheCPUThatCachedAPage() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(4, order: small)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 4, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertEqual(load(unit, user + page), 2, "cached as a page")
      XCTAssertTrue(table.merge(user, order: small))
      XCTAssertEqual(unit.staleTranslationCount, 1)
      XCTAssertEqual(load(unit, user + page), 2, "still the cached page alone")
      XCTAssertEqual(load(unit, user + 2 * page), 3, "now the large page is cached too")
      XCTAssertNil(load(unit, user + page), "two translations of one address")
      XCTAssertFalse(store(unit, 9, user + page))
      XCTAssertEqual(unit.translationConflictCount(cpu: 0), 2)
      XCTAssertEqual(load(unit, user + 3 * page), 4, "no page was cached for this one")

      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user, pageCount: 4))
      XCTAssertEqual(unit.staleTranslationCount, 0)
      XCTAssertEqual(load(unit, user + page), 2)
      XCTAssertEqual(unit.translationConflictCount(cpu: 0), 2)
    }
    XCTAssertNil(unit.translationConflictCount(cpu: 1))
  }

  func testALargePageSplitsIntoSmallerLargePagesAndMergesBack() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(16, order: big)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: big, access: .read))
    XCTAssertTrue(table.split(user, order: big, into: small))
    XCTAssertEqual(table.largePageCount(order: big), 0)
    XCTAssertEqual(table.largePageCount(order: small), 4)
    XCTAssertEqual(table.mappedPageCount, 16)
    XCTAssertTrue(table.split(user + 4 * page, order: small))
    XCTAssertTrue(table.protect(user + 5 * page, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 0))
      for index in 0..<16 { XCTAssertEqual(load(unit, user + UInt64(index) * page), UInt8(index + 1)) }
      XCTAssertTrue(store(unit, 60, user + 5 * page))
      XCTAssertFalse(store(unit, 60, user + 6 * page))
      XCTAssertFalse(store(unit, 60, user + 9 * page))
      XCTAssertTrue(unit.invalidateLocalAll())
    }
    XCTAssertFalse(table.merge(user, order: big), "one page differs")
    XCTAssertTrue(table.protect(user + 5 * page, pageCount: 1, access: .read))
    XCTAssertTrue(table.merge(user, order: big), "pages and smaller large pages together")
    XCTAssertEqual(table.largePageCount(order: big), 1)
    XCTAssertEqual(table.largePageCount(order: small), 0)
    XCTAssertEqual(table.mappedPageCount, 16)
    machine.run(cpu: 0) {
      XCTAssertEqual(load(unit, user + 15 * page), 16)
      XCTAssertEqual(unit.translationConflictCount(cpu: 0), 0)
    }
  }

  func testProtectingALargePageTakesEffectOnInvalidation() throws {
    let (machine, unit) = try make(cpus: 2)
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(4, order: small)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: small, access: [.read, .write]))
    machine.run(cpu: 1) {
      XCTAssertTrue(unit.install(table, identifier: 5))
      XCTAssertTrue(store(unit, 40, user + page))
    }
    XCTAssertTrue(table.protectLarge(user, order: small, access: .read))
    XCTAssertEqual(unit.staleTranslationCount(cpu: 1), 1)
    machine.run(cpu: 1) { XCTAssertTrue(store(unit, 41, user + 3 * page), "still cached writable") }
    machine.run(cpu: 0) {
      // A broadcast for one page inside it reaches the other CPU's large page.
      XCTAssertTrue(unit.invalidateBroadcast(identifier: 5, address: user + 2 * page, pageCount: 1))
    }
    XCTAssertEqual(unit.staleTranslationCount, 0)
    machine.run(cpu: 1) {
      XCTAssertFalse(store(unit, 42, user + 3 * page))
      XCTAssertEqual(load(unit, user + 3 * page), 41)
    }
    XCTAssertTrue(table.unmapLarge(user, order: small))
    XCTAssertEqual(unit.staleTranslationCount(cpu: 1), 1)
    machine.run(cpu: 1) {
      // A range larger than the cache is invalidated by reading the cache.
      XCTAssertTrue(unit.invalidateLocal(identifier: 5, address: 0, pageCount: 1 << 20))
      XCTAssertNil(load(unit, user))
    }
    XCTAssertEqual(unit.staleTranslationCount, 0)
  }

  func testADeviceBoundToTheTablesReachesALargePage() throws {
    let (_, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = AlignedPages(4, order: small)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: small, access: [.read, .write]))
    let iommu = try XCTUnwrap(HostedIOMMU())
    let domain = try XCTUnwrap(iommu.createDomain())
    XCTAssertTrue(iommu.attach(device: 1, to: domain))
    XCTAssertTrue(iommu.enableSharedAddressing(device: 1, outstandingPageRequests: 1))
    XCTAssertTrue(iommu.bind(device: 1, pasid: 2, table: table))
    var byte: UInt8 = 0
    let transfer = withUnsafeMutableBytes(of: &byte) {
      iommu.deviceRead(device: 1, pasid: 2, address: user + 2 * page, into: $0)
    }
    XCTAssertEqual(transfer, HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(byte, 3)
  }
}
