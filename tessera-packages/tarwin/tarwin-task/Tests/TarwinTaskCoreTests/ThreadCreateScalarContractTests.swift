import TarwinTaskCore
import XCTest

final class ThreadCreateScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1_0000_0000..<0x2_0000_0000
  private let stackBase: UInt64 = 0x1_0010_0000
  private let stackSize: UInt64 = 0x4_0000
  private let tcb: UInt64 = 0x1_0015_0000
  private let entry: UInt64 = 0x1_0000_4000

  private func assess(
    entry: UInt64? = nil,
    argument: UInt64 = 0xfeed_face_cafe_beef,
    stackBase: UInt64? = nil,
    stackSize: UInt64? = nil,
    tcb: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> ThreadCreateScalarAssessment {
    ThreadCreateScalarContract.assess(
      entry: entry ?? self.entry,
      argument: argument,
      stackBase: stackBase ?? self.stackBase,
      stackSize: stackSize ?? self.stackSize,
      threadControlBlock: tcb ?? self.tcb,
      userRange: userRange ?? self.userRange)
  }

  func testValidByteGranularGeometryAndScalarProjection() {
    guard case .valid(let contract) = assess(
      argument: 0xfeed_face_cafe_beef,
      stackBase: stackBase + 1,
      stackSize: 12_345,
      tcb: tcb)
    else { return XCTFail("valid byte-granular geometry refused") }

    XCTAssertEqual(contract.entry, entry)
    XCTAssertEqual(contract.argument, 0xfeed_face_cafe_beef)
    XCTAssertEqual(contract.stackBase, stackBase + 1)
    XCTAssertEqual(contract.stackSize, 12_345)
    XCTAssertEqual(contract.threadControlBlock, tcb)
    XCTAssertEqual(contract.shadowBytes, 16 * 1024)
    XCTAssertEqual(contract.userStackEnd, stackBase + 1 + 12_345)
    XCTAssertEqual(contract.argumentWords.0, entry)
    XCTAssertEqual(contract.argumentWords.1, 0xfeed_face_cafe_beef)
    XCTAssertEqual(contract.argumentWords.2, stackBase + 1)
    XCTAssertEqual(contract.argumentWords.3, 12_345)
    XCTAssertEqual(contract.argumentWords.4, tcb)
  }

  func testShadowPayloadRoundsUpToOneEighthWithSixteenKiBFloor() {
    let cases: [(UInt64, UInt64)] = [
      (1, 16 * 1024),
      (8, 16 * 1024),
      (9, 16 * 1024),
      (128 * 1024, 16 * 1024),
      (128 * 1024 + 1, 16 * 1024 + 1),
      (1 << 20, 1 << 17),
    ]
    for (size, expected) in cases {
      guard case .valid(let contract) = assess(
        stackSize: size, tcb: userRange.upperBound - 64) else {
        XCTFail("stack size \(size) refused")
        continue
      }
      XCTAssertEqual(contract.shadowBytes, expected)
    }
  }

  func testNonzeroEntryIsOpaqueUserCodeEvidenceAtThisBoundary() {
    // The scalar boundary proves only that entry is nonzero. Whether the
    // address is executable user code is the memory/machine proof because the
    // five register words cannot decide accessibility.
    guard case .valid(let contract) = assess(entry: userRange.upperBound + 0x1000) else {
      return XCTFail("nonzero entry refused before memory proof")
    }
    XCTAssertEqual(contract.entry, userRange.upperBound + 0x1000)
    guard case .refused = assess(entry: 0) else {
      return XCTFail("zero entry accepted")
    }
  }

  func testExactRangeBoundariesAndAdjacentControlBlockAreValid() {
    let base: UInt64 = 0x1_0000_0000 + ThreadCreateScalarContract.minimumGuardBytes
    let size: UInt64 = 0x140
    let control = base + size
    guard control % 64 == 0 else { return XCTFail("test control placement invalid") }
    guard case .valid(let contract) = assess(
      stackBase: base,
      stackSize: size,
      tcb: control)
    else { return XCTFail("adjacent control block refused") }
    XCTAssertEqual(contract.threadControlBlock, control)

    // The end boundary is exclusive, so a control block ending exactly at the
    // final user address is inside while anything beyond it is outside.
    let endTcb = userRange.upperBound - 64
    guard case .valid = assess(tcb: endTcb) else {
      return XCTFail("control block ending exactly at user end refused")
    }
  }

  func testMalformedUserRangeAndStackGeometryAreRefused() {
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("empty user range accepted")
    }
    let cases: [(UInt64, UInt64)] = [
      (0, stackSize),
      (stackBase, 0),
      (UInt64.max - 10, 11),
    ]
    for (base, size) in cases {
      guard case .refused = assess(stackBase: base, stackSize: size) else {
        XCTFail("stack base \(base) size \(size) accepted")
        continue
      }
    }

    // A stack inside the range whose required guard starts below the range is
    // malformed even though the mapped stack bytes themselves are contained.
    guard case .refused = assess(stackBase: userRange.lowerBound, stackSize: 1) else {
      return XCTFail("missing in-range guard accepted")
    }

    // A stack whose final byte is exactly the user end is valid; extending it
    // by one byte is outside.
    let endSize: UInt64 = 0x123
    let endBase = userRange.upperBound - endSize
    guard endBase >= ThreadCreateScalarContract.minimumGuardBytes else {
      return XCTFail("test geometry invalid")
    }
    guard case .valid = assess(stackBase: endBase, stackSize: endSize) else {
      return XCTFail("stack ending exactly at user end refused")
    }
    guard case .refused = assess(stackBase: endBase, stackSize: endSize + 1) else {
      return XCTFail("stack extending beyond user end accepted")
    }
  }

  func testMalformedControlBlockGeometryIsRefused() {
    for candidate in [UInt64(0), tcb + 1, userRange.lowerBound - 64, userRange.upperBound - 63] {
      guard case .refused = assess(tcb: candidate) else {
        XCTFail("control block \(candidate) accepted")
        continue
      }
    }

    // Wholly overlapping the guard, straddling the guard/stack boundary and
    // overlapping the stack are overlap even when individual addresses are in
    // range and aligned.
    let guardBase = stackBase - ThreadCreateScalarContract.minimumGuardBytes
    for candidate in [guardBase, stackBase - 64, stackBase, stackBase + stackSize - 64] {
      guard case .refused = assess(tcb: candidate) else {
        XCTFail("overlapping control block \(candidate) accepted")
        continue
      }
    }
  }

  func testScalarWordAssessmentUsesExactOrderAndCount() {
    let words: [UInt64] = [entry, 7, stackBase, stackSize, tcb]
    words.withUnsafeBufferPointer { buffer in
      guard case .valid(let contract) = ThreadCreateScalarContract.assess(
        words: buffer, userRange: userRange)
      else { return XCTFail("five exact words refused") }
      XCTAssertEqual(contract.argument, 7)
    }
    let short: [UInt64] = [entry, 7, stackBase, stackSize]
    short.withUnsafeBufferPointer { buffer in
      guard case .refused = ThreadCreateScalarContract.assess(
        words: buffer, userRange: userRange)
      else { return XCTFail("short input accepted") }
    }
    let long = words + [0]
    long.withUnsafeBufferPointer { buffer in
      guard case .refused = ThreadCreateScalarContract.assess(
        words: buffer, userRange: userRange)
      else { return XCTFail("trailing input accepted") }
    }
  }
}
