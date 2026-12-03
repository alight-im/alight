import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Host pages aligned to a block of `1 << order` pages, zeroed.
private final class MarkedPages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes = hostPageBytes()
  init(_ count: Int, order: Int = 0) {
    base = UnsafeMutableRawPointer.allocate(
      byteCount: count * pageBytes, alignment: pageBytes << order)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }
  deinit { base.deallocate() }
  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }
  func byte(_ index: Int) -> UInt8 { page(index).load(as: UInt8.self) }
}

/// The access and dirty marks of the hosted translation hardware, which
/// reclaim, compression, swap and purgeable memory choose pages by
/// (sections 13.6 to 13.8 and 13.10).
final class PageMarkTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000
  private let order = 2

  private func make(
    cpus: Int = 1, hardwareMarks: Bool = true
  ) throws -> (HostedMachine, HostedTranslationUnit) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
    let unit = try XCTUnwrap(
      HostedTranslationUnit(machine: machine, largePageOrders: [order], hardwareMarks: hardwareMarks))
    return (machine, unit)
  }

  private func load(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
  }

  private func store(_ unit: HostedTranslationUnit, _ value: UInt8, _ address: UInt64) -> Bool {
    withUnsafeBytes(of: value) { unit.copyOut($0, to: address) }
  }

  /// The pages of a range that have any of `marks`, by index.
  private func collect(
    _ table: HostedTranslationTable, _ marks: HostedPageMarks, _ address: UInt64, _ count: Int,
    clear: Bool = false
  ) -> [Int]? {
    var words = [UInt64](repeating: ~0, count: (count + 63) / 64)
    let found = words.withUnsafeMutableBufferPointer {
      table.collectMarks(marks, address: address, pageCount: count, clear: clear, into: $0)
    }
    guard let found else { return nil }
    let pages = (0..<count).filter { words[$0 / 64] >> UInt64($0 % 64) & 1 == 1 }
    XCTAssertEqual(pages.count, found)
    return pages
  }

  func testALoadMarksThePageAccessedAndAStoreMarksItDirty() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let memory = MarkedPages(4)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 4, access: [.read, .write]))
    XCTAssertEqual(table.marks(at: user), [], "mapping marks nothing")
    XCTAssertNil(table.marks(at: user + 4 * page), "nothing is mapped there")
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertNotNil(load(unit, user + page))
      XCTAssertTrue(store(unit, 7, user + 2 * page + 5))
    }
    XCTAssertEqual(table.marks(at: user), [])
    XCTAssertEqual(table.marks(at: user + page), .accessed)
    XCTAssertEqual(table.marks(at: user + 2 * page + 5), [.accessed, .dirty])
    XCTAssertEqual(table.accessedPageCount, 2)
    XCTAssertEqual(table.dirtyPageCount, 1)
    XCTAssertEqual(collect(table, .accessed, user, 4), [1, 2])
    XCTAssertEqual(collect(table, .dirty, user, 4), [2])
    XCTAssertEqual(collect(table, [.accessed, .dirty], user, 4), [1, 2])
  }

  func testARefusedAccessMarksNothing() throws {
    let (machine, unit) = try make()
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertFalse(store(unit, 1, user))
    }
    XCTAssertEqual(table.marks(at: user), [])
    XCTAssertEqual(memory.byte(0), 0)
  }

  func testAStoreAfterALoadWalksAgainToMarkThePageDirty() throws {
    let (machine, unit) = try make()
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertNotNil(load(unit, user))
      let walks = unit.translationCacheCounts.misses
      XCTAssertTrue(store(unit, 3, user))
      XCTAssertGreaterThan(unit.translationCacheCounts.misses, walks)
      XCTAssertEqual(table.marks(at: user), [.accessed, .dirty])
      // Once cached dirty, stores no longer look at the tables.
      let after = unit.translationCacheCounts.misses
      XCTAssertTrue(store(unit, 4, user))
      XCTAssertEqual(unit.translationCacheCounts.misses, after)
    }
  }

  func testClearedMarksAreNotSetAgainByACPUThatCachedThePageUntilItInvalidates() throws {
    let (machine, unit) = try make()
    let memory = MarkedPages(2)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 2, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertTrue(store(unit, 1, user))
      XCTAssertEqual(collect(table, [.accessed, .dirty], user, 2, clear: true), [0])
      XCTAssertEqual(table.marks(at: user), [])
      XCTAssertEqual(table.dirtyPageCount, 0)

      // The store reaches the page and the tables do not show it.
      XCTAssertTrue(store(unit, 2, user))
      XCTAssertEqual(memory.byte(0), 2)
      XCTAssertEqual(table.marks(at: user), [], "a store the kernel never sees")

      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user, pageCount: 1))
      XCTAssertNotNil(load(unit, user))
      XCTAssertEqual(table.marks(at: user), .accessed)
      XCTAssertTrue(store(unit, 3, user))
      XCTAssertEqual(table.marks(at: user), [.accessed, .dirty])
    }
  }

  func testClearingOneMarkLeavesTheOther() throws {
    let (machine, unit) = try make()
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertTrue(store(unit, 1, user))
    }
    XCTAssertEqual(collect(table, .accessed, user, 1, clear: true), [0])
    XCTAssertEqual(table.marks(at: user), .dirty)
    XCTAssertEqual(collect(table, .accessed, user, 1, clear: true), [])
    XCTAssertEqual(table.accessedPageCount, 0)
    XCTAssertEqual(table.dirtyPageCount, 1)
  }

  func testMarksStayWithAPageWhoseAccessChangesAndGoWhenItIsUnmapped() throws {
    let (machine, unit) = try make()
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertTrue(store(unit, 1, user))
    }
    XCTAssertTrue(table.protect(user, pageCount: 1, access: .read))
    XCTAssertEqual(table.marks(at: user), [.accessed, .dirty], "what was written still is")
    XCTAssertEqual(table.unmap(user, pageCount: 1), 1)
    XCTAssertEqual(table.accessedPageCount, 0)
    XCTAssertEqual(table.dirtyPageCount, 0)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))
    XCTAssertEqual(table.marks(at: user), [], "a new mapping starts unmarked")
  }

  func testALargePageHasOneSetOfMarksWhichASplitHandsOnAndAMergeGathers() throws {
    let (machine, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let count = 1 << order
    let memory = MarkedPages(count, order: order)
    let table = unit.makeTable()
    XCTAssertTrue(table.mapLarge(user, host: memory.base, order: order, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertTrue(store(unit, 1, user + page))
    }
    XCTAssertEqual(table.marks(at: user + 3 * page), [.accessed, .dirty], "the whole large page")
    XCTAssertEqual(table.dirtyPageCount, count)
    XCTAssertEqual(collect(table, .dirty, user, count), Array(0..<count))
    XCTAssertNil(collect(table, .dirty, user, count, clear: true), "cleared as a large page")
    XCTAssertEqual(table.dirtyPageCount, count)

    XCTAssertEqual(table.clearMarksLarge(.accessed, address: user, order: order), .accessed)
    XCTAssertEqual(table.clearMarksLarge(.accessed, address: user, order: order), [])
    XCTAssertNil(table.clearMarksLarge(.accessed, address: user + UInt64(count) * page, order: order))

    XCTAssertTrue(table.split(user, order: order))
    for index in 0..<count {
      XCTAssertEqual(table.marks(at: user + UInt64(index) * page), .dirty)
    }
    XCTAssertEqual(collect(table, .dirty, user, count, clear: true), Array(0..<count))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user, pageCount: count))
      XCTAssertNotNil(load(unit, user))
      XCTAssertTrue(store(unit, 2, user + 2 * page))
      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user, pageCount: count))
    }
    XCTAssertEqual(collect(table, .accessed, user, count), [0, 2])
    XCTAssertTrue(table.merge(user, order: order))
    XCTAssertEqual(table.marks(at: user + page), [.accessed, .dirty], "what any page of it had")
    XCTAssertEqual(table.accessedPageCount, count)
    XCTAssertEqual(table.dirtyPageCount, count)
  }

  func testTheKernelCanMarkPagesItself() throws {
    let (_, unit) = try make()
    let page = UInt64(unit.pageBytes)
    let count = 1 << order
    let memory = MarkedPages(2 * count, order: order)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 2, access: [.read, .write]))
    XCTAssertFalse(
      table.setMarks(.accessed, address: user, pageCount: 3), "a page of the range is not mapped")
    XCTAssertEqual(table.accessedPageCount, 0)
    XCTAssertTrue(table.setMarks(.dirty, address: user + page, pageCount: 1))
    XCTAssertTrue(table.setMarks(.accessed, address: user, pageCount: 2))
    XCTAssertEqual(table.marks(at: user), .accessed)
    XCTAssertEqual(table.marks(at: user + page), [.accessed, .dirty])

    let large = user + UInt64(count) * page
    XCTAssertFalse(table.setMarksLarge(.accessed, address: large, order: order))
    XCTAssertTrue(table.mapLarge(large, host: memory.page(count), order: order, access: .read))
    XCTAssertFalse(table.setMarks(.accessed, address: large, pageCount: 1), "not a single page")
    XCTAssertTrue(table.setMarksLarge(.accessed, address: large, order: order))
    XCTAssertEqual(table.accessedPageCount, 2 + count)
  }

  func testWithoutHardwareMarksAnAccessWaitsForTheKernelToMarkThePage() throws {
    let (machine, unit) = try make(hardwareMarks: false)
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertFalse(table.hardwareMarks)
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertNil(load(unit, user))
      XCTAssertEqual(unit.markFaultCount(cpu: 0), 1)
      XCTAssertEqual(table.marks(at: user), [], "the hardware marks nothing")

      XCTAssertTrue(table.setMarks(.accessed, address: user, pageCount: 1))
      XCTAssertNotNil(load(unit, user))
      XCTAssertFalse(store(unit, 1, user), "not dirty yet")
      XCTAssertEqual(unit.markFaultCount(cpu: 0), 2)
      XCTAssertEqual(memory.byte(0), 0)

      XCTAssertTrue(table.setMarks(.dirty, address: user, pageCount: 1))
      XCTAssertTrue(store(unit, 1, user))
      XCTAssertEqual(memory.byte(0), 1)
      XCTAssertEqual(unit.markFaultCount(cpu: 0), 2)

      // A page the tables do not allow is a fault of another kind.
      XCTAssertTrue(table.protect(user, pageCount: 1, access: .read))
      XCTAssertTrue(unit.invalidateLocal(identifier: 1, address: user, pageCount: 1))
      XCTAssertFalse(store(unit, 2, user))
      XCTAssertEqual(unit.markFaultCount(cpu: 0), 2)
    }
    let (_, marking) = try make()
    XCTAssertTrue(marking.hardwareMarks)
    XCTAssertNil(marking.markFaultCount(cpu: 1))
  }

  func testEachCPUMarksThroughItsOwnCache() throws {
    let (machine, unit) = try make(cpus: 2)
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      XCTAssertTrue(store(unit, 1, user))
    }
    XCTAssertEqual(collect(table, [.accessed, .dirty], user, 1, clear: true), [0])
    // CPU 1 never cached the page: its store is seen. CPU 0's is not.
    let address = user
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      XCTAssertTrue(unit.install(table, identifier: 1))
      let value: UInt8 = 2
      XCTAssertTrue(withUnsafeBytes(of: value) { unit.copyOut($0, to: address) })
    })
    other.join()
    XCTAssertEqual(table.marks(at: user), [.accessed, .dirty])
    XCTAssertEqual(collect(table, [.accessed, .dirty], user, 1, clear: true), [0])
    machine.run(cpu: 0) { XCTAssertTrue(store(unit, 3, user)) }
    XCTAssertEqual(table.marks(at: user), [])
  }

  func testABadRangeOrASmallBitmapReadsNothing() throws {
    let (_, unit) = try make()
    let memory = MarkedPages(1)
    let table = unit.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: .read))
    XCTAssertTrue(table.setMarks(.accessed, address: user, pageCount: 1))
    XCTAssertNil(collect(table, .accessed, user + 1, 1))
    XCTAssertNil(collect(table, .accessed, user, 0))
    var word: UInt64 = 0
    let small = withUnsafeMutablePointer(to: &word) {
      table.collectMarks(
        .accessed, address: user, pageCount: 65, clear: true,
        into: UnsafeMutableBufferPointer(start: $0, count: 1))
    }
    XCTAssertNil(small)
    XCTAssertEqual(table.marks(at: user), .accessed)
    XCTAssertFalse(table.setMarks(.accessed, address: user + 1, pageCount: 1))
  }

  // MARK: Devices that share the address space (section 13.12)

  func testADeviceThatSharesTheAddressSpaceMarksThePagesItReaches() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 4))
    let translation = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let unit = try XCTUnwrap(HostedIOMMU(machine: machine, faultLine: 0))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain, translationCache: true))
    XCTAssertTrue(unit.enableSharedAddressing(device: 1, pasidBits: 8, outstandingPageRequests: 4))
    let page = UInt64(unit.pageBytes)
    let memory = MarkedPages(2)
    let table = translation.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 2, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 3, table: table))

    var byte: UInt8 = 0
    let read = withUnsafeMutableBytes(of: &byte) {
      unit.deviceRead(device: 1, pasid: 3, address: user, into: $0)
    }
    XCTAssertEqual(read, HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(table.marks(at: user), .accessed)
    func write(_ value: UInt8, _ address: UInt64) -> HostedSharedTransfer {
      withUnsafeBytes(of: value) { unit.deviceWrite(device: 1, pasid: 3, address: address, from: $0) }
    }
    // The page was cached for the read: the write walks again to mark it.
    XCTAssertEqual(write(5, user), HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(write(6, user + page), HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(table.marks(at: user), [.accessed, .dirty])
    XCTAssertEqual(table.marks(at: user + page), [.accessed, .dirty])
    XCTAssertEqual(table.dirtyPageCount, 2)
    XCTAssertNil(unit.takeFault())
  }

  func testWithoutHardwareMarksADeviceAsksTheKernelForAPageThatLacksAMark() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 4))
    let translation = try XCTUnwrap(HostedTranslationUnit(machine: machine, hardwareMarks: false))
    let unit = try XCTUnwrap(HostedIOMMU(machine: machine, faultLine: 0))
    let domain = try XCTUnwrap(unit.createDomain())
    XCTAssertTrue(unit.attach(device: 1, to: domain))
    XCTAssertTrue(unit.enableSharedAddressing(device: 1, pasidBits: 8, outstandingPageRequests: 4))
    let memory = MarkedPages(1)
    let table = translation.makeTable()
    XCTAssertTrue(table.map(user, host: memory.base, pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(unit.bind(device: 1, pasid: 3, table: table))
    func write(_ value: UInt8) -> HostedSharedTransfer {
      withUnsafeBytes(of: value) { unit.deviceWrite(device: 1, pasid: 3, address: user, from: $0) }
    }
    XCTAssertEqual(write(5).byteCount, 0)
    XCTAssertEqual(memory.byte(0), 0)
    XCTAssertEqual(table.marks(at: user), [])
    XCTAssertTrue(table.setMarks([.accessed, .dirty], address: user, pageCount: 1))
    // The request the device raised is answered or not; the tables now
    // give the access either way.
    _ = unit.takePageRequest()
    XCTAssertEqual(write(5), HostedSharedTransfer(byteCount: 1, end: .complete))
    XCTAssertEqual(memory.byte(0), 5)
  }
}
