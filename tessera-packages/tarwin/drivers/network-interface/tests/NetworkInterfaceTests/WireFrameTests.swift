import NetworkInterface
import XCTest

/// Behavioral and parity tests of the shared Ethernet/IP flow classifier.
/// Frame checksums are filled by the independent word-sum implementation at
/// the bottom of the file rather than by calling the production parser.
final class WireFrameTests: XCTestCase {
  private let station: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x01]
  private let peer: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x02]

  func testPublishedIPv4ChecksumVectorCarriesAUDPFlow() throws {
    // RFC-era IPv4 checksum example: with the checksum field zeroed this
    // header's correct checksum is 0xb861. The total length leaves exactly
    // ninety-five bytes for one UDP datagram after the twenty-byte header.
    var ip: [UInt8] = [
      0x45, 0x00, 0x00, 0x73, 0x00, 0x00, 0x40, 0x00,
      0x40, 0x11, 0x00, 0x00, 192, 168, 0, 1, 192, 168, 0, 199,
    ]
    XCTAssertEqual(referenceChecksum(ip), 0xb861)
    replace16(&ip, at: 10, with: 0xb861)
    let udp = udpSegment(
      source: Array(ip[12..<16]), destination: Array(ip[16..<20]), ipv6: false,
      sourcePort: 1024, destinationPort: 80, payload: Array(repeating: 7, count: 87))
    let frame = ethernet(type: 0x0800) + ip + udp
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(layout.networkProtocol, .ipv4)
    XCTAssertEqual(layout.transportProtocol, .udp)
    XCTAssertEqual(layout.flow.source, [192, 168, 0, 1])
    XCTAssertEqual(layout.flow.destination, [192, 168, 0, 199])
    XCTAssertEqual(layout.flow.sourcePort, 1024)
    XCTAssertEqual(layout.flow.destinationPort, 80)
    XCTAssertEqual(layout.networkOffset, 14)
    XCTAssertEqual(layout.transportOffset, 34)
    XCTAssertEqual(layout.networkBytes, 115)
    XCTAssertEqual(layout.trailingBytes, 0)
  }

  func testNestedProviderTagsMoveTheNetworkAndTransportOffsetsExactly() throws {
    let frame = tcpIPv4Frame(nestedTags: true, trailingPadding: 4)
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(layout.vlanTagCount, 2)
    XCTAssertEqual(layout.ethernetHeaderBytes, 22)
    XCTAssertEqual(layout.networkOffset, 22)
    XCTAssertEqual(layout.transportOffset, 42)
    XCTAssertEqual(layout.transportProtocol, .tcp)
    XCTAssertEqual(layout.flow.source, [192, 0, 2, 1])
    XCTAssertEqual(layout.flow.destination, [198, 51, 100, 2])
    XCTAssertEqual(layout.trailingBytes, 4)
  }

  func testIPv6ExtensionChainClassifiesTheUDPFlowBehindIt() throws {
    let frame = udpIPv6Frame(extensions: true)
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(layout.networkProtocol, .ipv6)
    XCTAssertEqual(layout.transportProtocol, .udp)
    XCTAssertEqual(layout.networkOffset, 14)
    // Three eight-byte extension headers sit between the base header and UDP.
    XCTAssertEqual(layout.transportOffset, 14 + 40 + 24)
    XCTAssertEqual(layout.flow.source, ipv6Source)
    XCTAssertEqual(layout.flow.destination, ipv6Destination)
    XCTAssertEqual(layout.flow.sourcePort, 4096)
    XCTAssertEqual(layout.flow.destinationPort, 53)
  }

  func testMalformedAndUnsupportedFramesFailWithExactClassificationEvidence() {
    let valid = tcpIPv4Frame()
    var cases: [(frame: [UInt8], refusal: NetworkFrameParseRefusal)] = [
      (Array(valid.prefix(13)), .truncated),
      (ethernet(type: 0x0806) + Array(valid.dropFirst(14)), .unsupportedEtherType(0x0806)),
    ]

    var badTransport = valid
    badTransport[34 + 16] ^= 1
    cases.append((badTransport, .invalidTransportChecksum))

    var badHeaderChecksum = valid
    badHeaderChecksum[14 + 8] ^= 1
    cases.append((badHeaderChecksum, .invalidIPv4Checksum))

    var reservedFlag = valid
    reservedFlag[14 + 6] |= 0x80
    repairIPv4Checksum(&reservedFlag, at: 14)
    cases.append((reservedFlag, .invalidIPv4Header))

    var fragmented = valid
    fragmented[14 + 6] |= 0x20
    repairIPv4Checksum(&fragmented, at: 14)
    cases.append((fragmented, .fragmentedIP))

    var unsupported = valid
    unsupported[14 + 9] = 1
    repairIPv4Checksum(&unsupported, at: 14)
    cases.append((unsupported, .unsupportedTransportProtocol(1)))

    var shortUDP = udpIPv4Frame()
    shortUDP[34 + 4] = 0
    shortUDP[34 + 5] = 7
    cases.append((shortUDP, .invalidTransportHeader))

    var jumbogram = udpIPv6Frame(extensions: false)
    jumbogram[14 + 4] = 0
    jumbogram[14 + 5] = 0
    cases.append((jumbogram, .invalidIPv6Header))

    let repeatedHopByHop = udpIPv6Frame(
      chain: [0, 0, 0, 0, 0, 0, 0, 0] + [17, 0, 0, 0, 0, 0, 0, 0],
      firstNextHeader: 0)
    cases.append((repeatedHopByHop, .invalidIPv6Chain))

    let fragmentBehindIPv6 = udpIPv6Frame(
      chain: [17, 0, 0, 0, 0, 0, 0, 0], firstNextHeader: 44)
    cases.append((fragmentBehindIPv6, .fragmentedIP))

    let overrunChain = udpIPv6Frame(
      chain: [17, 2, 0, 0, 0, 0, 0, 0], firstNextHeader: 0)
    cases.append((overrunChain, .invalidIPv6Chain))

    for (index, entry) in cases.enumerated() {
      XCTAssertEqual(refusal(of: entry.frame), entry.refusal, "case \(index)")
    }
  }

  func testTransportChecksumOffloadEvidenceDoesNotRelaxIPStructure() throws {
    var frame = tcpIPv4Frame()
    frame[34 + 16] ^= 1
    XCTAssertEqual(refusal(of: frame), .invalidTransportChecksum)
    let accepted = NetworkFrameLayout.parse(frame, transportChecksumValidated: true)
    XCTAssertNotNil(accepted.success)

    frame[14 + 8] ^= 1
    XCTAssertEqual(
      refusal(of: frame, transportChecksumValidated: true), .invalidIPv4Checksum)
  }

  func testAuthenticationHeaderUsesItsOwnIPv6LengthUnit() throws {
    // AH's Payload Len is in four-byte words minus two, unlike the
    // eight-byte-minus-one unit of hop-by-hop, routing and destination
    // options. Encoded length one therefore carries a twelve-byte header.
    let chain: [UInt8] = [17, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    let frame = udpIPv6Frame(chain: chain, firstNextHeader: 51)
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(layout.transportOffset, 14 + 40 + 12)
    XCTAssertEqual(layout.transportProtocol, .udp)
  }

  func testIPv4UDPZeroChecksumIsTheWireNoChecksumForm() throws {
    var frame = udpIPv4Frame()
    frame[34 + 6] = 0
    frame[34 + 7] = 0
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(layout.transportProtocol, .udp)
    XCTAssertEqual(layout.flow.destinationPort, 53)
  }

  func testIPv6UDPZeroChecksumIsNeverOffloadEvidence() {
    var frame = udpIPv6Frame(extensions: false)
    let udp = 14 + 40
    frame[udp + 6] = 0
    frame[udp + 7] = 0
    XCTAssertEqual(refusal(of: frame), .invalidTransportChecksum)
    XCTAssertEqual(
      refusal(of: frame, transportChecksumValidated: true), .invalidTransportChecksum)
  }

  func testFrameQueueMatchesTheIndependentlyParsedFlowAndMalformedInputHasNone() throws {
    let keyBytes = (0..<40).map { UInt8($0) }
    let indirection = [0, 1, 2, 1, 0, 2, 1, 2]
    let scaling = try XCTUnwrap(
      NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: indirection))
    let frame = tcpIPv4Frame()
    let layout = try XCTUnwrap(NetworkFrameLayout.parse(frame).success)
    XCTAssertEqual(scaling.queue(forFrame: frame), scaling.queue(for: layout.flow))

    var malformed = frame
    malformed[34 + 16] ^= 1
    XCTAssertNil(scaling.queue(forFrame: malformed))
    XCTAssertEqual(
      scaling.queue(forFrame: malformed, transportChecksumValidated: true),
      scaling.queue(for: layout.flow))
  }

  func testLogicalByteStreamClassificationExactlyMatchesTheContiguousParser() throws {
    let frames = [
      tcpIPv4Frame(),
      tcpIPv4Frame(nestedTags: true, trailingPadding: 4),
      udpIPv4Frame(),
      udpIPv6Frame(extensions: true),
      udpIPv6Frame(extensions: false),
    ]
    for (index, frame) in frames.enumerated() {
      let contiguous = try XCTUnwrap(NetworkFrameLayout.parse(frame).success, "frame \(index)")
      let logical = try XCTUnwrap(
        NetworkFrameLayout.parse(
          byteCount: frame.count, byteAt: scatteredAccess(frame)).success,
        "frame \(index)")
      XCTAssertEqual(logical, contiguous, "frame \(index)")
    }
  }

  func testLogicalByteStreamRefusalsAndOffloadEvidenceMatchExactly() throws {
    var frame = tcpIPv4Frame()
    frame[34 + 16] ^= 1
    let contiguousRefusal = refusal(of: frame)
    guard case .failure(let logicalRefusal) = NetworkFrameLayout.parse(
      byteCount: frame.count, byteAt: scatteredAccess(frame))
    else { return XCTFail("the corrupted logical frame parsed") }
    XCTAssertEqual(logicalRefusal, contiguousRefusal)

    let contiguousOffloaded = NetworkFrameLayout.parse(frame, transportChecksumValidated: true)
    let logicalOffloaded = NetworkFrameLayout.parse(
      byteCount: frame.count, byteAt: scatteredAccess(frame), transportChecksumValidated: true)
    XCTAssertEqual(try XCTUnwrap(logicalOffloaded.success), try XCTUnwrap(contiguousOffloaded.success))
  }

  func testLogicalByteStreamAgreesAcrossADeterministicMutationCampaign() throws {
    let bases = [tcpIPv4Frame(), udpIPv4Frame(), udpIPv6Frame(extensions: true)]
    for baseIndex in bases.indices {
      for mutation in 0..<40 {
        var frame = bases[baseIndex]
        let position = (mutation &* 17 &+ baseIndex &* 11) % frame.count
        frame[position] ^= UInt8(truncatingIfNeeded: 1 &+ mutation &* 13)
        let contiguous = NetworkFrameLayout.parse(frame)
        let logical = NetworkFrameLayout.parse(
          byteCount: frame.count, byteAt: scatteredAccess(frame))
        switch (contiguous, logical) {
        case (.success(let expected), .success(let actual)):
          XCTAssertEqual(actual, expected, "base \(baseIndex) mutation \(mutation)")
        case (.failure(let expected), .failure(let actual)):
          XCTAssertEqual(actual, expected, "base \(baseIndex) mutation \(mutation)")
        default:
          XCTFail("parser outcomes diverged for base \(baseIndex) mutation \(mutation)")
        }
      }
    }
  }

  func testLogicalByteStreamSelectsTheSameRSSQueue() throws {
    let keyBytes = (0..<40).map { UInt8($0) }
    let scaling = try XCTUnwrap(
      NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 4, indirection: nil))
    let frame = tcpIPv4Frame(nestedTags: true)
    XCTAssertEqual(
      scaling.queue(forFrame: frame.count, byteAt: scatteredAccess(frame)),
      scaling.queue(forFrame: frame))
  }

  func testALogicalByteGapNeverRelaxesValidation() {
    let frame = tcpIPv4Frame()
    let missingLastPayloadByte: (Int) -> UInt8? = { index in
      index == frame.count - 1 ? nil : frame[index]
    }
    guard case .failure = NetworkFrameLayout.parse(
      byteCount: frame.count, byteAt: missingLastPayloadByte)
    else { return XCTFail("a missing logical byte parsed as a complete frame") }
  }

  func testChecksumAndTransportHeaderPositionsArePartOfTheValidatedLayout() throws {
    let tcp = try XCTUnwrap(NetworkFrameLayout.parse(tcpIPv4Frame()).success)
    XCTAssertEqual(tcp.transportHeaderBytes, 20)
    XCTAssertEqual(tcp.transportChecksumOffset, 16)
    XCTAssertEqual(tcp.transportChecksumPosition, 34 + 16)

    let udp = try XCTUnwrap(NetworkFrameLayout.parse(udpIPv4Frame()).success)
    XCTAssertEqual(udp.transportHeaderBytes, 8)
    XCTAssertEqual(udp.transportChecksumOffset, 6)
    XCTAssertEqual(udp.transportChecksumPosition, 34 + 6)
  }

  /// Test-only scatter/gather byte access. The production parser sees no
  /// contiguous array through this closure: every lookup walks the chunk
  /// table, so equality with the contiguous parser proves the logical-byte
  /// form rather than accidental use of the test frame's storage.
  private func scatteredAccess(_ frame: [UInt8]) -> (Int) -> UInt8? {
    var chunks: [[UInt8]] = []
    var at = 0
    while at < frame.count {
      let end = min(at + 7, frame.count)
      chunks.append(Array(frame[at..<end]))
      at = end
    }
    return { index in
      var base = 0
      for chunk in chunks {
        if index >= base && index < base + chunk.count { return chunk[index - base] }
        base += chunk.count
      }
      return nil
    }
  }

  func testMaximumSizeFrameClassificationIsOneBoundedPass() throws {
    // A maximum non-jumbogram IPv4 packet: twenty bytes of IP header, eight
    // of UDP and 65,507 bytes of payload. Repeating parses proves there is
    // no hidden retained history; the operation itself is the wire-format
    // pass its checksum requires. Time is printed rather than turned into a
    // machine-dependent constant assertion.
    let payload = Array(repeating: UInt8(0xa5), count: 65_507)
    let frame = udpIPv4Frame(payload: payload)
    XCTAssertEqual(frame.count, 14 + 20 + 8 + 65_507)
    let rounds = 200
    let start = ContinuousClock().now
    for _ in 0..<rounds {
      XCTAssertNotNil(NetworkFrameLayout.parse(frame).success)
    }
    let elapsed = ContinuousClock().now - start
    let nanoseconds = Double(elapsed.components.seconds) * 1e9
      + Double(elapsed.components.attoseconds) / 1e9
    print("benchmark maximum frame flow classification: \(Int(nanoseconds / Double(rounds))) ns each over \(rounds)")
  }

  // MARK: Independent frame construction

  private var ipv6Source: [UInt8] { [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 10) + [0, 1] }
  private var ipv6Destination: [UInt8] { [0x20, 0x01, 0x0d, 0xb8] + Array(repeating: 0, count: 10) + [0, 2] }

  private func ethernet(type: UInt16, nestedTags: Bool = false) -> [UInt8] {
    var frame = peer + station
    if nestedTags {
      frame += bytes16(0x8100) + bytes16(0x0064) + bytes16(0x88a8) + bytes16(0x00c8)
    }
    frame += bytes16(type)
    return frame
  }

  private func tcpIPv4Frame(nestedTags: Bool = false, trailingPadding: Int = 0) -> [UInt8] {
    tcpIPv4Frame(payload: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], nestedTags: nestedTags, trailingPadding: trailingPadding)
  }

  private func tcpIPv4Frame(
    payload: [UInt8], nestedTags: Bool = false, trailingPadding: Int = 0
  ) -> [UInt8] {
    let source: [UInt8] = [192, 0, 2, 1]
    let destination: [UInt8] = [198, 51, 100, 2]
    var tcp: [UInt8] = bytes16(1024) + bytes16(443)
    tcp += bytes32(0x0102_0304) + bytes32(0x0506_0708)
    tcp += [0x50, 0x18] + bytes16(4096) + [0, 0] + bytes16(0) + payload
    let checksum = referenceTransportChecksum(
      source: source, destination: destination, ipv6: false, protocolNumber: 6, transport: tcp)
    replace16(&tcp, at: 16, with: checksum)

    var ip = ipv4Header(
      source: source, destination: destination, protocolNumber: 6, transportBytes: tcp.count)
    replace16(&ip, at: 10, with: referenceChecksum(ip))
    return ethernet(type: 0x0800, nestedTags: nestedTags) + ip + tcp
      + Array(repeating: 0, count: trailingPadding)
  }

  private func udpIPv4Frame(payload: [UInt8] = [9, 8, 7, 6, 5, 4, 3, 2, 1]) -> [UInt8] {
    let source: [UInt8] = [192, 0, 2, 1]
    let destination: [UInt8] = [198, 51, 100, 2]
    let udp = udpSegment(
      source: source, destination: destination, ipv6: false,
      sourcePort: 1024, destinationPort: 53, payload: payload)
    var ip = ipv4Header(
      source: source, destination: destination, protocolNumber: 17, transportBytes: udp.count)
    replace16(&ip, at: 10, with: referenceChecksum(ip))
    return ethernet(type: 0x0800) + ip + udp
  }

  private func udpIPv6Frame(extensions: Bool) -> [UInt8] {
    guard extensions else { return udpIPv6Frame(chain: [], firstNextHeader: 17) }
    // Hop-by-hop, routing and destination-options headers, each eight
    // bytes. Their first byte is the following header and their zero
    // length byte means exactly eight bytes in total.
    var chain: [UInt8] = []
    chain += [43, 0, 0, 0, 0, 0, 0, 0]
    chain += [60, 0, 0, 0, 0, 0, 0, 0]
    chain += [17, 0, 0, 0, 0, 0, 0, 0]
    return udpIPv6Frame(chain: chain, firstNextHeader: 0)
  }

  private func udpIPv6Frame(chain: [UInt8], firstNextHeader: UInt8) -> [UInt8] {
    let udp = udpSegment(
      source: ipv6Source, destination: ipv6Destination, ipv6: true,
      sourcePort: 4096, destinationPort: 53, payload: [1, 2, 3, 4])
    var ip: [UInt8] = [0x60, 0, 0, 0]
    ip += bytes16(UInt16(chain.count + udp.count))
    ip.append(firstNextHeader)
    ip.append(64)
    ip += ipv6Source + ipv6Destination + chain
    return ethernet(type: 0x86dd) + ip + udp
  }

  private func ipv4Header(
    source: [UInt8], destination: [UInt8], protocolNumber: UInt8, transportBytes: Int
  ) -> [UInt8] {
    var ip: [UInt8] = [0x45, 0]
    ip += bytes16(UInt16(20 + transportBytes))
    ip += bytes16(0x1234) + bytes16(0x4000)
    ip += [64, protocolNumber, 0, 0] + source + destination
    return ip
  }

  private func udpSegment(
    source: [UInt8], destination: [UInt8], ipv6: Bool,
    sourcePort: UInt16, destinationPort: UInt16, payload: [UInt8]
  ) -> [UInt8] {
    var udp = bytes16(sourcePort) + bytes16(destinationPort)
    udp += bytes16(UInt16(8 + payload.count)) + [0, 0] + payload
    let checksum = referenceTransportChecksum(
      source: source, destination: destination, ipv6: ipv6, protocolNumber: 17, transport: udp)
    replace16(&udp, at: 6, with: checksum)
    return udp
  }

  private func repairIPv4Checksum(_ frame: inout [UInt8], at offset: Int) {
    frame[offset + 10] = 0
    frame[offset + 11] = 0
    let headerBytes = Int(frame[offset] & 0x0f) * 4
    let checksum = referenceChecksum(Array(frame[offset..<(offset + headerBytes)]))
    replace16(&frame, at: offset + 10, with: checksum)
  }

  private func refusal(
    of frame: [UInt8], transportChecksumValidated: Bool = false
  ) -> NetworkFrameParseRefusal? {
    guard case .failure(let refusal) = NetworkFrameLayout.parse(
      frame, transportChecksumValidated: transportChecksumValidated)
    else { return nil }
    return refusal
  }
}

extension Result {
  /// Test-only convenience: the successful value, or nil. Keeping this in
  /// the test target avoids making production callers treat exact refusals
  /// as absence of evidence.
  fileprivate var success: Success? {
    guard case .success(let value) = self else { return nil }
    return value
  }
}

private func bytes16(_ value: UInt16) -> [UInt8] {
  [UInt8(value >> 8), UInt8(value & 0xff)]
}

private func bytes32(_ value: UInt32) -> [UInt8] {
  [
    UInt8(value >> 24), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff),
    UInt8(value & 0xff),
  ]
}

private func replace16(_ bytes: inout [UInt8], at offset: Int, with value: UInt16) {
  bytes[offset] = UInt8(value >> 8)
  bytes[offset + 1] = UInt8(value & 0xff)
}

/// Independent RFC 1071 word sum used to construct test frames. It shares
/// no implementation with the parser: bytes are first gathered as words and
/// only then folded and complemented.
private func referenceChecksum(_ bytes: [UInt8]) -> UInt16 {
  var sum: UInt32 = 0
  var index = 0
  while index + 1 < bytes.count {
    sum &+= (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
    index += 2
  }
  if index < bytes.count { sum &+= UInt32(bytes[index]) << 8 }
  while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
  let checksum = (~sum) & 0xffff
  return UInt16(checksum == 0 ? 0xffff : checksum)
}

private func referenceTransportChecksum(
  source: [UInt8], destination: [UInt8], ipv6: Bool, protocolNumber: UInt8, transport: [UInt8]
) -> UInt16 {
  var pseudo = source + destination
  if ipv6 {
    pseudo += bytes32(UInt32(transport.count)) + [0, 0, 0, protocolNumber]
  } else {
    pseudo += [0, protocolNumber] + bytes16(UInt16(transport.count))
  }
  return referenceChecksum(pseudo + transport)
}
