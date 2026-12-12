import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class MemoryAddressEdgeTests: XCTestCase {
  func testMemoryProtectionWireLatticeAndWriteExecutePrecedence() {
    for (bits, expected) in [
      (UInt64(0), MemoryProtectionWire.none),
      (1, .read),
      (3, .readWrite),
      (5, .readExecute),
    ] {
      XCTAssertEqual(assessMemoryProtectionWire(bits), .valid(expected))
    }
    for bits in [UInt64(2), 4, 8, 9, 0x10] {
      XCTAssertEqual(assessMemoryProtectionWire(bits), .invalidProtection(bits))
    }
    // Write+execute is NotEntitled before the missing-read or reserved-bit
    // lattice is consulted. Even 7 and UInt64.max cannot be reclassified as
    // ordinary malformed protection combinations.
    for bits in [UInt64(6), 7, 0xe, 0xf, .max] {
      XCTAssertEqual(assessMemoryProtectionWire(bits), .writeExecuteNotEntitled)
    }
  }

  func testMemoryAddressRangeWireRequiresRepresentableWholePages() {
    XCTAssertEqual(
      assessMemoryAddressRangeWire(base: 0x4000, length: 0x2000, machinePageSize: 4096),
      .valid(end: 0x6000))
    XCTAssertEqual(
      assessMemoryAddressRangeWire(base: 0, length: 0, machinePageSize: 4096),
      .refused(.zeroLength))
    XCTAssertEqual(
      assessMemoryAddressRangeWire(base: 1, length: 4096, machinePageSize: 4096),
      .refused(.baseNotWholePages))
    XCTAssertEqual(
      assessMemoryAddressRangeWire(base: 0, length: 4097, machinePageSize: 4096),
      .refused(.lengthNotWholePages))
    XCTAssertEqual(
      assessMemoryAddressRangeWire(
        base: UInt64.max - 4095, length: 4096, machinePageSize: 4096),
      .refused(.extentWraps))
    XCTAssertEqual(
      assessMemoryAddressRangeWire(base: 0, length: 4096, machinePageSize: 3000),
      .refused(.invalidMachinePageSize(3000)))
  }

  func testMemoryMapWireOptionsProtectionGeometryAndRightsFacts() {
    let shared = assessMemoryMapWire(
      offset: 4096, length: 8192, protectionBits: 3, options: 1 | 4 | 8 | 16, hint: 0x8000,
      machinePageSize: 4096)
    XCTAssertEqual(
      shared,
      .valid(
        MemoryMapWireFacts(
          protection: .readWrite, fixed: true, privateCopy: false,
          guardBelow: true, guardAbove: true, hugePages: true,
          requiresReadRight: true, requiresWriteRight: true, requiresExecuteRight: false)))

    let privateWrite = assessMemoryMapWire(
      offset: 0, length: 4096, protectionBits: 3, options: 2, hint: 0, machinePageSize: 4096)
    guard case .valid(let privateFacts) = privateWrite else {
      XCTFail("private writable map wire must be valid")
      return
    }
    XCTAssertTrue(privateFacts.privateCopy)
    XCTAssertFalse(privateFacts.requiresWriteRight)
    XCTAssertTrue(privateFacts.requiresReadRight)

    let execute = assessMemoryMapWire(
      offset: 0, length: 4096, protectionBits: 5, options: 0, hint: 0, machinePageSize: 4096)
    guard case .valid(let executeFacts) = execute else {
      XCTFail("read-execute map wire must be valid")
      return
    }
    XCTAssertTrue(executeFacts.requiresExecuteRight)
    XCTAssertFalse(executeFacts.requiresWriteRight)

    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 4096, protectionBits: 7, options: 0, hint: 0, machinePageSize: 4096),
      .refused(.protectionWriteExecuteNotEntitled))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 4096, protectionBits: 2, options: 0, hint: 0, machinePageSize: 4096),
      .refused(.invalidProtection(2)))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 4096, protectionBits: 1, options: 32, hint: 0, machinePageSize: 4096),
      .refused(.unknownOptions(32)))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 0, protectionBits: 1, options: 0, hint: 0, machinePageSize: 4096),
      .refused(.zeroLength))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 1, length: 4096, protectionBits: 1, options: 0, hint: 0, machinePageSize: 4096),
      .refused(.offsetNotWholePages))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 1, protectionBits: 1, options: 0, hint: 0, machinePageSize: 4096),
      .refused(.lengthNotWholePages))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: UInt64.max - 4095, length: 4096, protectionBits: 1, options: 0, hint: 0,
        machinePageSize: 4096),
      .refused(.extentWraps))

    // Without Fixed the hint is a placement preference and need not itself
    // be aligned. With Fixed it is the requested base and has exact wire
    // geometry even though reservation containment remains state evidence.
    guard case .valid = assessMemoryMapWire(
      offset: 0, length: 4096, protectionBits: 1, options: 0, hint: 1,
      machinePageSize: 4096)
    else {
      XCTFail("dynamic unaligned hint must remain placement input")
      return
    }
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 4096, protectionBits: 1, options: 1, hint: 1,
        machinePageSize: 4096),
      .refused(.fixedHintNotWholePages))
    XCTAssertEqual(
      assessMemoryMapWire(
        offset: 0, length: 4096, protectionBits: 1, options: 1,
        hint: UInt64.max - 4095, machinePageSize: 4096),
      .refused(.fixedMappingExtentWraps))
  }

  func testMemoryProtectWireComposesProtectionBeforeRange() {
    XCTAssertEqual(
      assessMemoryProtectWire(base: 0x1000, length: 4096, protectionBits: 0, machinePageSize: 4096),
      .valid(.none))
    XCTAssertEqual(
      assessMemoryProtectWire(base: 1, length: 4096, protectionBits: 7, machinePageSize: 4096),
      .refused(.protectionWriteExecuteNotEntitled))
    XCTAssertEqual(
      assessMemoryProtectWire(base: 1, length: 4096, protectionBits: 2, machinePageSize: 4096),
      .refused(.invalidProtection(2)))
    XCTAssertEqual(
      assessMemoryProtectWire(base: 1, length: 4096, protectionBits: 1, machinePageSize: 4096),
      .refused(.range(.baseNotWholePages)))
    XCTAssertEqual(
      assessMemoryProtectWire(
        base: UInt64.max - 4095, length: 4096, protectionBits: 1, machinePageSize: 4096),
      .refused(.range(.extentWraps)))
  }

  func testMemoryReserveWireAlignmentAndHintRounding() {
    XCTAssertEqual(
      assessMemoryReserveWire(length: 8192, alignment: 4096, hint: 0, machinePageSize: 4096),
      .valid)
    XCTAssertEqual(
      assessMemoryReserveWire(
        length: 8192, alignment: 1 << 30, hint: 0x12345, machinePageSize: 4096),
      .valid)
    // A rounding sum of exactly UInt64.max is representable; only the next
    // hint crosses the wire's arithmetic boundary.
    XCTAssertEqual(
      assessMemoryReserveWire(
        length: 4096, alignment: 1 << 63, hint: UInt64(1) << 63, machinePageSize: 4096),
      .valid)
    XCTAssertEqual(
      assessMemoryReserveWire(length: 0, alignment: 4096, hint: 0, machinePageSize: 4096),
      .refused(.zeroLength))
    XCTAssertEqual(
      assessMemoryReserveWire(length: 4097, alignment: 4096, hint: 0, machinePageSize: 4096),
      .refused(.lengthNotWholePages))
    XCTAssertEqual(
      assessMemoryReserveWire(length: 4096, alignment: 0, hint: 0, machinePageSize: 4096),
      .refused(.zeroAlignment))
    XCTAssertEqual(
      assessMemoryReserveWire(length: 4096, alignment: 2048, hint: 0, machinePageSize: 4096),
      .refused(.alignmentNotWholePages))
    XCTAssertEqual(
      assessMemoryReserveWire(length: 4096, alignment: 3 * 4096, hint: 0, machinePageSize: 4096),
      .refused(.alignmentNotPowerOfTwo(3 * 4096)))
    XCTAssertEqual(
      assessMemoryReserveWire(
        length: 4096, alignment: 4096, hint: UInt64.max - 4094, machinePageSize: 4096),
      .refused(.hintRoundingWraps))
    XCTAssertEqual(
      assessMemoryReserveWire(
        length: 4096, alignment: 1 << 63, hint: (UInt64(1) << 63) + 1, machinePageSize: 4096),
      .refused(.hintRoundingWraps))
  }

  func testMemoryQueryWireShortOutputIsDistinctFromInvalidSpan() {
    XCTAssertEqual(
      assessMemoryQueryWire(outputAddress: 0x1000, outputCapacity: 56, userRange: 0x1000..<0x2000),
      .valid)
    XCTAssertEqual(
      assessMemoryQueryWire(outputAddress: 0x1000, outputCapacity: 4096, userRange: 0x1000..<0x2000),
      .valid)
    XCTAssertEqual(
      assessMemoryQueryWire(outputAddress: .max, outputCapacity: 55, userRange: 0x1000..<0x2000),
      .bufferTooSmall(required: 56))
    XCTAssertEqual(
      assessMemoryQueryWire(outputAddress: 0xfff, outputCapacity: 56, userRange: 0x1000..<0x2000),
      .refused(.invalidOutputSpan(.belowUserRange)))
    XCTAssertEqual(
      assessMemoryQueryWire(outputAddress: 0x1fe0, outputCapacity: 56, userRange: 0x1000..<0x2000),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testMemoryCachePolicyWireClosedScalarVocabulary() {
    for policy in UInt64(0)...3 {
      XCTAssertEqual(assessMemoryCachePolicyWire(policy), .valid(policy: policy))
    }
    XCTAssertEqual(assessMemoryCachePolicyWire(4), .unknownPolicy(4))
    XCTAssertEqual(assessMemoryCachePolicyWire(.max), .unknownPolicy(.max))
  }
}
