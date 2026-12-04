import XCTest

@testable import TarwinNetIPv6

final class ICMPv6Tests: XCTestCase {
  private let source = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1)
  private let destination = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2)

  private func packet(
    source: NetAddress? = nil, destination: NetAddress? = nil, next: UInt8 = 6,
    payload: [UInt8], padding: Int = 0
  ) -> [UInt8] {
    var out: [UInt8] = [0x60, 0, 0, 0]
    out.append(UInt8(payload.count >> 8))
    out.append(UInt8(truncatingIfNeeded: payload.count))
    out.append(next)
    out.append(64)
    out += (source ?? self.source).bytes
    out += (destination ?? self.destination).bytes
    out += payload
    if padding > 0 { out += [UInt8](repeating: 0xaa, count: padding) }
    return out
  }

  private func writeErrorPacket(
    invoking: [UInt8], kind: ICMPv6ErrorKind, source overrideSource: NetAddress? = nil,
    linkLayer: ICMPv6LinkEvidence = .unicast, room: Int = 1500
  ) -> (bytes: [UInt8], written: Bool, count: Int) {
    var storage = [UInt8](repeating: 0, count: room)
    return invoking.withPacketBytes { invokingView in
      storage.withUnsafeMutableBytes { storageView in
        var writer = PacketWriter(storageView)
        let written = writeICMPv6ErrorPacket(
          invoking: invokingView, kind: kind, hopLimit: 255, source: overrideSource,
          linkLayer: linkLayer, into: &writer)
        return (Array(storageView.prefix(writer.count)), written, writer.count)
      }
    }
  }

  func testEchoRoundTripAndChecksumFailure() throws {
    let body: [UInt8] = [1, 3, 3, 7]
    var storage = [UInt8](repeating: 0, count: 32)
    let count = storage.withUnsafeMutableBytes { raw -> Int in
      var writer = PacketWriter(raw)
      XCTAssertTrue(
        body.withPacketBytes {
          writeICMPv6Echo(
            request: true, identifier: 0x1234, sequence: 9, body: $0,
            source: source, destination: destination, into: &writer)
        })
      return writer.count
    }
    let message = Array(storage.prefix(count))
    let echo = message.withPacketBytes {
      parseICMPv6Echo($0, source: source, destination: destination)
    }
    XCTAssertEqual(echo?.request, true)
    XCTAssertEqual(echo?.identifier, 0x1234)
    XCTAssertEqual(echo?.sequence, 9)
    XCTAssertEqual(echo?.bodyBytes, body.count)
    var corrupted = message
    corrupted[8] ^= 1
    XCTAssertNil(
      corrupted.withPacketBytes {
        parseICMPv6Echo($0, source: source, destination: destination)
      })
  }

  func testErrorPacketQuotesExactlyToPayloadEndAndParsesBack() throws {
    let tcp: [UInt8] = [0x13, 0x88, 0x01, 0xbb, 1, 2, 3, 4]
    let invoking = packet(payload: tcp, padding: 7)
    let result = writeErrorPacket(
      invoking: invoking, kind: .packetTooBig(mtu: 1280))
    XCTAssertTrue(result.written)
    XCTAssertEqual(result.count, 40 + 8 + invoking.count - 7)
    XCTAssertEqual(result.bytes[6], 58)
    XCTAssertEqual(result.bytes[7], 255)
    XCTAssertEqual(result.bytes[40], 2)
    XCTAssertEqual(result.bytes[41], 0)
    XCTAssertEqual(long32(result.bytes, 44), 1280)
    XCTAssertEqual(Array(result.bytes[48..<result.count]), Array(invoking.prefix(48)))

    let replySource = try XCTUnwrap(NetAddress(result.bytes.sliceArray(8, 16)))
    let replyDestination = try XCTUnwrap(NetAddress(result.bytes.sliceArray(24, 16)))
    let message = Array(result.bytes[40..<result.count])
    let decoded = message.withPacketBytes {
      parseICMPv6Error($0, source: replySource, destination: replyDestination)
    }
    XCTAssertEqual(decoded?.kind, .packetTooBig(mtu: 1280))
    XCTAssertEqual(decoded?.originalProtocol, 6)
    XCTAssertEqual(decoded?.originalSource, source)
    XCTAssertEqual(decoded?.originalDestination, destination)
    XCTAssertEqual(decoded?.sourcePort, 5000)
    XCTAssertEqual(decoded?.destinationPort, 443)
    XCTAssertEqual(decoded?.embeddedBytes, invoking.count - 7)
  }

  func testNoErrorIsOriginatedForAnICMPv6ErrorOrRedirect() throws {
    let udp: [UInt8] = [0, 1, 0, 2, 0, 8, 0, 0]
    let firstInvoking = packet(payload: udp)
    let first = writeErrorPacket(invoking: firstInvoking, kind: .portUnreachable)
    XCTAssertTrue(first.written)
    let second = writeErrorPacket(invoking: first.bytes, kind: .timeExceededHopLimit)
    XCTAssertFalse(second.written)
    XCTAssertEqual(second.count, 0)

    var redirectPayload: [UInt8] = [137, 0, 0, 0, 0, 0, 0, 0]
    redirectPayload += destination.bytes
    redirectPayload += source.bytes
    let redirect = packet(next: 58, payload: redirectPayload)
    XCTAssertFalse(
      writeErrorPacket(invoking: redirect, kind: .timeExceededHopLimit).written)
  }

  func testMulticastInvokingPacketAdmitsOnlyTheRFCExceptions() throws {
    let group = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    let invoking = packet(destination: group, payload: [0, 1, 0, 2])
    XCTAssertFalse(
      writeErrorPacket(
        invoking: invoking, kind: .timeExceededHopLimit, source: destination).written)
    let tooBig = writeErrorPacket(
      invoking: invoking, kind: .packetTooBig(mtu: 1280), source: destination)
    XCTAssertTrue(tooBig.written)

    XCTAssertFalse(
      writeErrorPacket(
        invoking: packet(payload: [0, 1, 0, 2]), kind: .timeExceededHopLimit,
        linkLayer: .multicastOrBroadcast).written)
  }

  func testMulticastParameterProblemExceptionRequiresTheOptionEvidence() throws {
    let group = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
    // Hop-by-hop header: next TCP, one eight-byte unit; an unknown option
    // type 0x80 (action bits 10) with a zero-length body at packet byte 42.
    let hbh: [UInt8] = [6, 0, 0x80, 0, 0, 0, 0, 0]
    let invoking = packet(destination: group, next: 0, payload: hbh + [0, 1, 0, 2])
    let permitted = writeErrorPacket(
      invoking: invoking, kind: .parameterProblem(code: 2, pointer: 42), source: destination)
    XCTAssertTrue(permitted.written)
    XCTAssertFalse(
      writeErrorPacket(
        invoking: invoking, kind: .parameterProblem(code: 2, pointer: 41),
        source: destination).written)
    XCTAssertFalse(
      writeErrorPacket(
        invoking: invoking, kind: .parameterProblem(code: 0, pointer: 42),
        source: destination).written)
  }

  func testEmbeddedExtensionHeadersAndFragmentsControlPortAttribution() throws {
    var original = packet(next: 60, payload: [6, 0, 1, 4, 0, 0, 0, 0, 0x13, 0x88, 0x01, 0xbb])
    let result = writeErrorPacket(invoking: original, kind: .timeExceededHopLimit)
    XCTAssertTrue(result.written)
    let replySource = try XCTUnwrap(NetAddress(result.bytes.sliceArray(8, 16)))
    let replyDestination = try XCTUnwrap(NetAddress(result.bytes.sliceArray(24, 16)))
    let message = Array(result.bytes[40..<result.count])
    let decoded = message.withPacketBytes {
      parseICMPv6Error($0, source: replySource, destination: replyDestination)
    }
    XCTAssertEqual(decoded?.originalProtocol, 6)
    XCTAssertEqual(decoded?.sourcePort, 5000)
    XCTAssertEqual(decoded?.destinationPort, 443)

    // Non-first fragment: UDP, offset one unit, more clear. Protocol is
    // recoverable from the fragment header but transport ports are not.
    original = packet(next: 44, payload: [17, 0, 0, 9, 0, 0, 0, 1, 0, 0, 0, 0])
    let fragmented = writeErrorPacket(invoking: original, kind: .timeExceededHopLimit)
    let fragmentedMessage = Array(fragmented.bytes[40..<fragmented.count])
    let fragmentedDecoded = fragmentedMessage.withPacketBytes {
      parseICMPv6Error($0, source: replySource, destination: replyDestination)
    }
    XCTAssertEqual(fragmentedDecoded?.originalProtocol, 17)
    XCTAssertNil(fragmentedDecoded?.sourcePort)
    XCTAssertNil(fragmentedDecoded?.destinationPort)
  }

  func testUnknownErrorTypeIsPreservedForUpperLayerAttribution() throws {
    let invoking = packet(payload: [0x13, 0x88, 0x01, 0xbb])
    var message = packet(next: 58, payload: [99, 7, 0, 0, 0, 0, 0, 0] + invoking)
    // Compute the bare ICMPv6 checksum over the complete message.
    let icmp = Array(message[40..<message.count])
    let checksum = icmp.withPacketBytes {
      ipv6TransportChecksum(
        message: $0, source: destination, destination: source, transportProtocol: 58)
    }
    putWord(&message, 42, UInt32(try XCTUnwrap(checksum)))
    let bare = Array(message[40..<message.count])
    let decoded = bare.withPacketBytes {
      parseICMPv6Error($0, source: destination, destination: source)
    }
    XCTAssertEqual(decoded?.kind, .other(type: 99, code: 7))
    XCTAssertEqual(decoded?.originalProtocol, 6)
    XCTAssertEqual(decoded?.sourcePort, 5000)
  }

  func testShortWriterChangesNothing() throws {
    let invoking = packet(payload: [0, 1, 0, 2])
    var storage = [UInt8](repeating: 0xcc, count: 20)
    let written = invoking.withPacketBytes { invokingView in
      storage.withUnsafeMutableBytes { raw in
        var writer = PacketWriter(raw)
        let result = writeICMPv6ErrorPacket(
          invoking: invokingView, kind: .hostlessTestKind, hopLimit: 64, into: &writer)
        XCTAssertEqual(writer.count, 0)
        return result
      }
    }
    XCTAssertFalse(written)
    XCTAssertEqual(storage, [UInt8](repeating: 0xcc, count: 20))
  }
}

private extension ICMPv6ErrorKind {
  /// A defined kind used by the writer-room test without giving the test
  /// body a second meaning.
  static var hostlessTestKind: ICMPv6ErrorKind { .portUnreachable }
}

private func long32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  word(bytes, at) << 16 | word(bytes, at + 2)
}

private extension Array where Element == UInt8 {
  func sliceArray(_ start: Int, _ count: Int) -> [UInt8] {
    Array(self[start..<start + count])
  }
}
