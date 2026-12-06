import Foundation
import TarwinArchHostedMachine
import XCTest

@testable import TarwinArchHostedMM
@testable import TarwinMM

/// A contiguous hosted validation physical memory. Table frames occupy its
/// first 2 MiB. Leaf memory after them is contiguous and aligned for every
/// large-page profile because the host allocation is padded up to the profile's
/// largest translation alignment. Physical addresses are synthetic, while the
/// direct map supplies the real contiguous host storage they name.
private final class ValidationRAM: TableFrameSource, @unchecked Sendable {
  let hostBase: UnsafeMutableRawPointer
  let allocationBase: UnsafeMutableRawPointer
  let allocationBytes: Int
  let byteCount: Int
  let pageBytes: Int
  let physicalBase: UInt64
  let tableBytes: Int
  private var nextTable: UInt64
  private var freeTables: [UInt64] = []

  init(pageBytes: Int, leafPages: Int) {
    self.pageBytes = pageBytes
    tableBytes = 2 * 1024 * 1024
    byteCount = tableBytes + leafPages * pageBytes
    // The hosted table model requires the host address of a large
    // translation to have the translation's alignment. Padding the
    // allocation and choosing a 1 GiB physical base gives the direct map
    // the same residue as physical memory even for the largest profile.
    let hostAlignment = pageBytes == 4096 ? 1 << 30 : 32 << 20
    allocationBytes = byteCount + hostAlignment
    physicalBase = 1 << 30
    allocationBase = UnsafeMutableRawPointer.allocate(
      byteCount: allocationBytes, alignment: pageBytes)
    let aligned = (UInt(bitPattern: allocationBase) + UInt(hostAlignment - 1))
      & ~UInt(hostAlignment - 1)
    hostBase = UnsafeMutableRawPointer(bitPattern: aligned)!
    hostBase.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    nextTable = physicalBase
  }

  deinit { allocationBase.deallocate() }

  var physicalEnd: UInt64 { physicalBase + UInt64(byteCount) }
  var directMapBase: UInt { UInt(bitPattern: hostBase) }
  var leafBase: UInt64 { physicalBase + UInt64(tableBytes) }

  func allocateTableFrame() -> UInt64? {
    if let reused = freeTables.popLast() { return reused }
    guard nextTable + UInt64(pageBytes) <= leafBase else { return nil }
    defer { nextTable += UInt64(pageBytes) }
    return nextTable
  }

  func releaseTableFrame(_ physical: UInt64) {
    freeTables.append(physical)
  }

  func leafPhysical(_ index: Int) -> UInt64 {
    leafBase + UInt64(index * pageBytes)
  }

  func hostAddress(_ physical: UInt64) -> UnsafeMutableRawPointer {
    hostBase + Int(physical - physicalBase)
  }

  func writeLeaf(_ index: Int, firstByte: UInt8) {
    hostAddress(leafPhysical(index)).storeBytes(of: firstByte, as: UInt8.self)
  }
}

private func makePortMemory(
  machine: HostedMachine,
  unit: HostedTranslationUnit,
  hostedTable: HostedTranslationTable,
  format: HostedTranslationFormat,
  ram: ValidationRAM,
  identifier: UInt16
) -> HostedUserTableMemory<
  HostedTranslationFormat, ValidationRAM, DirectMapEntryWriter, HostedUserInvalidator
>? {
  let invalidator = HostedUserInvalidator(unit: unit, identifier: identifier)
  guard let invalidator else { return nil }
  return unsafe HostedUserTableMemory(
    format: format,
    unit: unit,
    hostedTable: hostedTable,
    frames: ram,
    writer: DirectMapEntryWriter(),
    invalidator: invalidator,
    directMapBase: ram.directMapBase,
    physicalBase: ram.physicalBase,
    physicalEnd: ram.physicalEnd)
}

/// The production radix-table format port: `UserPageTable` edits are the
/// only source of hosted mappings, while accesses and stale-cache evidence
/// come from the hosted machine rather than from a parallel test oracle.
final class UserTableMemoryTests: XCTestCase {
  private let user: UInt64 = 0x4000_0000

  private func load(_ unit: HostedTranslationUnit, _ address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return withUnsafeMutableBytes(of: &byte) { unit.copyIn(from: address, to: $0) } ? byte : nil
  }

  private func store(
    _ unit: HostedTranslationUnit, _ byte: UInt8, to address: UInt64
  ) -> Bool {
    var byte = byte
    return withUnsafeBytes(of: &byte) { unit.copyOut($0, to: address) }
  }

  private func machineAndPort(leafPages: Int = 80) throws -> (
    machine: HostedMachine,
    unit: HostedTranslationUnit,
    table: HostedTranslationTable,
    format: HostedTranslationFormat,
    ram: ValidationRAM
  ) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let probe = try XCTUnwrap(HostedTranslationUnit(machine: machine))
    let pageBytes = probe.pageBytes
    let unit = try XCTUnwrap(
      HostedTranslationUnit(
        machine: machine,
        largePageOrders: HostedTranslationUnit.largePageOrders(forPageBytes: pageBytes)))
    let format = try XCTUnwrap(HostedTranslationFormat(pageShift: unit.pageBytes.trailingZeroBitCount))
    return (machine, unit, unit.makeTable(), format, ValidationRAM(pageBytes: unit.pageBytes, leafPages: leafPages))
  }

  func testHostedFormatRoundTripsLeavesAndRejectsReservedEvidence() throws {
    let (_, unit, _, format, _) = try machineAndPort()
    let physical = UInt64(0x1000_0000 + 2 * 1024 * 1024)
    let plain = TranslationLeaf(
      physical: physical, writable: true, executable: false, cachePolicy: .writeCombining)
    let encoded = format.leaf(plain, depth: 0, grouped: false)
    XCTAssertNotEqual(encoded, 0)
    XCTAssertEqual(format.kind(encoded, depth: 0), .leaf)
    let decoded = try XCTUnwrap(format.decode(encoded, depth: 0, index: 0))
    XCTAssertEqual(decoded.leaf, plain)
    XCTAssertFalse(decoded.grouped)
    XCTAssertTrue(format.leafAccessed(encoded, depth: 0))
    XCTAssertFalse(format.leafAccessed(format.clearingLeafAccess(encoded, depth: 0), depth: 0))

    let executable = TranslationLeaf(physical: physical, writable: false, executable: true)
    XCTAssertNotEqual(format.leaf(executable, depth: 0, grouped: false), 0)
    let tagged = TranslationLeaf(physical: physical, writable: false, executable: false, tagged: true)
    if format.architecture == .x64 {
      XCTAssertEqual(format.leaf(tagged, depth: 0, grouped: false), 0)
    } else {
      XCTAssertNotEqual(format.leaf(tagged, depth: 0, grouped: false), 0)
    }
    XCTAssertEqual(
      format.leaf(
        TranslationLeaf(physical: physical, writable: true, executable: true), depth: 0,
        grouped: false),
      0,
      "the hosted format never encodes writable-and-executable user memory")
    XCTAssertNil(format.kind(encoded | (1 << 10), depth: 0), "a reserved low bit is not evidence")
    XCTAssertNil(format.kind(encoded | (1 << 63), depth: 0), "a reserved high bit is not evidence")

    if format.pageShift == 14 {
      XCTAssertEqual(format.groupEntries(depth: 0), 128)
      XCTAssertEqual(format.largePage(.aarch64Contiguous2MiB)?.depth, 0)
      XCTAssertEqual(format.largePage(.aarch64Contiguous2MiB)?.grouped, true)
      XCTAssertEqual(format.largePage(.aarch64Block32MiB)?.depth, 1)
      let blockPhysical = UInt64(1 << 30)
      XCTAssertNotEqual(
        format.leaf(
          TranslationLeaf(physical: blockPhysical, writable: false, executable: false, tagged: true),
          depth: 1, grouped: false),
        0,
        "the aarch64 profile encodes tagged blocks even though the hosted machine pages them")
    } else {
      XCTAssertEqual(format.largePage(.x64Page2MiB)?.depth, 1)
      XCTAssertEqual(format.largePage(.x64Page1GiB)?.depth, 2)
    }
    XCTAssertEqual(unit.pageBytes, 1 << format.pageShift)
  }

  func testProductionPublicationAndRemovalDriveTheHostedTranslationCache() throws {
    let (machine, unit, hostedTable, format, ram) = try machineAndPort()
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 1)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)
    ram.writeLeaf(16, firstByte: 0x5d)

    let published = pages.publish(
      virtual: user,
      leaf: TranslationLeaf(physical: ram.leafPhysical(16), writable: false, executable: false),
      memory: &memory)
    XCTAssertEqual(published, .done)
    XCTAssertEqual(hostedTable.mappedPageCount, 1)
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 1))
      XCTAssertEqual(load(unit, user), 0x5d)
    }

    let removed = pages.remove(base: user, size: UInt64(unit.pageBytes), memory: &memory)
    XCTAssertEqual(removed, .done)
    XCTAssertEqual(hostedTable.mappedPageCount, 0)
    XCTAssertGreaterThan(memory.invalidations, 0)
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, user), "the production removal and shootdown make the page fault")
    }
    XCTAssertTrue(memory.intact)
    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
    XCTAssertEqual(memory.liveTables, 0)
  }

  func testProductionWriteRevocationEndsWriteAccessThroughCachedTranslations() throws {
    let (machine, unit, hostedTable, format, ram) = try machineAndPort()
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 2)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)
    let published = pages.publish(
      virtual: user,
      leaf: TranslationLeaf(physical: ram.leafPhysical(17), writable: true, executable: false),
      memory: &memory)
    XCTAssertEqual(published, .done)

    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 2))
      XCTAssertTrue(store(unit, 0xa6, to: user))
    }
    XCTAssertEqual(ram.hostAddress(ram.leafPhysical(17)).load(as: UInt8.self), 0xa6)

    let revoked = pages.revokeWrite(base: user, size: UInt64(unit.pageBytes), memory: &memory)
    XCTAssertEqual(revoked, .done)
    machine.run(cpu: 0) {
      XCTAssertFalse(store(unit, 0x77, to: user), "the revoked write permission faults")
      XCTAssertEqual(load(unit, user), 0xa6, "read authority remains")
    }
    XCTAssertEqual(ram.hostAddress(ram.leafPhysical(17)).load(as: UInt8.self), 0xa6)
    XCTAssertTrue(memory.intact)
    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
  }

  /// Hardware access evidence lives in the hosted translation table rather
  /// than in the shadow radix memory. A production aging scan must still see
  /// it through table-memory loads: a page used after one scan is hot in the
  /// next, while a page not used again is cold.
  func testHostedAccessWalksBecomeProductionAccessEvidence() throws {
    let (machine, unit, hostedTable, format, ram) = try machineAndPort()
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 6)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)
    let published = pages.publish(
      virtual: user,
      leaf: TranslationLeaf(physical: ram.leafPhysical(19), writable: false, executable: false),
      memory: &memory)
    XCTAssertEqual(published, .done)
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 6))
      ram.writeLeaf(19, firstByte: 0x7a)
      XCTAssertEqual(load(unit, user), 0x7a)
    }

    var visits: [UInt64] = []
    let first = pages.clearAccessedLeaves(memory: &memory) { virtual, _, _ in
      visits.append(virtual)
    }
    XCTAssertEqual(first, .done)
    XCTAssertEqual(visits, [user])
    visits.removeAll()
    let quiet = pages.clearAccessedLeaves(memory: &memory) { virtual, _, _ in
      visits.append(virtual)
    }
    XCTAssertEqual(quiet, .unchanged)
    XCTAssertTrue(visits.isEmpty)

    machine.run(cpu: 0) {
      XCTAssertEqual(load(unit, user), 0x7a)
    }
    let hot = pages.clearAccessedLeaves(memory: &memory) { virtual, _, _ in
      visits.append(virtual)
    }
    XCTAssertEqual(hot, .done)
    XCTAssertEqual(visits, [user])
    XCTAssertTrue(memory.intact)
    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
  }

  /// `UserPageTable.destroy` releases interior tables without zeroing every
  /// leaf. The mirror must treat losing the root edge as withdrawal of the
  /// whole reachable subtree; otherwise teardown would leave hosted mappings
  /// for frames the production table no longer owns.
  func testDestroyingTheProductionTableWithdrawsUnreachableHostedTranslations() throws {
    let (machine, unit, hostedTable, format, ram) = try machineAndPort()
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 5)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)
    ram.writeLeaf(18, firstByte: 0x6e)
    let published = pages.publish(
      virtual: user,
      leaf: TranslationLeaf(physical: ram.leafPhysical(18), writable: false, executable: false),
      memory: &memory)
    XCTAssertEqual(published, .done)
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 5))
      XCTAssertEqual(load(unit, user), 0x6e)
    }

    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
    XCTAssertEqual(hostedTable.mappedPageCount, 0)
    XCTAssertEqual(memory.liveTables, 0)
    XCTAssertTrue(memory.intact)
    machine.run(cpu: 0) {
      // Teardown's caller invalidates the dead context. The deliberately
      // malformed size makes the port use its whole-identifier fallback,
      // which is what ending an address space means here.
      memory.invalidate(base: user, size: 1, tables: true)
    }
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, user), "the destroyed tree cannot remain cached")
    }
  }

  /// A tagged contiguous promotion cannot become one hosted large page
  /// because the machine checks tags by the page. It still must not lose
  /// tag behavior: the mirror keeps the pieces as tagged page translations
  /// over caller-owned tagged memory, and the kernel user-copy path checks
  /// the pointer tag against the memory's allocation tags.
  func testTaggedLargeTranslationsRemainTaggedPagesAndCheckTags() throws {
    let pagesInLarge = 128
    let (machine, unit, hostedTable, format, ram) = try machineAndPort(
      leafPages: pagesInLarge + 16)
    guard format.pageShift == 14 else { throw XCTSkip("the x64 profile has no tagged memory") }
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 8)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)
    let leafBytes = ram.byteCount - ram.tableBytes
    let taggedMemory = try XCTUnwrap(
      HostedTaggedMemory(
        machine: machine, memory: ram.hostAddress(ram.leafBase), byteCount: leafBytes))
    let page = UInt64(unit.pageBytes)
    let largeSize = UInt64(pagesInLarge) * page
    XCTAssertTrue(taggedMemory.setTags(5, at: 0, byteCount: Int(largeSize)))

    let largeBase: UInt64 = 0x2400_0000
    for index in 0..<pagesInLarge {
      let published = pages.publish(
        virtual: largeBase + UInt64(index) * page,
        leaf: TranslationLeaf(
          physical: ram.leafPhysical(index), writable: true, executable: false, tagged: true),
        memory: &memory)
      XCTAssertEqual(published, .done)
    }
    let proof = LargePagePromotionProof(
      base: largeBase, kind: .aarch64Contiguous2MiB, size: largeSize)
    let promoted = pages.promote(proof, memory: &memory)
    XCTAssertEqual(promoted, .done)
    XCTAssertEqual(hostedTable.largePageCount(order: 7), 0)
    XCTAssertEqual(hostedTable.mappedPageCount, pagesInLarge)

    let correct = try XCTUnwrap(HostedMemoryTag.pointer(largeBase, tag: 5))
    let last = try XCTUnwrap(HostedMemoryTag.pointer(largeBase + largeSize - page, tag: 5))
    let wrong = try XCTUnwrap(HostedMemoryTag.pointer(largeBase, tag: 9))
    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 8))
      machine.setUserTagChecking(.synchronous)
      XCTAssertTrue(store(unit, 0x66, to: correct))
      XCTAssertEqual(load(unit, correct), 0x66)
      XCTAssertTrue(store(unit, 0x67, to: last))
      XCTAssertEqual(load(unit, last), 0x67)

      XCTAssertNil(load(unit, wrong))
      let fault = machine.takeTagFault()
      XCTAssertEqual(fault?.address, wrong)
      XCTAssertEqual(fault?.access, .read)
      XCTAssertEqual(fault?.pointerTag, 9)
      XCTAssertEqual(fault?.memoryTag, 5)
      XCTAssertEqual(fault?.origin, .kernel)
      XCTAssertEqual(fault?.synchronous, true)
    }
    XCTAssertEqual(ram.hostAddress(ram.leafPhysical(0)).load(as: UInt8.self), 0x66)
    XCTAssertEqual(taggedMemory.tag(at: 0), 5)
    XCTAssertTrue(memory.intact)
    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
    XCTAssertEqual(hostedTable.mappedPageCount, 0)
    XCTAssertEqual(taggedMemory.tag(at: 0), 5)
  }

  /// Publishing through the port is radix-walk work per page, never a scan
  /// of the translations already present. Sizes differ eightfold; the printed
  /// record is the benchmark and the bound catches accidental quadratic fanout.
  func testPublicationCostPerPageDoesNotGrowWithResidentTranslations() throws {
    func measure(_ count: Int) throws -> Double {
      let (machine, unit, hostedTable, format, ram) = try machineAndPort(leafPages: count + 16)
      _ = machine
      guard var memory = makePortMemory(
        machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
        identifier: 4)
      else {
        XCTFail("hosted user table memory")
        return .infinity
      }
      guard var pages = UserPageTable(format: format, memory: &memory) else {
        XCTFail("production user page table")
        return .infinity
      }
      memory.adoptUserRoot(pages.root)
      let base: UInt64 = 0x6000_0000
      let page = UInt64(unit.pageBytes)
      let started = Date.timeIntervalSinceReferenceDate
      for index in 0..<count {
        let published = pages.publish(
          virtual: base + UInt64(index) * page,
          leaf: TranslationLeaf(
            physical: ram.leafPhysical(index), writable: false, executable: false),
          memory: &memory)
        XCTAssertEqual(published, .done)
      }
      let elapsed = Date.timeIntervalSinceReferenceDate - started
      XCTAssertTrue(memory.intact)
      let destroyed = pages.destroy(memory: &memory)
      XCTAssertTrue(destroyed)
      return elapsed * 1_000_000_000 / Double(count)
    }

    let small = try measure(64)
    let large = try measure(512)
    print("benchmark hosted user-table publication: small \(Int(small)) ns/page, large \(Int(large)) ns/page")
    XCTAssertLessThan(large, small * 8 + 2_000, "publication cost grows with resident translations")
  }

  func testPromotedAndSplitLargePagesRemainOneHostedTranslation() throws {
    let pageCount = 128 + 512
    let (machine, unit, hostedTable, format, ram) = try machineAndPort(leafPages: pageCount + 16)
    guard var memory = makePortMemory(
      machine: machine, unit: unit, hostedTable: hostedTable, format: format, ram: ram,
      identifier: 3)
    else {
      XCTFail("hosted user table memory")
      return
    }
    guard var pages = UserPageTable(format: format, memory: &memory) else {
      XCTFail("production user page table")
      return
    }
    memory.adoptUserRoot(pages.root)

    let page = UInt64(unit.pageBytes)
    let largeSize: UInt64 = 2 * 1024 * 1024
    let pagesInLarge = Int(largeSize / page)
    let largeBase: UInt64 = 0x2000_0000
    ram.writeLeaf(0, firstByte: 0x31)
    ram.hostAddress(ram.leafPhysical(pagesInLarge - 1)).storeBytes(of: 0x32, as: UInt8.self)
    for index in 0..<pagesInLarge {
      let published = pages.publish(
        virtual: largeBase + UInt64(index) * page,
        leaf: TranslationLeaf(
          physical: ram.leafPhysical(index), writable: false, executable: false),
        memory: &memory)
      XCTAssertEqual(published, .done)
    }
    XCTAssertEqual(hostedTable.mappedPageCount, pagesInLarge)

    let kind: LargePageKind = format.pageShift == 12 ? .x64Page2MiB : .aarch64Contiguous2MiB
    let proof = LargePagePromotionProof(base: largeBase, kind: kind, size: largeSize)
    let promoted = pages.promote(proof, memory: &memory)
    XCTAssertEqual(promoted, .done)
    let order = format.pageShift == 12 ? format.indexBits : 7
    XCTAssertEqual(hostedTable.largePageCount(order: order), 1)
    XCTAssertEqual(hostedTable.mappedPageCount, pagesInLarge)

    machine.run(cpu: 0) {
      XCTAssertTrue(unit.install(hostedTable, identifier: 3))
      XCTAssertEqual(load(unit, largeBase), 0x31)
      XCTAssertEqual(load(unit, largeBase + largeSize - page), 0x32)
    }

    let split = pages.splitLargePages(base: largeBase, size: page, memory: &memory)
    XCTAssertEqual(split, .done)
    XCTAssertEqual(hostedTable.largePageCount(order: order), 0)
    XCTAssertEqual(hostedTable.mappedPageCount, pagesInLarge)
    machine.run(cpu: 0) {
      XCTAssertEqual(load(unit, largeBase), 0x31)
      XCTAssertEqual(load(unit, largeBase + largeSize - page), 0x32)
    }

    let removed = pages.remove(base: largeBase, size: largeSize, memory: &memory)
    XCTAssertEqual(removed, .done)
    XCTAssertEqual(hostedTable.mappedPageCount, 0)
    machine.run(cpu: 0) {
      XCTAssertNil(load(unit, largeBase))
      XCTAssertNil(load(unit, largeBase + largeSize - page))
    }
    XCTAssertTrue(memory.intact)
    let destroyed = pages.destroy(memory: &memory)
    XCTAssertTrue(destroyed)
    XCTAssertEqual(memory.liveTables, 0)
  }
}
