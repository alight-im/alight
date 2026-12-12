import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class EndpointWireEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x2000

  private func copiedBytes(
    _ bytes: [UInt8], _ body: (UnsafeRawBufferPointer?) -> Void
  ) {
    bytes.withUnsafeBytes { body(UnsafeRawBufferPointer($0)) }
  }

  func testEndpointCreateWireClosedScalarsAndDualStack() {
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 0, protocolWord: 0, optionsWord: 1),
      .valid(family: 0, proto: 0, options: 1))
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 1, protocolWord: 3, optionsWord: 3),
      .valid(family: 1, proto: 3, options: 3))
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 2, protocolWord: 0, optionsWord: 0),
      .refused(.unknownFamily(2)))
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 0, protocolWord: 4, optionsWord: 0),
      .refused(.unknownProtocol(4)))
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 0, protocolWord: 0, optionsWord: 4),
      .refused(.unknownOptions(4)))
    XCTAssertEqual(
      assessEndpointCreateWire(familyWord: 0, protocolWord: 0, optionsWord: 2),
      .refused(.dualStackRequiresIPv6))
  }

  func testEndpointScalarAndAddressWireShapes() {
    XCTAssertEqual(assessEndpointListenWire(backlogWord: 0), .valid)
    XCTAssertEqual(assessEndpointListenWire(backlogWord: UInt64(UInt32.max)), .valid)
    XCTAssertEqual(
      assessEndpointListenWire(backlogWord: UInt64(UInt32.max) + 1),
      .refused(.backlogNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(assessEndpointShutdownWire(howWord: 2), .valid)
    XCTAssertEqual(assessEndpointShutdownWire(howWord: 3), .refused(.unknownShutdownHow(3)))

    XCTAssertEqual(assessEndpointAddressWire(address: 0x1fe0, userRange: user), .valid)
    XCTAssertEqual(
      assessEndpointAddressWire(address: 0x1fe1, userRange: user),
      .refused(.invalidAddressSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessEndpointAddressWire(address: 0x0fff, userRange: user),
      .refused(.invalidAddressSpan(.belowUserRange)))

    XCTAssertEqual(assessEndpointAcceptPeerWire(peerAddress: 0, userRange: user), .validOmitted)
    XCTAssertEqual(assessEndpointAcceptPeerWire(peerAddress: 0x1fe0, userRange: user), .validOutput)
    XCTAssertEqual(
      assessEndpointAcceptPeerWire(peerAddress: 0x1fe1, userRange: user),
      .refused(.invalidAddressSpan(.extendsBeyondUserEnd)))
  }

  func testEndpointVectorWireNonemptyDimensionsSpansAndDirectionalFlags() {
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .send, vectorAddress: 0x1000, countWord: 2, flagsWord: 7, userRange: user),
      .valid(entryCount: 2, byteCount: 32, flags: 7))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .receive, vectorAddress: 0x1000, countWord: 1, flagsWord: 3, userRange: user),
      .valid(entryCount: 1, byteCount: 16, flags: 3))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .sendMany, vectorAddress: 0x1000, countWord: 2, flagsWord: 4, userRange: user),
      .valid(entryCount: 2, byteCount: 112, flags: 4))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .receiveMany, vectorAddress: 0x1000, countWord: 1, flagsWord: 1,
        userRange: user),
      .valid(entryCount: 1, byteCount: 56, flags: 1))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .send, vectorAddress: 0xffff_ffff, countWord: 0, flagsWord: 0, userRange: user),
      .refused(.emptyVector))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .send, vectorAddress: 0x0800, countWord: 1025, flagsWord: 0, userRange: user),
      .refused(.tooManyEntries(1025)))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .sendTo, vectorAddress: 0x1ff8, countWord: 1, flagsWord: 0, userRange: user),
      .refused(.invalidVectorSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .send, vectorAddress: 0x1000, countWord: 1, flagsWord: 8, userRange: user),
      .refused(.unknownFlags(8)))
    XCTAssertEqual(
      assessEndpointVectorWire(
        operation: .receiveFrom, vectorAddress: 0x1000, countWord: 1, flagsWord: 4,
        userRange: user),
      .refused(.unknownFlags(4)))
  }

  func testEndpointSetOptionWireSelectorLengthsSpansAndCopy() {
    copiedBytes([1, 0, 0, 0]) { copied in
      XCTAssertEqual(
        assessEndpointSetOptionWire(
          optionWord: 0, valueAddress: 0x1000, lengthWord: 4, copied: copied, userRange: user),
        .valid(selector: 0, shape: .u32, length: 4))
    }
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 22, valueAddress: 0x1000, lengthWord: 4, copied: nil, userRange: user),
      .refused(.unknownOption(22)))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 0, valueAddress: 0x1000, lengthWord: UInt64(UInt32.max) + 1,
        copied: nil, userRange: user),
      .refused(.lengthNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 0, valueAddress: 0xffff_ffff, lengthWord: 0, copied: nil, userRange: user),
      .refused(.wrongValueLength(selector: 0, shape: .u32, length: 0)))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 10, valueAddress: 0x1000, lengthWord: 35, copied: nil, userRange: user),
      .refused(.wrongValueLength(selector: 10, shape: .multicastMembership, length: 35)))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 0, valueAddress: 0x1ffd, lengthWord: 4, copied: nil, userRange: user),
      .refused(.invalidValueSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 0, valueAddress: 0x1000, lengthWord: 4, copied: nil, userRange: user),
      .refused(.valueCopyFailed))

    copiedBytes(Array(repeating: 0, count: 36)) { copied in
      XCTAssertEqual(
        assessEndpointSetOptionWire(
          optionWord: 11, valueAddress: 0x1000, lengthWord: 36, copied: copied, userRange: user),
        .valid(selector: 11, shape: .multicastMembership, length: 36))
    }
  }

  func testEndpointSetOptionInterfaceNameWireUtf8AndEmptyClear() {
    copiedBytes([0x61, 0x70, 0x70]) { copied in
      XCTAssertEqual(
        assessEndpointSetOptionWire(
          optionWord: 18, valueAddress: 0x1000, lengthWord: 3, copied: copied, userRange: user),
        .valid(selector: 18, shape: .interfaceName, length: 3))
    }
    copiedBytes([0x80]) { copied in
      XCTAssertEqual(
        assessEndpointSetOptionWire(
          optionWord: 18, valueAddress: 0x1000, lengthWord: 1, copied: copied, userRange: user),
        .refused(.malformedUTF8InterfaceName))
    }
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 18, valueAddress: 0xffff_ffff, lengthWord: 0, copied: nil, userRange: user),
      .valid(selector: 18, shape: .interfaceName, length: 0))
    XCTAssertEqual(
      assessEndpointSetOptionWire(
        optionWord: 18, valueAddress: 0x1000, lengthWord: 1, copied: nil, userRange: user),
      .refused(.valueCopyFailed))
  }

  func testEndpointGetOptionWireCapacityIsOutputSlack() {
    XCTAssertEqual(
      assessEndpointGetOptionWire(
        optionWord: 21, outputAddress: 0x1ff0, capacityWord: 16, userRange: user),
      .valid(selector: 21, capacity: 16))
    XCTAssertEqual(
      assessEndpointGetOptionWire(
        optionWord: 0, outputAddress: 0xffff_ffff, capacityWord: 0, userRange: user),
      .zeroLengthNoAccess(selector: 0))
    XCTAssertEqual(
      assessEndpointGetOptionWire(
        optionWord: 22, outputAddress: 0x1000, capacityWord: 4, userRange: user),
      .refused(.unknownOption(22)))
    XCTAssertEqual(
      assessEndpointGetOptionWire(
        optionWord: 0, outputAddress: 0x1000, capacityWord: UInt64(UInt32.max) + 1,
        userRange: user),
      .refused(.capacityNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessEndpointGetOptionWire(
        optionWord: 0, outputAddress: 0x1fff, capacityWord: 2, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }
}
