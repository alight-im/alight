import TarwinMemoryKernel
import TarwinSecurity
import XCTest

private final class RecordingRoles: ProtectedPhysicalPageRoles {
  var role: PageRole? = .anonymous
  var queries: [(physical: UInt64, bytes: UInt64)] = []

  func pageRole(physicalAddress: UInt64, byteCount: UInt64) -> PageRole? {
    queries.append((physicalAddress, byteCount))
    return role
  }
}

private final class RecordingGate: ProtectedPageTableGate {
  struct Write {
    var word: Int
    var value: UInt64
    var architecture: CpuArchitecture
    var depth: UInt8
    var space: PageTableSpace
  }

  var protectedPageWordCount: Int
  var writeOutcome: GatedWriteOutcome = .written
  var clearOutcome: GatedWriteOutcome = .written
  var writes: [Write] = []
  var clearedPages: [Int] = []

  init(pageWordCount: Int = 512) {
    protectedPageWordCount = pageWordCount
  }

  func writeProtectedPageTableEntry(
    _ word: Int, value: UInt64, architecture: CpuArchitecture, depthFromLeaf: UInt8,
    space: PageTableSpace,
    targetRole: (_ physicalAddress: UInt64, _ byteCount: UInt64) -> PageRole?
  ) -> GatedWriteOutcome {
    writes.append(Write(
      word: word, value: value, architecture: architecture,
      depth: depthFromLeaf, space: space))
    // The writer must hand the gate a live role lookup. The real gate asks
    // it inside the validating window; ask once here so the forwarding is
    // part of the behavior under test.
    _ = targetRole(0x5000, 4096)
    return writeOutcome
  }

  func clearProtectedPageTablePage(_ page: Int) -> GatedWriteOutcome {
    clearedPages.append(page)
    return clearOutcome
  }
}

final class ProtectedTableEntryWriterTests: XCTestCase {
  private let base: UInt64 = 0x20_0000
  private let tableBytes: UInt64 = 4096

  private func tableStorage(_ entries: Int = 512) -> UnsafeMutablePointer<UInt64> {
    UnsafeMutablePointer<UInt64>.allocate(capacity: entries)
  }

  private func makeWriter(
    gate: RecordingGate, roles: RecordingRoles, base: UInt64? = nil,
    architecture: CpuArchitecture = .x64
  ) -> ProtectedUserTableEntryWriter<RecordingGate, RecordingRoles>? {
    ProtectedUserTableEntryWriter(
      gate: gate, roles: roles, architecture: architecture,
      regionPhysicalBase: base ?? self.base)
  }

  func testClearingATableUsesItsProtectedRegionPage() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertTrue(writer.clearTable(physical: base, table: table, entries: 512))
    XCTAssertTrue(writer.clearTable(physical: base + tableBytes, table: table, entries: 512))
    XCTAssertEqual(gate.clearedPages, [0, 1])
  }

  func testClearingRejectsFramesOutsideTheProtectedTableGeometry() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertFalse(writer.clearTable(physical: base - tableBytes, table: table, entries: 512))
    XCTAssertFalse(writer.clearTable(physical: base + 8, table: table, entries: 512))
    XCTAssertFalse(writer.clearTable(physical: base, table: table, entries: 511))
    XCTAssertEqual(gate.clearedPages, [])

    gate.clearOutcome = .busy
    XCTAssertFalse(writer.clearTable(physical: base, table: table, entries: 512))
    XCTAssertEqual(gate.clearedPages, [0])
  }

  func testAnEntryStoreIsTranslatedToARegionWordAndForwardedThroughTheGate() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }
    let entry: UInt64 = 0x0000_0000_0000_5103

    XCTAssertTrue(
      writer.storeEntry(
        physical: base + tableBytes, index: 7, depth: 0, entry: entry,
        slot: table.advanced(by: 7)))

    guard let write = gate.writes.first, gate.writes.count == 1 else {
      return XCTFail("the gate did not receive exactly one write")
    }
    XCTAssertEqual(write.word, 512 + 7)
    XCTAssertEqual(write.value, entry)
    XCTAssertEqual(write.architecture, .x64)
    XCTAssertEqual(write.depth, 0)
    XCTAssertEqual(write.space, .user)
    XCTAssertEqual(roles.queries.count, 1)
  }

  func testAStoreRefusesBadGeometryAndPropagatesTheGateRefusal() {
    let gate = RecordingGate()
    let roles = RecordingRoles()
    guard var writer = makeWriter(gate: gate, roles: roles) else {
      return XCTFail("the writer refused exact table geometry")
    }
    let table = tableStorage()
    defer { table.deallocate() }

    XCTAssertFalse(
      writer.storeEntry(physical: base - tableBytes, index: 0, depth: 0, entry: 0, slot: table))
    XCTAssertFalse(
      writer.storeEntry(physical: base + 8, index: 0, depth: 0, entry: 0, slot: table))
    XCTAssertFalse(
      writer.storeEntry(physical: base, index: 512, depth: 0, entry: 0, slot: table))
    XCTAssertEqual(gate.writes.count, 0)

    gate.writeOutcome = .invalid
    XCTAssertFalse(
      writer.storeEntry(physical: base, index: 3, depth: 0, entry: 0, slot: table.advanced(by: 3)))
    XCTAssertEqual(gate.writes.count, 1)
  }

  func testWriterConstructionRequiresOneProtectedPagePerTable() {
    let roles = RecordingRoles()
    let small = RecordingGate(pageWordCount: 511)
    XCTAssertNil(makeWriter(gate: small, roles: roles))

    let exact = RecordingGate(pageWordCount: 512)
    XCTAssertNil(makeWriter(gate: exact, roles: roles, base: base + 8))
    XCTAssertNotNil(makeWriter(gate: exact, roles: roles))

    let aarch64 = RecordingGate(pageWordCount: 2048)
    XCTAssertNotNil(makeWriter(gate: aarch64, roles: roles, architecture: .aarch64))
    XCTAssertNil(makeWriter(gate: exact, roles: roles, architecture: .aarch64))
  }
}
