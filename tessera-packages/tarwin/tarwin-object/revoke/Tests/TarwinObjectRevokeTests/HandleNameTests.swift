import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

final class HandleNameTests: XCTestCase {
  func testNameRoundTripUsesTheExactSectionNineLayout() {
    let value = HandleEdge.makeName(salt: 0x5a, generation: 0x1234, index: 77)
    XCTAssertEqual(value, (0x5a << 56) | (0x1234 << 20) | 77)
    let name = HandleName(value: value)
    XCTAssertEqual(name?.salt, 0x5a)
    XCTAssertEqual(name?.generation, 0x1234)
    XCTAssertEqual(name?.index, 77)
    XCTAssertTrue(name?.matches(value: value, salt: 0x5a) == true)
  }

  func testZeroAndGenerationZeroAreNeverValidNames() {
    XCTAssertNil(HandleName(value: 0))
    XCTAssertNil(HandleName(value: UInt64(0x5a) << 56))
    XCTAssertEqual(HandleEdge.structuralRejection(0, salt: 0x5a, slotCount: 8), .zero)
    XCTAssertEqual(
      HandleEdge.structuralRejection(UInt64(0x5a) << 56, salt: 0x5a, slotCount: 8),
      .generationZero)
  }

  func testSaltAndIndexAreExactTableEdges() {
    let value = HandleEdge.makeName(salt: 9, generation: 1, index: 7)
    XCTAssertEqual(HandleEdge.structuralRejection(value, salt: 8, slotCount: 8), .saltMismatch)
    XCTAssertEqual(HandleEdge.structuralRejection(value, salt: 9, slotCount: 7), .indexOutOfRange)
    XCTAssertNil(HandleEdge.structuralRejection(value, salt: 9, slotCount: 8))
  }

  func testTerminalGenerationRetiresItsSlotInsteadOfMakingAnOldNameLiveAgain() {
    XCTAssertEqual(
      HandleEdge.afterInvalidation(generation: 1), .reusable(generation: 2))
    XCTAssertEqual(
      HandleEdge.afterInvalidation(generation: HandleLayout.lastGeneration - 1),
      .reusable(generation: HandleLayout.lastGeneration))
    XCTAssertEqual(
      HandleEdge.afterInvalidation(generation: HandleLayout.lastGeneration), .retired)
    XCTAssertEqual(HandleEdge.afterInvalidation(generation: 0), .invalidInternalGeneration)
    XCTAssertTrue(HandleEdge.publishableGeneration(HandleLayout.lastGeneration))
    XCTAssertFalse(HandleEdge.publishableGeneration(0))
  }

  func testArchitecturalCapacityCannotBeExceededByPolicy() {
    XCTAssertEqual(
      HandleEdge.clampedTableLimit(storageSlots: 128, policyLimit: 4096), 128)
    XCTAssertEqual(
      HandleEdge.clampedTableLimit(
        storageSlots: HandleLayout.maximumSlots, policyLimit: UInt32.max),
      HandleLayout.maximumSlots)
  }

  func testInvalidConstructionProducesZeroRatherThanAForgeableName() {
    XCTAssertEqual(
      HandleEdge.makeName(
        salt: 1, generation: HandleLayout.lastGeneration + 1, index: 0), 0)
    XCTAssertEqual(
      HandleEdge.makeName(salt: 1, generation: 1, index: HandleLayout.maximumSlots), 0)
    XCTAssertEqual(HandleEdge.firstName(salt: 0), 1 << 20)
  }
}
