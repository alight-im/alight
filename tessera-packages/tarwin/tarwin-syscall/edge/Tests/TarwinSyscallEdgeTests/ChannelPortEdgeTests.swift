import TarwinSyscallEdge
import XCTest

private func putWire64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func portRingDescriptor(
  memory: UInt64 = 44, offset: UInt64 = 0x2000, length: UInt64 = 12_288,
  count: UInt64 = 64, stride: UInt64 = 64, flags: UInt64 = 0
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 48)
  putWire64(memory, into: &bytes, at: 0)
  putWire64(offset, into: &bytes, at: 8)
  putWire64(length, into: &bytes, at: 16)
  putWire64(count, into: &bytes, at: 24)
  putWire64(stride, into: &bytes, at: 32)
  putWire64(flags, into: &bytes, at: 40)
  return bytes
}

final class ChannelPortEdgeTests: XCTestCase {
  func testChannelWriteWireDimensionsAndSpans() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: 0x1000, payloadByteCount: 65_536,
        handlesAddress: 0x11000, handleCount: 64, userRange: user),
      .valid(payloadByteCount: 65_536, handleCount: 64))
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: .max, payloadByteCount: 0,
        handlesAddress: .max, handleCount: 0, userRange: user),
      .valid(payloadByteCount: 0, handleCount: 0))
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: 0x1000, payloadByteCount: 1,
        handlesAddress: 0x11000, handleCount: 65, userRange: user),
      .refused(.tooManyHandles(65)))
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: 0x1000, payloadByteCount: 1,
        handlesAddress: 0x11001, handleCount: 1, userRange: user),
      .refused(.invalidHandleSpan(.misaligned)))
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: 0x1000, payloadByteCount: 65_537,
        handlesAddress: 0x11000, handleCount: 0, userRange: user),
      .refused(.payloadTooLong(65_537)))
    XCTAssertEqual(
      assessChannelWriteWire(
        payloadAddress: 0x1ffff, payloadByteCount: 2,
        handlesAddress: 0x11000, handleCount: 0, userRange: user),
      .refused(.invalidPayloadSpan(.extendsBeyondUserEnd)))
  }

  func testChannelReadWireClampsCapacitiesAndRequiresDisjointOutput() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessChannelReadWire(
        payloadAddress: 0x1000, payloadCapacityWord: UInt64.max,
        handlesAddress: 0x11000, handleCapacityWord: UInt64.max, userRange: user),
      .valid(payloadCapacity: 65_536, handleCapacity: 64))
    XCTAssertEqual(
      assessChannelReadWire(
        payloadAddress: .max, payloadCapacityWord: 0,
        handlesAddress: .max, handleCapacityWord: 0, userRange: user),
      .valid(payloadCapacity: 0, handleCapacity: 0))
    XCTAssertEqual(
      assessChannelReadWire(
        payloadAddress: 0x1000, payloadCapacityWord: 16,
        handlesAddress: 0x1008, handleCapacityWord: 1, userRange: user),
      .refused(.overlappingOutput))
    XCTAssertEqual(
      assessChannelReadWire(
        payloadAddress: 0x1000, payloadCapacityWord: 0,
        handlesAddress: 0x11001, handleCapacityWord: 1, userRange: user),
      .refused(.invalidHandleSpan(.misaligned)))
    XCTAssertEqual(
      assessChannelReadWire(
        payloadAddress: 0x1ffff, payloadCapacityWord: 2,
        handlesAddress: 0x11000, handleCapacityWord: 0, userRange: user),
      .refused(.invalidPayloadSpan(.extendsBeyondUserEnd)))
  }

  func testChannelCallWireMessageAndCapacityWidths() {
    let user: Range<UInt64> = 0x1000..<0x30000
    let facts = ChannelCallWireFacts(
      requestByteCount: 24, requestHandleCount: 1,
      responseByteCapacity: 65_536, responseHandleCapacity: 64)
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0x2000, requestHandleCount: 1,
        responseAddress: 0x3000, responseByteCapacity: 65_536,
        responseHandlesAddress: 0x14000, responseHandleCapacity: 64,
        userRange: user),
      .valid(facts))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: .max, requestHandleCount: 0,
        responseAddress: .max, responseByteCapacity: 0,
        responseHandlesAddress: .max, responseHandleCapacity: 0,
        userRange: user),
      .valid(ChannelCallWireFacts(
        requestByteCount: 24, requestHandleCount: 0,
        responseByteCapacity: 0, responseHandleCapacity: 0)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 23,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 0, responseByteCapacity: 0,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.requestTooShort(23)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 65_537,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 0, responseByteCapacity: 0,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.requestTooLong(65_537)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0x2000, requestHandleCount: 65,
        responseAddress: 0, responseByteCapacity: 0,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.tooManyRequestHandles(65)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 0x3000, responseByteCapacity: UInt64(Int.max) + 1,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.responseCapacityNotInt(UInt64(Int.max) + 1)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 0x3000, responseByteCapacity: 0,
        responseHandlesAddress: 0x4000, responseHandleCapacity: UInt64(UInt32.max) + 1,
        userRange: user),
      .refused(.responseHandleCapacityNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0x2001, requestHandleCount: 1,
        responseAddress: 0x3000, responseByteCapacity: 0,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.invalidRequestHandleSpan(.misaligned)))
    XCTAssertEqual(
      assessChannelCallWire(
        requestAddress: 0x1000, requestByteCount: 24,
        requestHandlesAddress: 0, requestHandleCount: 0,
        responseAddress: 0x2ffff, responseByteCapacity: 2,
        responseHandlesAddress: 0, responseHandleCapacity: 0, userRange: user),
      .refused(.invalidResponseSpan(.extendsBeyondUserEnd)))
  }

  func testPortCreateWirePlainAndExactRingDescriptor() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      [UInt8]().withUnsafeBytes { empty in
        assessPortCreateWire(descriptorWord: 0, copied: empty, userRange: user)
      }, .plain)
    let descriptor = portRingDescriptor()
    let valid = descriptor.withUnsafeBytes { raw in
      assessPortCreateWire(descriptorWord: 0x1000, copied: raw, userRange: user)
    }
    XCTAssertEqual(valid, .ring(PortRingWireFacts(
      memory: 44, offset: 0x2000, length: 12_288, entryCount: 64, stride: 64)))
    XCTAssertEqual(
      descriptor.withUnsafeBytes { raw in
        assessPortCreateWire(descriptorWord: 0x1001, copied: raw, userRange: user)
      }, .refused(.invalidDescriptorSpan(.misaligned)))
    XCTAssertEqual(
      assessPortCreateWire(descriptorWord: 0x1000, copied: nil, userRange: user),
      .refused(.descriptorCopyFailed))
  }

  func testPortCreateRingDescriptorRejectsEachMalformedScalar() {
    let user: Range<UInt64> = 0x1000..<0x20000
    func assess(_ descriptor: [UInt8]) -> PortCreateWireAssessment {
      descriptor.withUnsafeBytes { raw in
        assessPortCreateWire(descriptorWord: 0x1000, copied: raw, userRange: user)
      }
    }
    XCTAssertEqual(assess(portRingDescriptor(memory: 0)), .refused(.zeroMemoryHandle))
    XCTAssertEqual(assess(portRingDescriptor(flags: 1)), .refused(.nonzeroFlags(1)))
    XCTAssertEqual(
      assess(portRingDescriptor(count: UInt64(UInt32.max) + 1)),
      .refused(.countNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assess(portRingDescriptor(stride: UInt64(UInt32.max) + 1)),
      .refused(.strideNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(assess(portRingDescriptor(offset: 0x2100)), .refused(.misalignedOffset))
    XCTAssertEqual(assess(portRingDescriptor(length: 0, count: 63)), .refused(.invalidEntryCount(63)))
    XCTAssertEqual(assess(portRingDescriptor(stride: 32)), .refused(.invalidRecordStride(32)))
    XCTAssertEqual(
      assess(portRingDescriptor(length: 12_287)),
      .refused(.lengthMismatch(expected: 12_288, actual: 12_287)))
    XCTAssertEqual(
      assess(portRingDescriptor(offset: 0xffff_ffff_ffff_f000)),
      .refused(.wrappingExtent))
    XCTAssertEqual(
      assess(portRingDescriptor(length: 4096 + 2 * 128 * 64, count: 128)),
      .ring(PortRingWireFacts(
        memory: 44, offset: 0x2000, length: 4096 + 2 * 128 * 64,
        entryCount: 128, stride: 64)))
  }

  func testPortPostWireCopiesCompletionLanesAndIgnoresForcedFields() {
    let user: Range<UInt64> = 0x1000..<0x20000
    var packet = [UInt8](repeating: 0, count: 64)
    putWire64(0x11, into: &packet, at: 0)
    putWire64(0x2222_3333_4444_5555, into: &packet, at: 8)
    putWire64(0x66, into: &packet, at: 16)
    putWire64(UInt64(5) << 32 | 99, into: &packet, at: 24)
    putWire64(0x77, into: &packet, at: 32)
    putWire64(0x88, into: &packet, at: 40)
    putWire64(0x99, into: &packet, at: 48)
    putWire64(0xaa, into: &packet, at: 56)
    let assessment = packet.withUnsafeBytes { raw in
      assessPortPostWire(packetAddress: 0x1000, copied: raw, userRange: user)
    }
    XCTAssertEqual(
      assessment,
      .valid(PortPostWireFacts(
        key: 0x11, errorWord: 0x2222_3333_4444_5555, detail: 0x66, flags: 5,
        result0: 0x77, result1: 0x88, aux: 0x99)))
    XCTAssertEqual(
      packet.withUnsafeBytes { raw in
        assessPortPostWire(packetAddress: 0x1001, copied: raw, userRange: user)
      }, .refused(.invalidPacketSpan(.misaligned)))
    XCTAssertEqual(
      assessPortPostWire(packetAddress: 0x1000, copied: nil, userRange: user),
      .refused(.packetCopyFailed))
  }

  func testPortWaitWireRequiresNonzeroUInt32WholeCompletionArray() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessPortWaitWire(outputAddress: 0x1000, countWord: 2, userRange: user),
      .valid(count: 2, byteCount: 128))
    XCTAssertEqual(
      assessPortWaitWire(outputAddress: 0x1000, countWord: UInt64(UInt32.max) + 1, userRange: user),
      .refused(.countNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessPortWaitWire(outputAddress: .max, countWord: 0, userRange: user),
      .refused(.zeroCount))
    XCTAssertEqual(
      assessPortWaitWire(outputAddress: 0x1001, countWord: 1, userRange: user),
      .refused(.invalidOutputSpan(.misaligned)))
    XCTAssertEqual(
      assessPortWaitWire(outputAddress: 0x1fff8, countWord: 1, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testServiceReceiveWireCapacitiesAndSpans() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: 0x1000, byteCapacity: 8,
        requestHandlesAddress: 0x11000, handleCapacity: 2, userRange: user),
      .valid(byteCapacity: 8, handleCapacity: 2))
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: .max, byteCapacity: 0,
        requestHandlesAddress: .max, handleCapacity: 0, userRange: user),
      .valid(byteCapacity: 0, handleCapacity: 0))
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: 0x1000, byteCapacity: 65_537,
        requestHandlesAddress: 0, handleCapacity: 0, userRange: user),
      .refused(.byteCapacityTooLong(65_537)))
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: 0x1000, byteCapacity: 0,
        requestHandlesAddress: 0x11000, handleCapacity: 65, userRange: user),
      .refused(.tooManyHandles(65)))
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: 0x1000, byteCapacity: 0,
        requestHandlesAddress: 0x11001, handleCapacity: 1, userRange: user),
      .refused(.invalidHandleSpan(.misaligned)))
    XCTAssertEqual(
      assessServiceReceiveWire(
        requestAddress: 0x1ffff, byteCapacity: 2,
        requestHandlesAddress: 0, handleCapacity: 0, userRange: user),
      .refused(.invalidRequestSpan(.extendsBeyondUserEnd)))
  }

  func testServiceReplyWireReplyOnlyAndPackedWaitForms() {
    let user: Range<UInt64> = 0x1000..<0x20000
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: 24,
        handlesAddress: 0x11000, handleCountWord: 1, userRange: user),
      .valid(ServiceReplyWireFacts(
        waitsForRequest: false, responseByteCount: 24, responseHandleCount: 1,
        requestByteCapacity: 0, requestHandleCapacity: 0)))
    let byteWord = UInt64(128) << 32 | 32
    let handleWord = serviceReplyWaitFlag | UInt64(2) << 32 | 1
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: byteWord,
        handlesAddress: 0x11000, handleCountWord: handleWord, userRange: user),
      .valid(ServiceReplyWireFacts(
        waitsForRequest: true, responseByteCount: 32, responseHandleCount: 1,
        requestByteCapacity: 128, requestHandleCapacity: 2)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 0, messageAddress: 0x1000, byteCountWord: 24,
        handlesAddress: 0, handleCountWord: 0, userRange: user),
      .refused(.zeroTransaction))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: 23,
        handlesAddress: 0, handleCountWord: 0, userRange: user),
      .refused(.responseTooShort(23)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: 65_537,
        handlesAddress: 0, handleCountWord: 0, userRange: user),
      .refused(.responseTooLong(65_537)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: 24,
        handlesAddress: 0x11000, handleCountWord: 65, userRange: user),
      .refused(.tooManyResponseHandles(65)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000,
        byteCountWord: UInt64(65_537) << 32 | 24,
        handlesAddress: 0x11000, handleCountWord: serviceReplyWaitFlag,
        userRange: user),
      .refused(.requestByteCapacityTooLong(65_537)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1000, byteCountWord: 24,
        handlesAddress: 0x11001, handleCountWord: 1, userRange: user),
      .refused(.invalidHandleSpan(.misaligned)))
    XCTAssertEqual(
      assessServiceReplyWire(
        transaction: 9, messageAddress: 0x1ffff, byteCountWord: 24,
        handlesAddress: 0, handleCountWord: 0, userRange: user),
      .refused(.invalidMessageSpan(.extendsBeyondUserEnd)))
  }
}
