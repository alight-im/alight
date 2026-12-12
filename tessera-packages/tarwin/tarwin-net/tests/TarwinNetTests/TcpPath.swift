import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// `TcpPath.writeSegment` and the option writers (decision NET-064),
/// checked against the package's own parser, which verifies the IP header
/// and the TCP checksum of what it is given.
final class TcpPathTests: XCTestCase {
  private let v4 = TcpPath(
    local: NetAddress(v4: 0x0a00_0002), remote: NetAddress(v4: 0x0a00_0001), localPort: 0xa12b,
    remotePort: 4242, mtu: 1500)!
  private let v6 = TcpPath(
    local: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2),
    remote: NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1), localPort: 0xa12b,
    remotePort: 4242, mtu: 1500)!

  /// Write one segment into a buffer of `room` bytes; the bytes written, or
  /// nil when the writer refused (having written nothing).
  private func write(
    _ path: TcpPath, flags: UInt8 = 0x18, options: [UInt8] = [], data: [UInt8] = [],
    ae: Bool = false, mark: IpEcn? = nil, seed: Bool = false, referenced: Int = 0,
    room: Int = 2048, file: StaticString = #filePath, line: UInt = #line
  ) -> [UInt8]? {
    var buffer = [UInt8](repeating: 0xee, count: room)
    let count = buffer.withUnsafeMutableBytes { raw -> Int? in
      var writer = PacketWriter(raw)
      let written = options.withPacketBytes { options in
        data.withPacketBytes { data in
          path.writeSegment(
            sequence: 0x0102_0304, acknowledgment: 0x0506_0708, flags: flags, window: 4096,
            options: options, data: data, ae: ae, mark: mark, segmentedChecksumSeed: seed,
            referencedBytes: referenced, to: &writer)
        }
      }
      if !written { XCTAssertEqual(writer.count, 0, "a refused write moved the cursor", file: file, line: line) }
      return written ? writer.count : nil
    }
    guard let count else {
      XCTAssertTrue(buffer.allSatisfy { $0 == 0xee }, "a refused write changed bytes", file: file, line: line)
      return nil
    }
    return Array(buffer[..<count])
  }

  /// One's-complement sum of `bytes`, continuing from `initial`, folded.
  private func sum(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt32 {
    var total = initial
    var index = bytes.startIndex
    while index < bytes.endIndex {
      let low = index + 1 < bytes.endIndex ? UInt32(bytes[index + 1]) : 0
      total += UInt32(bytes[index]) << 8 | low
      index += 2
    }
    while total >> 16 != 0 { total = (total & 0xffff) + (total >> 16) }
    return total
  }

  func testWrittenSegmentsParseBackWithTheirFields() throws {
    for path in [v4, v6] {
      for data in [[UInt8](), [7], [1, 2, 3, 4], [UInt8](repeating: 0x5a, count: 1001)] {
        let packet = try XCTUnwrap(write(path, data: data, ae: true, mark: .ect1))
        let segment = try XCTUnwrap(packet.withPacketBytes { parseTcpSegment($0) })
        XCTAssertEqual(segment.family, path.family)
        XCTAssertEqual(segment.source, path.localAddress)
        XCTAssertEqual(segment.destination, path.remoteAddress)
        XCTAssertEqual(segment.sourcePort, path.localPort)
        XCTAssertEqual(segment.destinationPort, path.remotePort)
        XCTAssertEqual(segment.sequence, 0x0102_0304)
        XCTAssertEqual(segment.ack, 0x0506_0708)
        XCTAssertEqual(segment.flags, 0x18)
        XCTAssertEqual(segment.window, 4096)
        XCTAssertEqual(segment.ecn, .ect1)
        XCTAssertTrue(segment.ae)
        XCTAssertEqual(
          Array(packet[segment.payload.offset..<segment.payload.offset + segment.payload.count]),
          data)
        XCTAssertEqual(packet.count, path.headerLength(optionBytes: 0) + data.count)
      }
    }
  }

  func testEndpointEmissionFieldsReachTheIpHeader() throws {
    for base in [v4, v6] {
      var path = base
      path.hops = 9
      path.dscp = 46
      let marked = try XCTUnwrap(write(path, mark: .ect1))
      let plain = try XCTUnwrap(write(path))
      XCTAssertEqual(ipEcn(marked), .ect1)
      XCTAssertEqual(ipEcn(plain), .notEct)
      for packet in [marked, plain] {
        let v6 = packet[0] >> 4 == 6
        let trafficClass = v6 ? packet[0] << 4 | packet[1] >> 4 : packet[1]
        XCTAssertEqual(trafficClass >> 2, 46)
        XCTAssertEqual(packet[v6 ? 7 : 8], 9)
        XCTAssertNotNil(packet.withPacketBytes { parseTcpSegment($0) })
      }
    }
  }

  func testOptionsArePaddedToAWordAndParseBack() throws {
    for path in [v4, v6] {
      var options = [UInt8](repeating: 0, count: 40)
      let count = options.withUnsafeMutableBytes { raw -> Int in
        var writer = PacketWriter(raw)
        XCTAssertTrue(
          writeTcpSynOptions(path, sack: true, shift: 7, timestamp: 0xdead_beef, echo: 0x1234_5678, to: &writer))
        return writer.count
      }
      XCTAssertEqual(count % 4, 1, "the fixture must need padding")
      let packet = try XCTUnwrap(write(path, flags: 2, options: Array(options[..<count]), data: [9, 9, 9]))
      XCTAssertEqual(packet.count, path.headerLength(optionBytes: count) + 3)
      let segment = try XCTUnwrap(packet.withPacketBytes { parseTcpSegment($0) })
      XCTAssertEqual(segment.options.mss, UInt16(path.mss))
      XCTAssertTrue(segment.options.sackPermitted)
      XCTAssertEqual(segment.options.scale, 7)
      XCTAssertEqual(segment.options.timestamp, 0xdead_beef)
      XCTAssertEqual(segment.options.timestampEcho, 0x1234_5678)
      XCTAssertEqual(segment.payload.count, 3)
    }
  }

  func testSynOptionsHoldOnlyWhatWasAsked() throws {
    var options = [UInt8](repeating: 0, count: 40)
    let count = options.withUnsafeMutableBytes { raw -> Int in
      var writer = PacketWriter(raw)
      XCTAssertTrue(writeTcpSynOptions(v4, sack: false, shift: nil, timestamp: nil, echo: 0, to: &writer))
      return writer.count
    }
    let packet = try XCTUnwrap(write(v4, flags: 2, options: Array(options[..<count])))
    let segment = try XCTUnwrap(packet.withPacketBytes { parseTcpSegment($0) })
    XCTAssertEqual(segment.options.mss, UInt16(v4.mss))
    XCTAssertFalse(segment.options.sackPermitted)
    XCTAssertNil(segment.options.scale)
    XCTAssertNil(segment.options.timestamp)
  }

  func testOptionWritersRefuseWithoutWriting() {
    var small = [UInt8](repeating: 0xee, count: 11)
    small.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      XCTAssertFalse(writeTcpTimestamp(1, echo: 2, to: &writer))
      XCTAssertFalse(writeTcpSynOptions(v4, sack: true, shift: 3, timestamp: 1, echo: 2, to: &writer))
      XCTAssertEqual(writer.count, 0)
    }
    XCTAssertTrue(small.allSatisfy { $0 == 0xee })
  }

  /// What a checksum-offloading interface does: sum the transport bytes
  /// onto the seed in the checksum field and complement.
  private func hardwareCompleted(_ packet: [UInt8], ip: Int) -> [UInt8] {
    var completed = packet
    let seed = UInt32(packet[ip + 16]) << 8 | UInt32(packet[ip + 17])
    completed[ip + 16] = 0
    completed[ip + 17] = 0
    let value = 0xffff ^ sum(completed[ip...], seed)
    completed[ip + 16] = UInt8(value >> 8)
    completed[ip + 17] = UInt8(value & 0xff)
    return completed
  }

  func testOffloadSeedIsCompletedByTheInterfaceToAValidSegment() throws {
    for base in [v4, v6] {
      var path = base
      path.checksumOffload = true
      for data in [[UInt8](), [1, 2, 3], [UInt8](repeating: 0xff, count: 600)] {
        let seeded = try XCTUnwrap(write(path, data: data))
        let software = try XCTUnwrap(write(base, data: data))
        XCTAssertNil(seeded.withPacketBytes { parseTcpSegment($0) }, "a seed is not a checksum")
        XCTAssertEqual(hardwareCompleted(seeded, ip: path.ip), software)
        // A superframe is seeded whether or not the interface offloads
        // ordinary checksums.
        XCTAssertEqual(try XCTUnwrap(write(base, data: data, seed: true)), seeded)
      }
    }
  }

  func testReferencedPayloadCompletesThePartialSum() throws {
    for path in [v4, v6] {
      for payload in [[UInt8](repeating: 0xa7, count: 513), [0xff, 0xff], [1]] {
        let headers = try XCTUnwrap(write(path, referenced: payload.count))
        XCTAssertEqual(headers.count, path.headerLength(optionBytes: 0))
        // The publisher adds the payload's sum to the field and complements.
        var completedHeaders = headers
        completedHeaders.withUnsafeMutableBytes { raw in
          XCTAssertTrue(completeReferencedChecksum(raw, payloadSum: sum(payload[...])))
        }
        let packet = completedHeaders + payload
        let segment = try XCTUnwrap(packet.withPacketBytes { parseTcpSegment($0) })
        XCTAssertEqual(segment.payload.count, payload.count)
        XCTAssertEqual(packet, try XCTUnwrap(write(path, data: payload)))
      }
    }
  }

  func testReferencedChecksumRefusesAHeaderItCannotProve() throws {
    let good = try XCTUnwrap(write(v4, referenced: 1))
    for cut in [0, 19, v4.ip + 19] {
      var bad = Array(good[..<min(cut, good.count)])
      let before = bad
      bad.withUnsafeMutableBytes { raw in
        XCTAssertFalse(completeReferencedChecksum(raw, payloadSum: 1))
      }
      XCTAssertEqual(bad, before)
    }
    var unknown = good
    unknown[0] = 0x50
    unknown.withUnsafeMutableBytes { raw in
      XCTAssertFalse(completeReferencedChecksum(raw, payloadSum: 1))
    }
  }

  func testWriteRefusesWhatCannotBeSent() throws {
    let needed = v4.headerLength(optionBytes: 0) + 10
    let data = [UInt8](repeating: 1, count: 10)
    XCTAssertNil(write(v4, data: data, room: needed - 1))
    XCTAssertNotNil(write(v4, data: data, room: needed))
    XCTAssertNil(write(v4, options: [UInt8](repeating: 1, count: 41)))
    XCTAssertNotNil(write(v4, options: [UInt8](repeating: 1, count: 40)))
    // The IP length field states at most 65,535 bytes of packet (IPv4) or
    // of payload (IPv6).
    XCTAssertNil(write(v4, referenced: 65_535 - 40 + 1))
    XCTAssertNotNil(write(v4, referenced: 65_535 - 40))
    XCTAssertNil(write(v6, referenced: 65_535 - 20 + 1))
    XCTAssertNotNil(write(v6, referenced: 65_535 - 20))
    XCTAssertNil(write(v4, referenced: -1))
  }

  func testASegmentIsWrittenAtTheCursorAfterEarlierBytes() throws {
    var buffer = [UInt8](repeating: 0, count: 256)
    let alone = try XCTUnwrap(write(v6, data: [1, 2, 3, 4, 5]))
    let count = buffer.withUnsafeMutableBytes { raw -> Int in
      var writer = PacketWriter(raw)
      XCTAssertTrue(writer.append(zeros: 14))
      let data: [UInt8] = [1, 2, 3, 4, 5]
      XCTAssertTrue(
        data.withPacketBytes { data in
          v6.writeSegment(
            sequence: 0x0102_0304, acknowledgment: 0x0506_0708, flags: 0x18, window: 4096,
            options: PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)), data: data,
            to: &writer)
        })
      return writer.count
    }
    XCTAssertEqual(Array(buffer[14..<count]), alone)
  }

  func testPathAdmitsOnlyUnicastEndsOfOneFamilyWithinTheFamilyMtu() {
    let a = NetAddress(v4: 0x0a00_0002)
    let b = NetAddress(v4: 0x0a00_0001)
    let six = NetAddress(v6High: 0x2001_0db8_0000_0000, low: 1)
    func path(_ local: NetAddress, _ remote: NetAddress, mtu: Int = 1500, port: UInt16 = 1, hops: UInt8 = 64, dscp: UInt8 = 0)
      -> TcpPath?
    {
      TcpPath(local: local, remote: remote, localPort: port, remotePort: 2, mtu: mtu, hops: hops, dscp: dscp)
    }
    XCTAssertNotNil(path(a, b))
    XCTAssertNil(path(a, six))
    XCTAssertNil(path(NetAddress(v4: 0), b))
    XCTAssertNil(path(a, NetAddress(v4: 0xe000_0001)))
    XCTAssertNil(path(a, NetAddress(v4: 0xffff_ffff)))
    XCTAssertNil(path(six, NetAddress(v6High: 0, low: 0)))
    XCTAssertNil(path(six, NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)))
    XCTAssertNil(path(a, b, port: 0))
    XCTAssertNil(path(a, b, hops: 0))
    XCTAssertNil(path(a, b, dscp: 64))
    // Each family's minimum MTU is the least a path may have.
    XCTAssertNotNil(path(a, b, mtu: 68))
    XCTAssertNil(path(a, b, mtu: 67))
    XCTAssertNil(path(six, NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2), mtu: 1279))
    XCTAssertNotNil(path(six, NetAddress(v6High: 0x2001_0db8_0000_0000, low: 2), mtu: 1280))
    XCTAssertNil(path(a, b, mtu: 65_536))
  }

  func testArrayFormsAgreeWithTheWriter() throws {
    let path = try XCTUnwrap(
      TcpPath(local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 0xa12b, remotePort: 4242, mtu: 1500))
    XCTAssertEqual(path, v4)
    XCTAssertEqual(path.local, [10, 0, 0, 2])
    XCTAssertEqual(path.remote, [10, 0, 0, 1])
    XCTAssertNil(TcpPath(local: [10, 0, 0], remote: [10, 0, 0, 1], localPort: 1, remotePort: 2, mtu: 1500))
    let options = tcpTimestamp(5, echo: 6)
    let encoded = path.encode(0x0102_0304, 0x0506_0708, 0x18, 4096, options, [1, 2, 3], mark: .ect1)
    XCTAssertEqual(encoded, try XCTUnwrap(write(v4, options: options, data: [1, 2, 3], mark: .ect1)))
    let segment = try XCTUnwrap(tcpSegment(encoded))
    XCTAssertTrue(path.matches(segment) == false, "a path's own output comes from its local end")
    let reverse = try XCTUnwrap(
      TcpPath(local: [10, 0, 0, 1], remote: [10, 0, 0, 2], localPort: 4242, remotePort: 0xa12b, mtu: 1500))
    XCTAssertTrue(reverse.matches(segment))
    XCTAssertTrue(reverse.matches(try XCTUnwrap(encoded.withPacketBytes { parseTcpSegment($0) })))
    XCTAssertEqual(tcpTimestamp(nil, echo: 6), [])
  }

  // MARK: Cost

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds a byte to write segments of `payloadBytes`, best of five.
  private func cost(payloadBytes: Int, iterations: Int) -> Double {
    let data = [UInt8](repeating: 0x5a, count: payloadBytes)
    var buffer = [UInt8](repeating: 0, count: payloadBytes + 128)
    var options = [UInt8](repeating: 0, count: 12)
    options.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      _ = writeTcpTimestamp(1, echo: 2, to: &writer)
    }
    var best = UInt64.max
    for _ in 0..<5 {
      let start = Self.nanoseconds()
      var written = 0
      buffer.withUnsafeMutableBytes { raw in
        options.withPacketBytes { options in
          data.withPacketBytes { data in
            for sequence in 0..<iterations {
              var writer = PacketWriter(raw)
              if v6.writeSegment(
                sequence: UInt32(sequence), acknowledgment: 1, flags: 0x18, window: 4096,
                options: options, data: data, to: &writer)
              {
                written += 1
              }
            }
          }
        }
      }
      XCTAssertEqual(written, iterations)
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(iterations * (payloadBytes + 72))
  }

  /// A segment costs its bytes: the payload is copied once and summed once,
  /// so the cost a byte does not rise with the segment's size.
  func testWritingCostsTheSegmentsBytes() {
    let small = cost(payloadBytes: 1_440, iterations: 2_000)
    let large = cost(payloadBytes: 46_080, iterations: 60)
    print("tcp segment write: \(small) ns/byte at 1440, \(large) ns/byte at 46080")
    XCTAssertLessThan(large, small * 3, "cost a byte grew with the segment: \(small) to \(large)")
  }
}
