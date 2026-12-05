import TarwinABI
import TarwinSyscall
import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ArgumentTests: XCTestCase {
  func testRegisterCapacityAndTailEdgesOnEveryISA() {
    for isa in [CallISA.aarch64, .x64, .rv64] {
      let capacity = UInt32(isa.argumentCount)
      for arity in [0, capacity - 1, capacity, capacity + 1, capacity + 3] {
        let layout = SyscallArgumentLayout(isa: isa, wordCount: arity)
        XCTAssertTrue(layout.matchesGeneratedTailByteCount)
        if arity <= capacity {
          XCTAssertEqual(layout.directWordCount, arity)
          XCTAssertEqual(layout.tailWordCount, 0)
          XCTAssertNil(layout.tailPointerIndex)
          XCTAssertFalse(layout.needsTailBlock)
        } else {
          XCTAssertEqual(layout.directWordCount, capacity - 1)
          XCTAssertEqual(layout.tailWordCount, arity - (capacity - 1))
          XCTAssertEqual(layout.tailByteCount, UInt64(layout.tailWordCount) * 8)
          XCTAssertEqual(layout.tailPointerIndex, Int(capacity) - 1)
          XCTAssertTrue(layout.needsTailBlock)
        }
      }
    }
  }

  func testTailBlockBoundaries() {
    let user: Range<UInt64> = 0x1000..<0x1010
    XCTAssertEqual(assessSyscallTailBlock(address: 0x1000, byteCount: 8, userRange: user), .valid)
    XCTAssertEqual(assessSyscallTailBlock(address: 0x1008, byteCount: 8, userRange: user), .valid)
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x1001, byteCount: 8, userRange: user),
      .refused(.misaligned))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x1000, byteCount: 9, userRange: user),
      .refused(.byteCountNotWholeWords))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x0ff8, byteCount: 8, userRange: user),
      .refused(.belowUserRange))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x1010, byteCount: 8, userRange: user),
      .refused(.startsAtOrAboveUserEnd))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x1008, byteCount: 16, userRange: user),
      .refused(.extendsBeyondUserEnd))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0x1000, byteCount: 8, userRange: 0x1000..<0x1000),
      .refused(.emptyUserRange))
    XCTAssertEqual(
      assessSyscallTailBlock(address: 0, byteCount: 0, userRange: user), .zeroLengthNoAccess)
  }

  func testByteSpansAreByteGranularAndZeroLengthPerformsNoAccess() {
    let user: Range<UInt64> = 0x1000..<0x1010
    XCTAssertEqual(
      assessUserByteSpan(address: 0xffff_ffff, byteCount: 0, userRange: user),
      .zeroLengthNoAccess)
    XCTAssertEqual(
      assessUserByteSpan(address: 0x1001, byteCount: 3, userRange: user), .valid)
    XCTAssertEqual(
      assessUserByteSpan(address: 0x1001, byteCount: 3, userRange: user, alignment: 4),
      .refused(.misaligned))
    XCTAssertEqual(
      assessUserByteSpan(address: 0x1004, byteCount: 4, userRange: user, alignment: 4), .valid)
    XCTAssertEqual(
      assessUserByteSpan(address: 0x100f, byteCount: 2, userRange: user),
      .refused(.extendsBeyondUserEnd))
  }

  func testGatherPlanNeverCopiesForMalformedTailOrShortScratch() {
    let user: Range<UInt64> = 0x1000..<0x1010
    let x64Arity = UInt32(CallISA.x64.argumentCount + 1)
    switch planArgumentGather(
      isa: .x64, wordCount: x64Arity, scratchWordCount: Int(x64Arity),
      tailAddress: 0x1000, userRange: user)
    {
    case .complete(let layout):
      XCTAssertEqual(layout.tailWordCount, 2)
    default:
      XCTFail("in-range tail was not accepted")
    }
    switch planArgumentGather(
      isa: .x64, wordCount: x64Arity, scratchWordCount: Int(x64Arity) - 1,
      tailAddress: 0x1000, userRange: user)
    {
    case .scratchInsufficient(let required):
      XCTAssertEqual(required, x64Arity)
    default:
      XCTFail("short scratch was not refused")
    }
    switch planArgumentGather(
      isa: .x64, wordCount: x64Arity, scratchWordCount: Int(x64Arity),
      tailAddress: 0x1008, userRange: user)
    {
    case .tailInvalid(let refusal):
      XCTAssertEqual(refusal, .extendsBeyondUserEnd)
    default:
      XCTFail("out-of-range tail was not refused")
    }
  }
}
