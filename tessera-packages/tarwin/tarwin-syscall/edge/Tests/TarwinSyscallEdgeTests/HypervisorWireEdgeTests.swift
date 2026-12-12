import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class HypervisorWireEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x2000

  func testMachineCreateClosedSelectorsAndFlags() {
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 1, interruptController: 1, addressBits: 39,
        cpuFeatures: 0x123, flags: 3),
      .valid(
        architecture: 1, interruptController: 1, addressBits: 39,
        cpuFeatures: 0x123, nested: true, confidential: true))
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 0, interruptController: 1, addressBits: 0, cpuFeatures: 0, flags: 0),
      .refused(.unknownArchitecture(0)))
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 4, interruptController: 1, addressBits: 0, cpuFeatures: 0, flags: 0),
      .refused(.unknownArchitecture(4)))
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 2, interruptController: 0, addressBits: 0, cpuFeatures: 0, flags: 0),
      .refused(.unknownInterruptController(0)))
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 3, interruptController: 4, addressBits: 0, cpuFeatures: 0, flags: 0),
      .refused(.unknownInterruptController(4)))
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 2, interruptController: 2, addressBits: 0, cpuFeatures: 0, flags: 4),
      .refused(.unknownFlags(4)))

    // Pairing, address width and feature support are implementation facts:
    // even an unusual but enumerated pairing has valid wire shape.
    XCTAssertEqual(
      assessVirtualMachineCreateWire(
        architecture: 1, interruptController: 2, addressBits: 0,
        cpuFeatures: .max, flags: 0),
      .valid(
        architecture: 1, interruptController: 2, addressBits: 0,
        cpuFeatures: .max, nested: false, confidential: false))
  }

  func testMachineMapPermissionsAreNonemptyClosedBits() {
    XCTAssertEqual(assessVirtualMachineMapWire(permissions: 1), .valid(permissions: 1))
    XCTAssertEqual(assessVirtualMachineMapWire(permissions: 7), .valid(permissions: 7))
    XCTAssertEqual(assessVirtualMachineMapWire(permissions: 0), .refused(.emptyPermissionSet))
    XCTAssertEqual(assessVirtualMachineMapWire(permissions: 8), .refused(.unknownPermissionBits(8)))
    XCTAssertEqual(
      assessVirtualMachineMapWire(permissions: .max),
      .refused(.unknownPermissionBits(.max & ~UInt64(7))))
  }

  func testDirtyLogBitmapDimensionsAlignmentAndSpan() {
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x1000, wordCount: 1, userRange: user),
      .valid(wordCount: 1, byteCount: 8))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x1000, wordCount: 64, userRange: user),
      .valid(wordCount: 64, byteCount: 512))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0xffff, wordCount: 0, userRange: user),
      .refused(.emptyBitmap))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x1000, wordCount: 65, userRange: user),
      .refused(.tooManyWords(65)))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x1004, wordCount: 1, userRange: user),
      .refused(.unalignedBitmapAddress))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x0ff8, wordCount: 1, userRange: user),
      .refused(.invalidBitmapSpan(.belowUserRange)))
    XCTAssertEqual(
      assessVirtualMachineDirtyLogWire(bitmapAddress: 0x1ff8, wordCount: 2, userRange: user),
      .refused(.invalidBitmapSpan(.extendsBeyondUserEnd)))
  }

  func testInterruptKindAndTrailingMetadataShape() {
    XCTAssertEqual(
      assessVirtualMachineInterruptWire(kind: 0, first: 7, second: 0, third: 0),
      .valid(kind: 0, first: 7, second: 0, third: 0))
    XCTAssertEqual(
      assessVirtualMachineInterruptWire(kind: 1, first: 7, second: 8, third: 9),
      .valid(kind: 1, first: 7, second: 8, third: 9))
    XCTAssertEqual(
      assessVirtualMachineInterruptWire(kind: 2, first: 0, second: 0, third: 0),
      .refused(.unknownKind(2)))
    XCTAssertEqual(
      assessVirtualMachineInterruptWire(kind: 0, first: 7, second: 1, third: 0),
      .refused(.nonzeroTrailingMetadata(second: 1, third: 0)))
    XCTAssertEqual(
      assessVirtualMachineInterruptWire(kind: 0, first: 7, second: 0, third: 2),
      .refused(.nonzeroTrailingMetadata(second: 0, third: 2)))
  }

  func testRunExitRecordIsFixedAlignedWordSpan() {
    XCTAssertEqual(assessVirtualCpuExitWire(exitAddress: 0x1000, userRange: user), .valid)
    XCTAssertEqual(
      assessVirtualCpuExitWire(exitAddress: 0x1fa0, userRange: user), .valid)
    XCTAssertEqual(
      assessVirtualCpuExitWire(exitAddress: 0x1004, userRange: user),
      .refused(.unalignedExitAddress))
    XCTAssertEqual(
      assessVirtualCpuExitWire(exitAddress: 0x1fa8, userRange: user),
      .refused(.invalidExitSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessVirtualCpuExitWire(exitAddress: 0x0ff8, userRange: user),
      .refused(.invalidExitSpan(.belowUserRange)))
  }

  func testRegisterSelectorVocabularyIsSeparateFromMalformedWidth() {
    XCTAssertEqual(assessVirtualCpuRegisterSelectorWire(0), .trainVocabulary(selector: 0))
    XCTAssertEqual(assessVirtualCpuRegisterSelectorWire(7), .trainVocabulary(selector: 7))
    XCTAssertEqual(assessVirtualCpuRegisterSelectorWire(8), .unsupportedSelector(8))
    XCTAssertEqual(assessVirtualCpuRegisterSelectorWire(.max), .unsupportedSelector(.max))
  }

  func testRegisterBufferShapeAndUniversalFixedWidths() {
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1000, wordCount: 16, expectedWordCount: 16, userRange: user),
      .valid(wordCount: 16, byteCount: 128))
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1000, wordCount: 15, expectedWordCount: 16, userRange: user),
      .refused(.wrongWordCount(expected: 16, actual: 15)))
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1000, wordCount: 0, expectedWordCount: 16, userRange: user),
      .refused(.emptyRegisterBank))
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0, wordCount: 1, expectedWordCount: 1, userRange: user),
      .refused(.zeroRegisterAddress))
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1004, wordCount: 1, expectedWordCount: 1, userRange: user),
      .refused(.unalignedRegisterAddress))
    let overflowing = UInt64.max / 8 + 1
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1000, wordCount: overflowing, expectedWordCount: overflowing, userRange: user),
      .refused(.byteCountOverflow(overflowing)))
    XCTAssertEqual(
      assessVirtualCpuRegisterBufferWire(
        address: 0x1ff8, wordCount: 2, expectedWordCount: 2, userRange: user),
      .refused(.invalidRegisterSpan(.extendsBeyondUserEnd)))

    XCTAssertEqual(virtualCpuFixedRegisterWordCount(selector: 1), 2)
    XCTAssertEqual(virtualCpuFixedRegisterWordCount(selector: 2), 1)
    XCTAssertEqual(virtualCpuFixedRegisterWordCount(selector: 3), 24)
    XCTAssertNil(virtualCpuFixedRegisterWordCount(selector: 0))
    XCTAssertNil(virtualCpuFixedRegisterWordCount(selector: 7))

    XCTAssertEqual(
      assessVirtualCpuProgramRegisterWire(address: 0x1000, wordCount: 2, userRange: user),
      .valid(wordCount: 2, byteCount: 16))
    XCTAssertEqual(
      assessVirtualCpuProgramRegisterWire(address: 0x1000, wordCount: 1, userRange: user),
      .refused(.wrongWordCount(expected: 2, actual: 1)))
    XCTAssertEqual(
      assessVirtualCpuCompletionRegisterWire(address: 0x1000, wordCount: 1, userRange: user),
      .valid(wordCount: 1, byteCount: 8))
    XCTAssertEqual(
      assessVirtualCpuCompletionRegisterWire(address: 0x1000, wordCount: 2, userRange: user),
      .refused(.wrongWordCount(expected: 1, actual: 2)))
    XCTAssertEqual(
      assessVirtualCpuSystemRegisterWire(address: 0x1000, wordCount: 24, userRange: user),
      .valid(wordCount: 24, byteCount: 192))
    XCTAssertEqual(
      assessVirtualCpuSystemRegisterWire(address: 0x1000, wordCount: 23, userRange: user),
      .refused(.wrongWordCount(expected: 24, actual: 23)))
  }
}
