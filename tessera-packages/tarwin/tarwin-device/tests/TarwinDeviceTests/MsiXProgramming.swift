import TarwinDevice
import XCTest

private struct MsiXTestPlatform: MsiXTablePlatform {
  var events: [String] = []
  var failures: [String: Int] = [:]

  private mutating func step(_ name: String) -> Bool {
    events.append(name)
    if (failures[name] ?? 0) > 0 {
      failures[name]! -= 1
      return false
    }
    return true
  }

  mutating func setFunctionMask() -> Bool { step("mask-function") }
  mutating func writeMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool { step("write-\(assignment.vector)") }
  mutating func verifyMaskedEntry(
    table: MsiXBarStructure, assignment: MsiXVectorAssignment
  ) -> Bool { step("verify-\(assignment.vector)") }
  mutating func enableAndClearFunctionMask() -> Bool { step("enable-unmask-function") }
  mutating func maskEntry(table: MsiXBarStructure, vector: UInt16) -> Bool {
    step("mask-entry-\(vector)")
  }
  mutating func unmaskEntry(table: MsiXBarStructure, assignment: MsiXVectorAssignment) -> Bool {
    step("unmask-entry-\(assignment.vector)")
  }
}

private func testCapability(tableBytes: UInt64 = 64, tableOffset: UInt64 = 0x100) -> MsiXCapability {
  MsiXCapability(
    offset: 0x40, tableSize: 4,
    table: MsiXBarStructure(barIndex: 0, offset: tableOffset, bytes: tableBytes),
    pendingBits: MsiXBarStructure(barIndex: 0, offset: 0x200, bytes: 8))
}

final class MsiXProgrammingTests: XCTestCase {
  func testMaskedEntryWordsUseExactLittleEndianLayout() {
    let assignment = MsiXVectorAssignment(
      vector: 3, messageAddress: 0x0123_4567_89ab_cdef, messageData: 0xa5a5_0007)!
    let words = assignment.maskedEntryWords
    XCTAssertEqual(words.0, 0x89ab_cdef)
    XCTAssertEqual(words.1, 0x0123_4567)
    XCTAssertEqual(words.2, 0xa5a5_0007)
    XCTAssertEqual(words.3, 1)
  }

  func testProgrammingOrdersEntriesMasksVerifiesThenEnablesAndRetriesUncertainWrite() {
    var platform = MsiXTestPlatform()
    platform.failures["write-0"] = 1
    let first = MsiXVectorAssignment(vector: 2, messageAddress: 0x2000, messageData: 22)!
    let second = MsiXVectorAssignment(vector: 0, messageAddress: 0x1000, messageData: 20)!
    var programming = MsiXVectorProgramming(
      capability: testCapability(), assignments: [first, second])!

    XCTAssertFalse(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .writingEntry(0))
    XCTAssertEqual(platform.events, ["mask-function", "write-0"])

    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(programming.phase, .complete)
    XCTAssertEqual(
      platform.events,
      [
        "mask-function", "write-0", "write-0", "write-2",
        "verify-0", "verify-2", "enable-unmask-function",
      ])

    let eventCount = platform.events.count
    XCTAssertTrue(programming.advance(platform: &platform))
    XCTAssertEqual(platform.events.count, eventCount, "completion is idempotent")
  }

  func testProgrammingRejectsMalformedBatchesAndInconsistentTableGeometry() {
    let a0 = MsiXVectorAssignment(vector: 0, messageAddress: 1, messageData: 1)!
    let a1 = MsiXVectorAssignment(vector: 1, messageAddress: 2, messageData: 2)!
    let a4 = MsiXVectorAssignment(vector: 4, messageAddress: 3, messageData: 3)!
    XCTAssertNil(MsiXVectorProgramming(capability: testCapability(), assignments: []))
    XCTAssertNil(
      MsiXVectorProgramming(capability: testCapability(), assignments: [a0, a0]))
    XCTAssertNil(
      MsiXVectorProgramming(capability: testCapability(), assignments: [a4]))
    XCTAssertNil(
      MsiXVectorProgramming(
        capability: testCapability(), assignments: [a0, a1, a0]))
    XCTAssertNil(
      MsiXVectorProgramming(
        capability: testCapability(tableBytes: 63), assignments: [a0]))
    XCTAssertNil(
      MsiXVectorProgramming(
        capability: testCapability(tableOffset: 0x101), assignments: [a0]))
  }

  func testRetirementMasksEveryExactVectorBeforeRestoringFunction() {
    var platform = MsiXTestPlatform()
    platform.failures["mask-entry-1"] = 1
    var retirement = MsiXVectorRetirement(
      capability: testCapability(), vectors: [2, 1])!

    XCTAssertFalse(retirement.advance(platform: &platform))
    XCTAssertEqual(retirement.phase, .maskingEntry(0))
    XCTAssertEqual(platform.events, ["mask-function", "mask-entry-1"])

    XCTAssertTrue(retirement.advance(platform: &platform))
    XCTAssertEqual(retirement.phase, .complete)
    XCTAssertEqual(
      platform.events,
      [
        "mask-function", "mask-entry-1", "mask-entry-1",
        "mask-entry-2", "enable-unmask-function",
      ])
  }

  func testRetirementRejectsDuplicateForeignOrInconsistentBatches() {
    XCTAssertNil(MsiXVectorRetirement(capability: testCapability(), vectors: []))
    XCTAssertNil(MsiXVectorRetirement(capability: testCapability(), vectors: [1, 1]))
    XCTAssertNil(MsiXVectorRetirement(capability: testCapability(), vectors: [4]))
    XCTAssertNil(
      MsiXVectorRetirement(capability: testCapability(), vectors: [0, 1, 2, 0]))
    XCTAssertNil(
      MsiXVectorRetirement(capability: testCapability(tableBytes: 16), vectors: [3]))
  }

  func testTableEntryOffsetIsExactAndGeometryChecked() {
    let capability = testCapability()
    XCTAssertEqual(capability.tableEntryOffset(0), 0x100)
    XCTAssertEqual(capability.tableEntryOffset(3), 0x130)
    XCTAssertNil(capability.tableEntryOffset(4))
    XCTAssertNil(testCapability(tableBytes: 63).tableEntryOffset(0))
    XCTAssertNil(testCapability(tableOffset: 0x101).tableEntryOffset(0))
  }

  func testActivationVerifiesExactMaskedEntryBeforeIdempotentUnmask() {
    var platform = MsiXTestPlatform()
    platform.failures["unmask-entry-2"] = 1
    let assignment = MsiXVectorAssignment(vector: 2, messageAddress: 0x3000, messageData: 42)!
    var activation = MsiXEntryActivation(capability: testCapability(), assignment: assignment)!

    XCTAssertFalse(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .unmaskingEntry)
    XCTAssertEqual(platform.events, ["verify-2", "unmask-entry-2"])

    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(activation.phase, .complete)
    XCTAssertEqual(platform.events, ["verify-2", "unmask-entry-2", "unmask-entry-2"])
    let count = platform.events.count
    XCTAssertTrue(activation.advance(platform: &platform))
    XCTAssertEqual(platform.events.count, count)
  }

  func testActivationRejectsForeignVectorAndInconsistentGeometry() {
    let assignment = MsiXVectorAssignment(vector: 4, messageAddress: 1, messageData: 1)!
    XCTAssertNil(MsiXEntryActivation(capability: testCapability(), assignment: assignment))
    let zero = MsiXVectorAssignment(vector: 0, messageAddress: 1, messageData: 1)!
    XCTAssertNil(
      MsiXEntryActivation(capability: testCapability(tableBytes: 16), assignment: zero))
  }
}
