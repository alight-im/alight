import TarwinIPC
import TarwinNetWire
import VirtioGuest
import VirtioNetService
import XCTest

final class NetServiceTests: XCTestCase {
  private func finishIPv4TransportSeed(_ frame: inout [UInt8], network: Int = 14) {
    let header = Int(frame[network] & 15) * 4
    let total = frame.count - network
    frame[network + 2] = UInt8(total >> 8)
    frame[network + 3] = UInt8(truncatingIfNeeded: total)
    frame[network + 10] = 0
    frame[network + 11] = 0
    var sum: UInt64 = 0
    for position in stride(from: network, to: network + header, by: 2) {
      sum += UInt64(UInt16(frame[position]) << 8 | UInt16(frame[position + 1]))
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let checksum = 0xffff - UInt16(truncatingIfNeeded: sum)
    frame[network + 10] = UInt8(checksum >> 8)
    frame[network + 11] = UInt8(truncatingIfNeeded: checksum)
    writeTransportSeed(&frame, network: network, transport: network + header)
  }

  private func finishIPv6TransportSeed(
    _ frame: inout [UInt8], network: Int = 14, transport: Int, transportProtocol: UInt8
  ) {
    let payload = frame.count - network - 40
    frame[network + 4] = UInt8(payload >> 8)
    frame[network + 5] = UInt8(truncatingIfNeeded: payload)
    writeTransportSeed(
      &frame, network: network, transport: transport, transportProtocol: transportProtocol)
  }

  private func writeTransportSeed(
    _ frame: inout [UInt8], network: Int, transport: Int, transportProtocol: UInt8? = nil
  ) {
    let proto = transportProtocol ?? frame[network + 9]
    let upperBytes = frame.count - transport
    if proto == 17 {
      frame[transport + 4] = UInt8(upperBytes >> 8)
      frame[transport + 5] = UInt8(truncatingIfNeeded: upperBytes)
    }
    var sum = UInt64(upperBytes) + UInt64(proto)
    if frame[network] >> 4 == 4 {
      for position in stride(from: network + 12, to: network + 20, by: 2) {
        sum += UInt64(UInt16(frame[position]) << 8 | UInt16(frame[position + 1]))
      }
    } else {
      for position in stride(from: network + 8, to: network + 40, by: 2) {
        sum += UInt64(UInt16(frame[position]) << 8 | UInt16(frame[position + 1]))
      }
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let seed = UInt16(truncatingIfNeeded: sum)
    let checksumOffset = proto == 6 ? 16 : 6
    frame[transport + checksumOffset] = UInt8(seed >> 8)
    frame[transport + checksumOffset + 1] = UInt8(truncatingIfNeeded: seed)
  }

  func testDirectionBoundGrantAndUsedLength() {
    let r = NetFrame(direction: .receive, queue: 2, id: 5, epoch: 3, iova: 0x2000, bytes: 1514)!
      .record()
    func pending(
      _ queue: UInt32 = 2, _ epoch: UInt64 = 3, _ dir: NetDirection = .receive,
      _ h: UInt64 = 0x1000, _ max: UInt32 = 1514
    ) -> PendingNetFrame? {
      prepareNetFrame(
        r, epoch: epoch, queue: queue, direction: dir, maximum: max, header: h,
        grant: { $0 == 0x2000 && $1 == 1514 && $2 })
    }
    XCTAssertNil(pending(1))
    XCTAssertNil(pending(2, 4))
    XCTAssertNil(pending(2, 3, .transmit))
    XCTAssertNil(pending(2, 3, .receive, 0x1ff8))
    XCTAssertNil(pending(2, 3, .receive, 0x2010))
    XCTAssertNil(pending(2, 3, .receive, 0x1000, 1515))
    XCTAssertNil(
      prepareNetFrame(
        r, epoch: 3, queue: 2, direction: .receive, maximum: 1514, header: 0x1000,
        grant: { _, _, _ in false }))
    let p = pending()!
    XCTAssertNil(p.complete(cookie: 6, written: 100, flags: 0, gso: 0))
    XCTAssertNil(p.complete(cookie: 5, written: 26, flags: 1, gso: 0))
    XCTAssertNil(p.complete(cookie: 5, written: 25, flags: 0, gso: 0))
    XCTAssertNil(p.complete(cookie: 5, written: 1527, flags: 0, gso: 0))
    let done = p.complete(cookie: 5, written: 1526, flags: 0, gso: 0)!
    XCTAssertEqual(NetFrameDone(record: done.record())?.bytes, 1514)
    XCTAssertEqual(done.offloads, 0)
    let checksummed = prepareNetFrame(
      r, epoch: 3, queue: 2, direction: .receive, maximum: 1514, header: 0x1000,
      receiveChecksum: true, grant: { $0 == 0x2000 && $1 == 1514 && $2 })!
    let reported = checksummed.complete(cookie: 5, written: 1526, flags: 2, gso: 0)!
    XCTAssertEqual(reported.bytes, 1514)
    XCTAssertEqual(reported.offloads, 1)
    XCTAssertEqual(reported.segmentSize, 0)
    XCTAssertNil(checksummed.complete(cookie: 5, written: 1526, flags: 2, gso: 1))
  }

  func testGuestTsoCompletionUsesExactHeaderAndCapabilityBoundary() {
    let record = NetFrame(
      direction: .receive, queue: 0, id: 19, epoch: 4, iova: 0x20_000, bytes: 65_550)!
      .record()
    let capabilities = NetReceiveSegmentationCapabilities(tcp4: true, tcp6: true, ecn: true)
    func prepare(
      segmentation: NetReceiveSegmentationCapabilities = capabilities, checksum: Bool = true
    ) -> PendingNetFrame? {
      prepareNetFrame(
        record, epoch: 4, queue: 0, direction: .receive, maximum: 65_550, header: 0x10_000,
        receiveChecksum: checksum, receiveSegmentation: segmentation,
        grant: { $0 == 0x20_000 && $1 == 65_550 && $2 })
    }
    let pending = prepare()!
    let done = pending.complete(
      cookie: 19, written: 3_012,
      receiveHeader: NetReceiveHeader(
        flags: 1, gsoType: 1, headerBytes: 54, segmentBytes: 1_400, bufferCount: 1))!
    XCTAssertEqual(done.bytes, 3_000)
    XCTAssertEqual(done.offloads, 1 | 2 | 8)
    XCTAssertEqual(done.segmentSize, 1_400)

    // The same device report is not translated when the capability or its
    // checksum prerequisite was never negotiated, nor when mergeable-buffer
    // evidence appears in this single-buffer negotiation.
    XCTAssertNil(
      prepare(checksum: false)?.complete(
        cookie: 19, written: 3_012,
        receiveHeader: NetReceiveHeader(flags: 1, gsoType: 1, segmentBytes: 1_400)))
    XCTAssertNil(
      prepare(segmentation: NetReceiveSegmentationCapabilities())?.complete(
        cookie: 19, written: 3_012,
        receiveHeader: NetReceiveHeader(flags: 1, gsoType: 1, segmentBytes: 1_400)))
    XCTAssertNil(
      pending.complete(
        cookie: 19, written: 3_012,
        receiveHeader: NetReceiveHeader(
          flags: 1, gsoType: 1, segmentBytes: 1_400, bufferCount: 2)))
  }

  func testTransmitChecksumRequestBecomesExactVirtioHeaderPlacement() {
    var frame = [UInt8](repeating: 0, count: 54)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 6
    frame[46] = 0x50
    finishIPv4TransportSeed(&frame)
    let f = NetFrame(
      direction: .transmit, queue: 1, id: 7, epoch: 2, iova: 0x2000, bytes: 54,
      offloads: 1)!.record()
    func prepare(checksum: Bool = true, bytes: [UInt8]? = nil) -> PendingNetFrame? {
      prepareNetFrame(
        f, epoch: 2, queue: 1, direction: .transmit, maximum: 1514, header: 0x1000,
        transmitChecksum: checksum,
        read: { address, count in
          let source = bytes ?? frame
          guard address == 0x2000, count <= source.count else { return nil }
          return Array(source.prefix(Int(count)))
        }, grant: { $0 == 0x2000 && $1 == 54 && !$2 })
    }
    XCTAssertNil(prepare(checksum: false))
    let pending = prepare()!
    XCTAssertEqual(pending.packet.checksumStart, 34)
    XCTAssertEqual(pending.packet.checksumOffset, 16)
    var fragmented = frame
    fragmented[20] = 0x20
    XCTAssertNil(prepare(bytes: fragmented))
    let segmented = NetFrame(
      direction: .transmit, queue: 1, id: 7, epoch: 2, iova: 0x2000, bytes: 54,
      offloads: 5, segmentSize: 1200)!.record()
    XCTAssertNil(
      prepareNetFrame(
        segmented, epoch: 2, queue: 1, direction: .transmit, maximum: 1514, header: 0x1000,
        transmitChecksum: true,
        read: { _, _ in frame }, grant: { _, _, _ in true }))
  }

  func testTransmitTcpSegmentationBecomesExactVirtioGsoMetadata() {
    var frame = [UInt8](repeating: 0, count: 2994)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 6
    frame[46] = 0x50
    finishIPv4TransportSeed(&frame)

    func prepare(
      _ bytes: [UInt8], segmentSize: UInt32 = 1200,
      capabilities: NetSegmentationCapabilities = NetSegmentationCapabilities(tcp4: true)
    ) -> PendingNetFrame? {
      guard let net = NetFrame(
        direction: .transmit, queue: 1, id: 11, epoch: 2, iova: 0x2000,
        bytes: UInt32(bytes.count), offloads: 3, segmentSize: segmentSize)
      else { return nil }
      return prepareNetFrame(
        net.record(), epoch: 2, queue: 1, direction: .transmit, maximum: 1514,
        header: 0x1000, transmitChecksum: true, transmitSegmentation: capabilities,
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= bytes.count, Int(count) <= bytes.count - offset else { return nil }
          return Array(bytes[offset..<(offset + Int(count))])
        }, grant: { $0 == 0x2000 && $1 == UInt32(bytes.count) && !$2 })
    }

    let pending = prepare(frame)!
    XCTAssertEqual(pending.packet.checksumStart, 34)
    XCTAssertEqual(pending.packet.checksumOffset, 16)
    XCTAssertEqual(
      pending.packet.segmentation,
      NetSegmentation(gsoType: 1, headerBytes: 54, segmentBytes: 1200))

    // Segmentation is exact, not merely requested: without the matching host
    // capability, or when the MSS does not divide the superframe into smaller
    // TCP payloads, no oversized packet may reach the device.
    XCTAssertNil(prepare(frame, capabilities: NetSegmentationCapabilities()))
    XCTAssertNil(prepare(frame, segmentSize: 2940))

    var udp = frame
    udp[23] = 17
    finishIPv4TransportSeed(&udp)
    XCTAssertNil(prepare(udp))

    var ecn = frame
    ecn[47] = 0x80  // TCP CWR
    XCTAssertNil(prepare(ecn, capabilities: NetSegmentationCapabilities(tcp4: true)))
    let ecnPending = prepare(
      ecn, capabilities: NetSegmentationCapabilities(tcp4: true, ecn: true))!
    XCTAssertEqual(ecnPending.packet.segmentation?.gsoType, 0x81)

    var v6 = [UInt8](repeating: 0, count: 3014)
    v6[12] = 0x86
    v6[13] = 0xdd
    v6[14] = 0x60
    v6[20] = 6
    v6[66] = 0x50
    finishIPv6TransportSeed(&v6, transport: 54, transportProtocol: 6)
    XCTAssertNil(prepare(v6, capabilities: NetSegmentationCapabilities(tcp4: true)))
    let v6Pending = prepare(v6, capabilities: NetSegmentationCapabilities(tcp6: true))!
    XCTAssertEqual(
      v6Pending.packet.segmentation,
      NetSegmentation(gsoType: 4, headerBytes: 74, segmentBytes: 1200))
  }

  func testTransmitUdpSegmentationBecomesVirtioUsoForEitherIpFamily() {
    var frame = [UInt8](repeating: 0, count: 2_994)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 17
    finishIPv4TransportSeed(&frame)

    func prepare(
      _ bytes: [UInt8], segmentSize: UInt32 = 1_200, offloads: UInt32 = 1 | 4,
      capabilities: NetSegmentationCapabilities = NetSegmentationCapabilities(udp: true)
    ) -> PendingNetFrame? {
      guard let net = NetFrame(
        direction: .transmit, queue: 1, id: 13, epoch: 2, iova: 0x2000,
        bytes: UInt32(bytes.count), offloads: offloads, segmentSize: segmentSize)
      else { return nil }
      return prepareNetFrame(
        net.record(), epoch: 2, queue: 1, direction: .transmit, maximum: 1_514,
        header: 0x1000, transmitChecksum: true, transmitSegmentation: capabilities,
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= bytes.count, Int(count) <= bytes.count - offset else { return nil }
          return Array(bytes[offset..<(offset + Int(count))])
        }, grant: { $0 == 0x2000 && $1 == UInt32(bytes.count) && !$2 })
    }

    let pending = prepare(frame)!
    XCTAssertEqual(pending.packet.checksumStart, 34)
    XCTAssertEqual(pending.packet.checksumOffset, 6)
    XCTAssertEqual(
      pending.packet.segmentation,
      NetSegmentation(gsoType: 5, headerBytes: 42, segmentBytes: 1_200))

    var v6 = [UInt8](repeating: 0, count: 3_014)
    v6[12] = 0x86
    v6[13] = 0xdd
    v6[14] = 0x60
    v6[20] = 17
    finishIPv6TransportSeed(&v6, transport: 54, transportProtocol: 17)
    let v6Pending = prepare(v6)!
    XCTAssertEqual(
      v6Pending.packet.segmentation,
      NetSegmentation(gsoType: 5, headerBytes: 62, segmentBytes: 1_200))

    // HOST_USO, the UDP wire bit and the MSS boundary are exact. A TCP bit on
    // UDP bytes, a UDP bit on TCP bytes, both segmentation bits at once, and
    // an MSS that cannot make a smaller datagram all refuse publication.
    XCTAssertNil(prepare(frame, capabilities: NetSegmentationCapabilities()))
    XCTAssertNil(prepare(frame, offloads: 1 | 2))
    XCTAssertNil(prepare(frame, offloads: 1 | 2 | 4))
    XCTAssertNil(prepare(frame, segmentSize: 2_952))
    var tcp = frame
    tcp[23] = 6
    tcp[46] = 0x50
    finishIPv4TransportSeed(&tcp)
    XCTAssertNil(prepare(tcp))
  }

  func testTransmitChecksumOffloadRejectsInvalidSeedsAndIpEvidence() {
    var frame = [UInt8](repeating: 0, count: 54)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 6
    frame[46] = 0x50
    finishIPv4TransportSeed(&frame)

    func prepare(_ bytes: [UInt8]) -> PendingNetFrame? {
      let record = NetFrame(
        direction: .transmit, queue: 1, id: 8, epoch: 2, iova: 0x2000,
        bytes: UInt32(bytes.count), offloads: 1)!.record()
      return prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: 1514, header: 0x1000,
        transmitChecksum: true,
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= bytes.count, Int(count) <= bytes.count - offset else { return nil }
          return Array(bytes[offset..<(offset + Int(count))])
        },
        grant: { $0 == 0x2000 && $1 == UInt32(bytes.count) && !$2 })
    }

    XCTAssertNotNil(prepare(frame))

    var badSeed = frame
    badSeed[50] ^= 1
    XCTAssertNil(prepare(badSeed))

    var badIPv4Checksum = frame
    badIPv4Checksum[24] ^= 1
    XCTAssertNil(prepare(badIPv4Checksum))

    var padded = frame
    padded.append(0)
    XCTAssertNil(prepare(padded))

    var udp = [UInt8](repeating: 0, count: 42)
    udp[12] = 8
    udp[14] = 0x45
    udp[23] = 17
    finishIPv4TransportSeed(&udp)
    XCTAssertNotNil(prepare(udp))
    udp[38] ^= 1
    XCTAssertNil(prepare(udp))
  }

  func testWireRejectsMalformedReservedOrWrappedRecord() {
    XCTAssertNil(
      NetFrame(direction: .transmit, queue: 1, id: 2, epoch: 1, iova: .max - 11, bytes: 14))
    let f = NetFrame(
      direction: .transmit, queue: 1, id: .max, epoch: .max, iova: .max - 13, bytes: 14)!
    var r = f.record()
    XCTAssertEqual(NetFrame(record: r), f)
    r.words[0] |= 1 << 16
    XCTAssertNil(NetFrame(record: r))
    r = f.record()
    r.words[9] = 32
    XCTAssertNil(NetFrame(record: r))
    var c = NetFrameDone(direction: .receive, queue: 1, id: 2, epoch: 1, bytes: 14)!.record()
    c.words[7] = 42
    XCTAssertNil(NetFrameDone(record: c))
  }

  func testScatterGatherTransmitUsesExactVectorListAndChecksumAcrossFragments() {
    struct Seen: Equatable {
      let address: UInt64
      let bytes: UInt32
      let deviceWrites: Bool
    }
    var frame = [UInt8](repeating: 0, count: 54)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 6
    frame[46] = 0x50
    finishIPv4TransportSeed(&frame)
    let spans: [(base: UInt64, bytes: [UInt8])] = [
      (0x3000, Array(frame[0..<20])),
      (0x4000, Array(frame[20..<39])),
      (0x5000, Array(frame[39..<54])),
    ]
    let vectors: [UInt64: NetDmaVector] = [
      0x6000: NetDmaVector(address: 0x3000, bytes: 20),
      0x6010: NetDmaVector(address: 0x4000, bytes: 19),
      0x6020: NetDmaVector(address: 0x5000, bytes: 15),
    ]
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 9, epoch: 2, iova: 0, bytes: 54,
      offloads: 1, scatterList: 0x6000, scatterVectors: 3)!.record()
    var grants: [Seen] = []
    let pending = prepareNetFrame(
      record, epoch: 2, queue: 1, direction: .transmit, maximum: 1514, header: 0x1000,
      transmitChecksum: true,
      read: { address, count in
        for span in spans {
          guard address >= span.base else { continue }
          let offset = address - span.base
          guard offset <= UInt64(span.bytes.count),
            UInt64(count) <= UInt64(span.bytes.count) - offset
          else { continue }
          return Array(span.bytes[Int(offset)..<(Int(offset) + Int(count))])
        }
        return nil
      },
      readVector: { vectors[$0] },
      grant: { address, bytes, deviceWrites in
        grants.append(Seen(address: address, bytes: bytes, deviceWrites: deviceWrites))
        return true
      })!

    XCTAssertEqual(pending.packet.frame, 0)
    XCTAssertEqual(
      pending.packet.payloadSegments,
      [
        Segment(iova: 0x3000, length: 20, deviceWrites: false),
        Segment(iova: 0x4000, length: 19, deviceWrites: false),
        Segment(iova: 0x5000, length: 15, deviceWrites: false),
      ])
    XCTAssertEqual(pending.packet.checksumStart, 34)
    XCTAssertEqual(pending.packet.checksumOffset, 16)
    XCTAssertEqual(
      grants,
      [
        Seen(address: 0x6000, bytes: 48, deviceWrites: false),
        Seen(address: 0x3000, bytes: 20, deviceWrites: false),
        Seen(address: 0x4000, bytes: 19, deviceWrites: false),
        Seen(address: 0x5000, bytes: 15, deviceWrites: false),
      ])
  }

  func testScatterGatherMalformedEvidenceNeverBecomesContiguousDma() {
    let goodVectors: [UInt64: NetDmaVector] = [
      0x6000: NetDmaVector(address: 0x3000, bytes: 20),
      0x6010: NetDmaVector(address: 0x4000, bytes: 19),
      0x6020: NetDmaVector(address: 0x5000, bytes: 15),
    ]
    func record(
      direction: NetDirection = .transmit, iova: UInt64 = 0, scatterList: UInt64 = 0x6000
    ) -> RingRecord {
      NetFrame(
        direction: direction, queue: 1, id: 9, epoch: 2, iova: iova, bytes: 54,
        scatterList: scatterList, scatterVectors: 3)!.record()
    }
    func prepare(
      _ wire: RingRecord, direction: NetDirection = .transmit, header: UInt64 = 0x1000,
      vectors: [UInt64: NetDmaVector]? = nil, grantList: Bool = true, grantData: Bool = true
    ) -> PendingNetFrame? {
      prepareNetFrame(
        wire, epoch: 2, queue: 1, direction: direction, maximum: 1514, header: header,
        readVector: { (vectors ?? goodVectors)[$0] },
        grant: { address, bytes, _ in
          if address == 0x6000 { return grantList && bytes == 48 }
          return grantData
        })
    }

    // The scatter encoding has no contiguous fallback address.
    XCTAssertNil(prepare(record(iova: 0x2000)))
    // A receive posting cannot use transmit scatter/gather.
    XCTAssertNil(prepare(record(direction: .receive), direction: .receive))
    // Every list entry is read at its exact little-endian record address.
    XCTAssertNil(prepare(record(), vectors: [:]))
    // The list itself must be a live pin.
    XCTAssertNil(prepare(record(), grantList: false))
    // Payload vectors are direction-checked device-readable pins.
    XCTAssertNil(prepare(record(), grantData: false))
    // A driver-owned header can never overlap vector-list bytes it later writes.
    XCTAssertNil(prepare(record(), header: 0x6004))

    var short = goodVectors
    short[0x6020] = NetDmaVector(address: 0x5000, bytes: 14)
    XCTAssertNil(prepare(record(), vectors: short))
    var zero = goodVectors
    zero[0x6010] = NetDmaVector(address: 0x4000, bytes: 0)
    XCTAssertNil(prepare(record(), vectors: zero))
    var overlappingHeader = goodVectors
    overlappingHeader[0x6000] = NetDmaVector(address: 0x1008, bytes: 20)
    XCTAssertNil(prepare(record(), vectors: overlappingHeader))
    var wrapped = goodVectors
    wrapped[0x6000] = NetDmaVector(address: UInt64.max - 3, bytes: 20)
    XCTAssertNil(prepare(record(), vectors: wrapped))
  }

  private func longExtensionUdpFrame() -> [UInt8] {
    var frame = [UInt8](repeating: 0, count: 202)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60
    frame[20] = 0  // hop-by-hop options
    frame[54] = 60  // destination options after hop-by-hop
    frame[55] = 0  // hop-by-hop: eight bytes
    frame[62] = 17  // UDP after destination options
    frame[63] = 14  // destination options: 120 bytes
    finishIPv6TransportSeed(&frame, transport: 182, transportProtocol: 17)
    return frame
  }

  func testTransmitChecksumWalksLongIpv6ExtensionsWithoutAWholeFrameCopy() {
    let frame = longExtensionUdpFrame()
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 11, epoch: 2, iova: 0x2000,
      bytes: UInt32(frame.count), offloads: 1)!.record()
    var reads: [(address: UInt64, bytes: UInt32)] = []
    let pending = prepareNetFrame(
      record, epoch: 2, queue: 1, direction: .transmit, maximum: 9_000, header: 0x1000,
      transmitChecksum: true,
      read: { address, count in
        reads.append((address, count))
        guard address >= 0x2000 else { return nil }
        let offset = Int(address - 0x2000)
        guard offset <= frame.count, Int(count) <= frame.count - offset else { return nil }
        return Array(frame[offset..<(offset + Int(count))])
      },
      grant: { $0 == 0x2000 && $1 == UInt32(frame.count) && !$2 })!

    XCTAssertEqual(pending.packet.checksumStart, 182)
    XCTAssertEqual(pending.packet.checksumOffset, 6)
    // The parse is streamed in header chunks. It must never begin by asking
    // for the complete frame as one contiguous copy.
    XCTAssertFalse(reads.isEmpty)
    XCTAssertTrue(reads.allSatisfy { $0.bytes <= 64 })
    XCTAssertLessThan(reads.reduce(0) { $0 + Int($1.bytes) }, frame.count)
  }

  func testScatterTransmitChecksumWalksExtensionsAcrossVectorBoundaries() {
    let frame = longExtensionUdpFrame()
    let lengths = [31, 47, 23, 101]
    var spans: [(base: UInt64, bytes: [UInt8])] = []
    var vectors: [UInt64: NetDmaVector] = [:]
    var position = 0
    for (index, length) in lengths.enumerated() {
      let base = UInt64(0x3000 + index * 0x1000)
      spans.append((base, Array(frame[position..<(position + length)])))
      vectors[UInt64(0x6000 + index * 16)] = NetDmaVector(
        address: base, bytes: UInt32(length))
      position += length
    }
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 12, epoch: 2, iova: 0,
      bytes: UInt32(frame.count), offloads: 1, scatterList: 0x6000,
      scatterVectors: UInt32(lengths.count))!.record()
    let pending = prepareNetFrame(
      record, epoch: 2, queue: 1, direction: .transmit, maximum: 9_000, header: 0x1000,
      transmitChecksum: true,
      read: { address, count in
        for span in spans {
          guard address >= span.base else { continue }
          let offset = address - span.base
          guard offset <= UInt64(span.bytes.count),
            UInt64(count) <= UInt64(span.bytes.count) - offset
          else { continue }
          return Array(span.bytes[Int(offset)..<(Int(offset) + Int(count))])
        }
        return nil
      },
      readVector: { vectors[$0] },
      grant: { _, _, deviceWrites in !deviceWrites })!

    XCTAssertEqual(pending.packet.checksumStart, 182)
    XCTAssertEqual(pending.packet.checksumOffset, 6)
    XCTAssertEqual(pending.packet.payloadSegments?.count, lengths.count)
  }

  func testScatterChecksumRequiresReadableBytesAcrossEveryCoveredFragment() {
    var frame = [UInt8](repeating: 0, count: 54)
    frame[12] = 8
    frame[14] = 0x45
    frame[23] = 6
    frame[46] = 0x50
    finishIPv4TransportSeed(&frame)
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 9, epoch: 2, iova: 0, bytes: 54,
      offloads: 1, scatterList: 0x6000, scatterVectors: 3)!.record()
    let vectors: [UInt64: NetDmaVector] = [
      0x6000: NetDmaVector(address: 0x3000, bytes: 20),
      0x6010: NetDmaVector(address: 0x4000, bytes: 19),
      0x6020: NetDmaVector(address: 0x5000, bytes: 15),
    ]
    func prepare(read: @escaping (UInt64, UInt32) -> [UInt8]?) -> PendingNetFrame? {
      prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: 1514, header: 0x1000,
        transmitChecksum: true, read: read, readVector: { vectors[$0] },
        grant: { _, _, _ in true })
    }
    XCTAssertNil(prepare(read: { _, _ in nil }))
    // Bytes from a fragment other than the first are really consumed: without
    // the middle fragment the TCP checksum placement cannot be derived.
    XCTAssertNil(
      prepare(read: { address, count in
        guard address == 0x3000, count <= 20 else { return nil }
        return Array(frame[0..<Int(count)])
      }))
  }

  /// Checksum-header parsing is a fixed small number of chunk reads for an
  /// ordinary maximum-size frame: payload length does not make the driver
  /// copy or scan the packet merely to fill the virtio header.
  func testChecksumStreamingBenchmarkAtMaximumFrameScale() {
    let byteCount = 65_553
    var frame = [UInt8](repeating: 0, count: byteCount)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60
    frame[20] = 6
    frame[66] = 0x50
    finishIPv6TransportSeed(&frame, transport: 54, transportProtocol: 6)
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 13, epoch: 2, iova: 0x2000,
      bytes: UInt32(byteCount), offloads: 1)!.record()
    let iterations = 512
    var observed = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard let pending = prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: UInt32(byteCount),
        header: 0x1000, transmitChecksum: true,
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= frame.count, Int(count) <= frame.count - offset else { return nil }
          return Array(frame[offset..<(offset + Int(count))])
        },
        grant: { $0 == 0x2000 && $1 == UInt32(byteCount) && !$2 })
      else {
        XCTFail("valid maximum-frame checksum request rejected")
        return
      }
      observed += Int(pending.packet.checksumStart ?? 0)
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "virtio-net checksum streaming benchmark: \(elapsed) ns for \(iterations) maximum-frame parses")
    XCTAssertEqual(observed, 54 * iterations)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  /// TCP segmentation validation has the same fixed-header cost shape at the
  /// wire maximum: the driver proves the superframe and fills GSO metadata
  /// without copying or scanning payload.
  func testTcpSegmentationStreamingBenchmarkAtMaximumFrameScale() {
    let byteCount = 65_553
    var frame = [UInt8](repeating: 0, count: byteCount)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60
    frame[20] = 6
    frame[66] = 0x50
    finishIPv6TransportSeed(&frame, transport: 54, transportProtocol: 6)
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 14, epoch: 2, iova: 0x2000,
      bytes: UInt32(byteCount), offloads: 3, segmentSize: 1448)!.record()
    let iterations = 512
    var observed = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard let pending = prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: 1514,
        header: 0x1000, transmitChecksum: true,
        transmitSegmentation: NetSegmentationCapabilities(tcp6: true),
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= frame.count, Int(count) <= frame.count - offset else { return nil }
          return Array(frame[offset..<(offset + Int(count))])
        },
        grant: { $0 == 0x2000 && $1 == UInt32(byteCount) && !$2 })
      else {
        XCTFail("valid maximum-frame TCP segmentation request rejected")
        return
      }
      observed += Int(pending.packet.segmentation?.headerBytes ?? 0)
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "virtio-net TCP segmentation streaming benchmark: \(elapsed) ns for \(iterations) maximum-frame validations")
    XCTAssertEqual(observed, 74 * iterations)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  /// UDP segmentation validation has the same fixed-header cost shape as TCP:
  /// the driver proves the superframe and fills USO metadata without copying
  /// or scanning payload.
  func testUdpSegmentationStreamingBenchmarkAtMaximumFrameScale() {
    let byteCount = 65_553
    var frame = [UInt8](repeating: 0, count: byteCount)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60
    frame[20] = 17
    finishIPv6TransportSeed(&frame, transport: 54, transportProtocol: 17)
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 15, epoch: 2, iova: 0x2000,
      bytes: UInt32(byteCount), offloads: 5, segmentSize: 1448)!.record()
    let iterations = 512
    var observed = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard let pending = prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: 1514,
        header: 0x1000, transmitChecksum: true,
        transmitSegmentation: NetSegmentationCapabilities(udp: true),
        read: { address, count in
          guard address >= 0x2000 else { return nil }
          let offset = Int(address - 0x2000)
          guard offset <= frame.count, Int(count) <= frame.count - offset else { return nil }
          return Array(frame[offset..<(offset + Int(count))])
        },
        grant: { $0 == 0x2000 && $1 == UInt32(byteCount) && !$2 })
      else {
        XCTFail("valid maximum-frame UDP segmentation request rejected")
        return
      }
      observed += Int(pending.packet.segmentation?.headerBytes ?? 0)
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "virtio-net UDP segmentation streaming benchmark: \(elapsed) ns for \(iterations) maximum-frame validations")
    XCTAssertEqual(observed, 62 * iterations)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  /// Request-cost regression shape: validating a maximum-size scatter frame
  /// is linear in that frame's vector count and independent of driver history.
  /// The debug bound is deliberately generous for shared machines.
  func testScatterValidationBenchmarkAtVectorScale() {
    let vectorCount = 512
    let frameBytes: UInt32 = 65_553
    let vectors = Dictionary(
      uniqueKeysWithValues: (0..<vectorCount).map { index in
        let bytes: UInt32 = index == vectorCount - 1 ? 145 : 128
        return (
          UInt64(0x6000 + index * 16),
          NetDmaVector(address: UInt64(0x10_0000 + index * 256), bytes: bytes)
        )
      })
    let record = NetFrame(
      direction: .transmit, queue: 1, id: 9, epoch: 2, iova: 0, bytes: frameBytes,
      scatterList: 0x6000, scatterVectors: UInt32(vectorCount))!.record()
    let iterations = 256
    var observed = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard let pending = prepareNetFrame(
        record, epoch: 2, queue: 1, direction: .transmit, maximum: frameBytes, header: 0x1000,
        readVector: { vectors[$0] }, grant: { _, _, _ in true })
      else {
        XCTFail("valid maximum scatter frame rejected")
        return
      }
      observed += pending.packet.payloadSegments?.count ?? 0
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "virtio-net scatter validation benchmark: \(elapsed) ns for \(iterations) maximum-frame validations")
    XCTAssertEqual(observed, vectorCount * iterations)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }
}
