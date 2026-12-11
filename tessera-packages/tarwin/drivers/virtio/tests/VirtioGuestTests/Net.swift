import XCTest

@testable import VirtioGuest

final class NetTests: XCTestCase {
  /// Fill the IP length fields of a test datagram and give IPv4 a correct
  /// header checksum. The production validator is therefore exercised against
  /// well-formed wire evidence rather than passing because every length byte
  /// happens to be zero.
  private func finishIPv4Datagram(_ frame: inout [UInt8], network: Int = 14) {
    let headerBytes = Int(frame[network] & 15) * 4
    let totalBytes = frame.count - network
    frame[network + 2] = UInt8(totalBytes >> 8)
    frame[network + 3] = UInt8(truncatingIfNeeded: totalBytes)
    frame[network + 10] = 0
    frame[network + 11] = 0
    var sum: UInt64 = 0
    for position in stride(from: network, to: network + headerBytes, by: 2) {
      sum += UInt64(UInt16(frame[position]) << 8 | UInt16(frame[position + 1]))
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let checksum = 0xffff - UInt16(truncatingIfNeeded: sum)
    frame[network + 10] = UInt8(checksum >> 8)
    frame[network + 11] = UInt8(truncatingIfNeeded: checksum)
  }

  private func finishIPv6Datagram(_ frame: inout [UInt8], network: Int = 14) {
    let payloadBytes = frame.count - network - 40
    frame[network + 4] = UInt8(payloadBytes >> 8)
    frame[network + 5] = UInt8(truncatingIfNeeded: payloadBytes)
  }

  private func finishUDPLength(_ frame: inout [UInt8], transport: Int) {
    let transportBytes = frame.count - transport
    frame[transport + 4] = UInt8(transportBytes >> 8)
    frame[transport + 5] = UInt8(truncatingIfNeeded: transportBytes)
  }

  func testVirtioNetBuffersAreBoundedDirectionSpecificAndChecksumReported() {
    var q = SplitQueue()
    XCTAssertTrue(q.initialize(16))
    var flags: UInt16 = 0
    var writtenHeader: [UInt8] = []
    let p = NetPacket(header: 0x1000, frame: 0x2000, bytes: 1518)
    let write: (UInt64, [UInt8]) -> Void = { h, bytes in writtenHeader = bytes }
    let desc: (Int, UInt64, UInt32, UInt16, UInt16) -> Void = { i, a, n, f, l in
      flags = (flags << 4) | f
    }
    XCTAssertTrue(submitFrame(&q, 2, p, true, 1518, write, desc, { i, h in }, { idx in }))
    XCTAssertTrue(writtenHeader == [UInt8](repeating: 0, count: 12) && flags == 0x32)
    XCTAssertTrue(frameResult(true, 1518, 26, 0, 0) == FrameResult.received(14, offloads: 0, segmentSize: 0))
    XCTAssertTrue(
      frameResult(true, 1518, 26, 0, 0, bufferCount: 0)
        == FrameResult.received(14, offloads: 0, segmentSize: 0))
    XCTAssertTrue(frameResult(true, 1518, 26, 0, 0, bufferCount: 2) == FrameResult.invalid)
    XCTAssertTrue(frameResult(true, 1518, 1531, 0, 0) == FrameResult.invalid)
    XCTAssertTrue(frameResult(true, 1518, 26, 1, 0) == FrameResult.invalid)
    XCTAssertTrue(
      frameResult(true, 1518, 26, 1, 0, checksumOffload: true)
        == FrameResult.received(14, offloads: 1, segmentSize: 0))
    XCTAssertTrue(
      frameResult(true, 1518, 26, 2, 0, checksumOffload: true)
        == FrameResult.received(14, offloads: 1, segmentSize: 0))
    XCTAssertTrue(
      frameResult(true, 1518, 26, 3, 0, checksumOffload: true)
        == FrameResult.received(14, offloads: 1, segmentSize: 0))
    XCTAssertTrue(
      frameResult(true, 1518, 26, 8, 0, checksumOffload: true)
        == FrameResult.received(14, offloads: 0, segmentSize: 0))
    // RSC_INFO belongs to RSC_EXT, which this driver never negotiates;
    // undefined higher flag bits remain ignored as virtio requires.
    XCTAssertTrue(frameResult(true, 1518, 26, 4, 0, checksumOffload: true) == FrameResult.invalid)
    XCTAssertTrue(frameResult(true, 1518, 26, 2, 1, checksumOffload: true) == FrameResult.invalid)
    XCTAssertTrue(frameResult(true, 1518, 26, 2, 0) == FrameResult.invalid)
    XCTAssertTrue(frameResult(false, 1518, 0, 0, 0) == FrameResult.sent)
    flags = 0
    XCTAssertTrue(submitFrame(&q, 3, p, false, 1518, write, desc, { i, h in }, { idx in }))
    XCTAssertTrue(flags == 0x10)
    var checksumPacket = NetPacket(
      header: 0x1000, frame: 0x2000, bytes: 54, checksumStart: 34, checksumOffset: 16)
    XCTAssertTrue(submitFrame(&q, 4, checksumPacket, false, 1518, write, desc, { i, h in }, { idx in }))
    XCTAssertEqual(writtenHeader[0], 1)
    XCTAssertEqual(UInt16(writtenHeader[6]) | UInt16(writtenHeader[7]) << 8, 34)
    XCTAssertEqual(UInt16(writtenHeader[8]) | UInt16(writtenHeader[9]) << 8, 16)
    XCTAssertEqual(UInt16(writtenHeader[10]) | UInt16(writtenHeader[11]) << 8, 0)
    checksumPacket = NetPacket(
      header: 0x1000, frame: 0x2000, bytes: 2994, checksumStart: 34, checksumOffset: 16,
      segmentation: NetSegmentation(gsoType: 0x81, headerBytes: 54, segmentBytes: 1200))
    XCTAssertTrue(submitFrame(&q, 6, checksumPacket, false, 1514, write, desc, { i, h in }, { idx in }))
    XCTAssertEqual(writtenHeader[0], 1)
    XCTAssertEqual(writtenHeader[1], 0x81)
    XCTAssertEqual(UInt16(writtenHeader[2]) | UInt16(writtenHeader[3]) << 8, 54)
    XCTAssertEqual(UInt16(writtenHeader[4]) | UInt16(writtenHeader[5]) << 8, 1200)
    XCTAssertEqual(UInt16(writtenHeader[6]) | UInt16(writtenHeader[7]) << 8, 34)
    XCTAssertEqual(UInt16(writtenHeader[8]) | UInt16(writtenHeader[9]) << 8, 16)
    XCTAssertEqual(UInt16(writtenHeader[10]) | UInt16(writtenHeader[11]) << 8, 0)
    checksumPacket = NetPacket(
      header: 0x1000, frame: 0x2000, bytes: 2994, checksumStart: 34, checksumOffset: 6,
      segmentation: NetSegmentation(gsoType: 5, headerBytes: 42, segmentBytes: 1200))
    XCTAssertTrue(submitFrame(&q, 7, checksumPacket, false, 1514, write, desc, { i, h in }, { idx in }))
    XCTAssertEqual(writtenHeader[1], 5)
    XCTAssertEqual(UInt16(writtenHeader[2]) | UInt16(writtenHeader[3]) << 8, 42)
    checksumPacket = NetPacket(
      header: 0x1000, frame: 0x2000, bytes: 2994, checksumStart: 34, checksumOffset: 6,
      segmentation: NetSegmentation(gsoType: 2, headerBytes: 42, segmentBytes: 1200))
    XCTAssertFalse(submitFrame(&q, 8, checksumPacket, false, 65553, write, desc, { i, h in }, { idx in }))
    checksumPacket = NetPacket(
      header: 0x1000, frame: 0x2000, bytes: 2994,
      segmentation: NetSegmentation(gsoType: 1, headerBytes: 54, segmentBytes: 1200))
    XCTAssertFalse(submitFrame(&q, 9, checksumPacket, false, 65553, write, desc, { i, h in }, { idx in }))
    checksumPacket = NetPacket(header: 0x1000, frame: 0x2000, bytes: 14, checksumStart: 60, checksumOffset: 16)
    XCTAssertFalse(submitFrame(&q, 5, checksumPacket, false, 1518, write, desc, { i, h in }, { idx in }))
  }


  func testGuestTsoCompletionBecomesTarwinCoalescedTcpOnlyUnderExactNegotiation() {
    let both = NetReceiveSegmentationCapabilities(tcp4: true, tcp6: true, ecn: true)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 1, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400),
      .received(3_000, offloads: 1 | 2 | 8, segmentSize: 1_400))
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 4, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400),
      .received(3_000, offloads: 1 | 2 | 8, segmentSize: 1_400))
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 0x81, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400),
      .received(3_000, offloads: 1 | 2 | 8, segmentSize: 1_400))

    // ECN, the other IP family, missing NEEDS_CSUM, a zero MSS, a non-TCP
    // GSO type, a merged-buffer report and a caller that did not negotiate
    // guest checksum are all outside the device contract.
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 0x81, checksumOffload: true,
        receiveSegmentation: NetReceiveSegmentationCapabilities(tcp4: true), segmentBytes: 1_400),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 4, checksumOffload: true,
        receiveSegmentation: NetReceiveSegmentationCapabilities(tcp4: true), segmentBytes: 1_400),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 0, 1, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 1, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 0),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 3, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 1, checksumOffload: true,
        receiveSegmentation: both, segmentBytes: 1_400, bufferCount: 2),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 3_012, 1, 1, checksumOffload: false,
        receiveSegmentation: both, segmentBytes: 1_400),
      .invalid)
  }

  func testReceiveHeaderParsesModernLittleEndianFields() {
    let header = NetReceiveHeader(bytes: [1, 0x81, 54, 0, 0xa0, 5, 34, 0, 16, 0, 1, 0])
    XCTAssertEqual(
      header,
      NetReceiveHeader(
        flags: 1, gsoType: 0x81, headerBytes: 54, segmentBytes: 1_440, bufferCount: 1))
    XCTAssertNil(NetReceiveHeader(bytes: Array(repeating: 0, count: 11)))
  }

  func testScatterGatherPublishesExactVectorChainAndRejectsWrongShapes() {
    struct Seen: Equatable {
      let slot: Int
      let address: UInt64
      let bytes: UInt32
      let flags: UInt16
      let next: UInt16
    }
    var q = SplitQueue()
    XCTAssertTrue(q.initialize(8))
    var descriptors: [Seen] = []
    var writtenHeader: [UInt8] = []
    let write: (UInt64, [UInt8]) -> Void = { _, bytes in writtenHeader = bytes }
    let descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void = { slot, address, bytes, flags, next in
      descriptors.append(
        Seen(slot: slot, address: address, bytes: bytes, flags: flags, next: next))
    }
    let segments = [
      Segment(iova: 0x3000, length: 20, deviceWrites: false),
      Segment(iova: 0x4000, length: 19, deviceWrites: false),
      Segment(iova: 0x5000, length: 15, deviceWrites: false),
    ]
    let packet = NetPacket(header: 0x1000, frame: 0, bytes: 54, payloadSegments: segments)
    XCTAssertTrue(
      submitFrame(&q, 7, packet, false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertEqual(
      descriptors,
      [
        Seen(slot: 0, address: 0x1000, bytes: 12, flags: 1, next: 1),
        Seen(slot: 1, address: 0x3000, bytes: 20, flags: 1, next: 2),
        Seen(slot: 2, address: 0x4000, bytes: 19, flags: 1, next: 3),
        Seen(slot: 3, address: 0x5000, bytes: 15, flags: 0, next: 0),
      ])
    XCTAssertEqual(writtenHeader, [UInt8](repeating: 0, count: 12))
    XCTAssertEqual(q.outstanding, 1)

    // Shape failures happen before any descriptor publication. In particular,
    // scatter memory is never silently treated as a contiguous frame or as a
    // writable receive posting.
    XCTAssertFalse(
      submitFrame(&q, 8, packet, true, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertFalse(
      submitFrame(
        &q, 8, NetPacket(header: 0x1000, frame: 0x2000, bytes: 54, payloadSegments: segments),
        false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertFalse(
      submitFrame(
        &q, 8, NetPacket(header: 0x1000, frame: 0, bytes: 53, payloadSegments: segments),
        false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertFalse(
      submitFrame(
        &q, 8,
        NetPacket(
          header: 0x1000, frame: 0, bytes: 54,
          payloadSegments: [Segment(iova: 0x1008, length: 54, deviceWrites: false)]),
        false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertFalse(
      submitFrame(
        &q, 8,
        NetPacket(
          header: 0x1000, frame: 0, bytes: 54,
          payloadSegments: [Segment(iova: 0x3000, length: 54, deviceWrites: true)]),
        false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertFalse(
      submitFrame(
        &q, 8, NetPacket(header: 0x1000, frame: 0, bytes: 54, payloadSegments: []),
        false, 1518, write, descriptor, { _, _ in }, { _ in }))
    XCTAssertEqual(descriptors.count, 4)
    XCTAssertEqual(q.outstanding, 1)
  }

  func testTransportChecksumOffsetsAreExactForTcpAndUdp() {
    var v4Tcp = [UInt8](repeating: 0, count: 54)
    v4Tcp[12] = 8
    v4Tcp[14] = 0x45
    v4Tcp[23] = 6
    v4Tcp[46] = 0x50  // TCP data offset: five 32-bit words
    var checksum = netTransportChecksumOffsets(v4Tcp)
    XCTAssertEqual(checksum?.start, 34)
    XCTAssertEqual(checksum?.offset, 16)
    v4Tcp[23] = 17
    checksum = netTransportChecksumOffsets(v4Tcp)
    XCTAssertEqual(checksum?.start, 34)
    XCTAssertEqual(checksum?.offset, 6)
    v4Tcp[20] = 0x20  // MF: a fragmented datagram has no whole-datagram checksum.
    XCTAssertNil(netTransportChecksumOffsets(v4Tcp))
    v4Tcp[20] = 0x40  // DF is not fragmentation.
    checksum = netTransportChecksumOffsets(v4Tcp)
    XCTAssertEqual(checksum?.start, 34)
    XCTAssertEqual(checksum?.offset, 6)
    var v6Tcp = [UInt8](repeating: 0, count: 74)
    v6Tcp[12] = 0x86
    v6Tcp[13] = 0xdd
    v6Tcp[14] = 0x60
    v6Tcp[20] = 6
    v6Tcp[66] = 0x50
    checksum = netTransportChecksumOffsets(v6Tcp)
    XCTAssertEqual(checksum?.start, 54)
    XCTAssertEqual(checksum?.offset, 16)
    v6Tcp[20] = 0
    XCTAssertNil(netTransportChecksumOffsets(v6Tcp))
  }

  func testTransportChecksumOffsetsCrossVlanTags() {
    var taggedUdp = [UInt8](repeating: 0, count: 58)
    taggedUdp[12] = 0x81
    taggedUdp[13] = 0x00
    taggedUdp[16] = 0x08
    taggedUdp[17] = 0x00
    taggedUdp[18] = 0x45
    taggedUdp[27] = 17
    var checksum = netTransportChecksumOffsets(taggedUdp)
    XCTAssertEqual(checksum?.start, 38)
    XCTAssertEqual(checksum?.offset, 6)

    var doubleTagged = [UInt8](repeating: 0, count: 62)
    doubleTagged[12] = 0x81
    doubleTagged[13] = 0x00
    doubleTagged[16] = 0x88
    doubleTagged[17] = 0xa8
    doubleTagged[20] = 0x08
    doubleTagged[21] = 0x00
    doubleTagged[22] = 0x45
    doubleTagged[31] = 6
    doubleTagged[54] = 0x50
    checksum = netTransportChecksumOffsets(doubleTagged)
    XCTAssertEqual(checksum?.start, 42)
    XCTAssertEqual(checksum?.offset, 16)

    // A tag whose encapsulated EtherType is truncated is not an untagged
    // Ethernet frame at the same bytes.
    XCTAssertNil(netTransportChecksumOffsets(Array(taggedUdp.prefix(17))))
  }

  func testTransportChecksumOffsetsWalkIpv6ExtensionHeadersExactly() {
    var hopTcp = [UInt8](repeating: 0, count: 82)
    hopTcp[12] = 0x86
    hopTcp[13] = 0xdd
    hopTcp[14] = 0x60
    hopTcp[20] = 0  // hop-by-hop options
    hopTcp[54] = 6  // then TCP
    hopTcp[55] = 0  // eight bytes total
    hopTcp[74] = 0x50
    var checksum = netTransportChecksumOffsets(hopTcp)
    XCTAssertEqual(checksum?.start, 62)
    XCTAssertEqual(checksum?.offset, 16)

    var chainedUdp = [UInt8](repeating: 0, count: 98)
    chainedUdp[12] = 0x86
    chainedUdp[13] = 0xdd
    chainedUdp[14] = 0x60
    chainedUdp[20] = 0
    chainedUdp[54] = 60  // destination options after hop-by-hop
    chainedUdp[55] = 0
    chainedUdp[62] = 17  // then UDP
    chainedUdp[63] = 1  // sixteen bytes total
    checksum = netTransportChecksumOffsets(chainedUdp)
    XCTAssertEqual(checksum?.start, 78)
    XCTAssertEqual(checksum?.offset, 6)

    var ahTcp = chainedUdp
    ahTcp[20] = 51
    ahTcp[54] = 6
    ahTcp[55] = 4  // AH payload length: (4 + 2) * 4 bytes
    ahTcp[90] = 0x50
    checksum = netTransportChecksumOffsets(ahTcp)
    XCTAssertEqual(checksum?.start, 78)
    XCTAssertEqual(checksum?.offset, 16)
  }

  func testGuestUsoCompletionBecomesTarwinUdpTrainOnlyForExactIpFamily() {
    var v4 = [UInt8](repeating: 0, count: 1_200)
    v4[12] = 8
    v4[14] = 0x45
    v4[23] = 17
    finishIPv4Datagram(&v4)
    finishUDPLength(&v4, transport: 34)
    let v4Byte: (Int) -> UInt8? = { $0 >= 0 && $0 < v4.count ? v4[$0] : nil }
    let udp4 = NetReceiveSegmentationCapabilities(udp4: true)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000, receiveFrameByteAt: v4Byte),
      .received(1_200, offloads: 1 | 4, segmentSize: 1_000))

    var v6 = [UInt8](repeating: 0, count: 1_220)
    v6[12] = 0x86
    v6[13] = 0xdd
    v6[14] = 0x60
    v6[20] = 17
    finishIPv6Datagram(&v6)
    finishUDPLength(&v6, transport: 54)
    let v6Byte: (Int) -> UInt8? = { $0 >= 0 && $0 < v6.count ? v6[$0] : nil }
    let udp6 = NetReceiveSegmentationCapabilities(udp6: true)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_232, 1, 5, checksumOffload: true, receiveSegmentation: udp6,
        segmentBytes: 1_000, receiveFrameByteAt: v6Byte),
      .received(1_220, offloads: 1 | 4, segmentSize: 1_000))

    // UDP_L4 has no IP-family bits in the virtio header. Without frame
    // evidence, with the wrong family capability, with TCP bytes, with the
    // TCP-only ECN bit, without NEEDS_CSUM, or with a zero segment size the
    // completion is outside the device contract.
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp6,
        segmentBytes: 1_000, receiveFrameByteAt: v4Byte),
      .invalid)
    var tcp = v4
    tcp[23] = 6
    tcp[46] = 0x50
    finishIPv4Datagram(&tcp)
    let tcpByte: (Int) -> UInt8? = { $0 >= 0 && $0 < tcp.count ? tcp[$0] : nil }
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000, receiveFrameByteAt: tcpByte),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 0x85, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000, receiveFrameByteAt: v4Byte),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 0, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000, receiveFrameByteAt: v4Byte),
      .invalid)
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 0, receiveFrameByteAt: v4Byte),
      .invalid)

    // Options and extension headers are valid packet shapes but not the fixed
    // single-header shape Tarwin's UDP train expansion can re-head safely.
    var options = v4
    options[14] = 0x46
    finishUDPLength(&options, transport: 38)
    finishIPv4Datagram(&options)
    let optionByte: (Int) -> UInt8? = { $0 >= 0 && $0 < options.count ? options[$0] : nil }
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_212, 1, 5, checksumOffload: true, receiveSegmentation: udp4,
        segmentBytes: 1_000, receiveFrameByteAt: optionByte),
      .invalid)
    var extensionFrame = v6
    extensionFrame[20] = 0
    extensionFrame[54] = 17
    extensionFrame[55] = 0
    finishUDPLength(&extensionFrame, transport: 62)
    finishIPv6Datagram(&extensionFrame)
    let extensionByte: (Int) -> UInt8? = {
      $0 >= 0 && $0 < extensionFrame.count ? extensionFrame[$0] : nil
    }
    XCTAssertEqual(
      frameResult(
        true, 65_550, 1_232, 1, 5, checksumOffload: true, receiveSegmentation: udp6,
        segmentBytes: 1_000, receiveFrameByteAt: extensionByte),
      .invalid)
  }

  func testDatagramValidationProvesTheExactIPWireExtent() throws {
    var v4 = [UInt8](repeating: 0, count: 1_200)
    v4[12] = 8
    v4[14] = 0x45
    v4[23] = 17
    finishIPv4Datagram(&v4)
    finishUDPLength(&v4, transport: 34)
    let v4Layout = try XCTUnwrap(netTransportLayout(byteCount: v4.count) { v4[$0] })
    XCTAssertTrue(netTransportDatagramValid(v4Layout, byteCount: v4.count) { v4[$0] })

    var trailing = v4
    trailing.append(0)
    XCTAssertFalse(netTransportDatagramValid(v4Layout, byteCount: trailing.count) { trailing[$0] })

    var badChecksum = v4
    badChecksum[14 + 8] ^= 1
    XCTAssertFalse(
      netTransportDatagramValid(v4Layout, byteCount: badChecksum.count) { badChecksum[$0] })

    var reservedFragmentBit = v4
    reservedFragmentBit[14 + 6] |= 0x80
    finishIPv4Datagram(&reservedFragmentBit)
    XCTAssertFalse(
      netTransportDatagramValid(v4Layout, byteCount: reservedFragmentBit.count) {
        reservedFragmentBit[$0]
      })

    var badUDPLength = v4
    badUDPLength[34 + 5] ^= 1
    XCTAssertFalse(
      netTransportDatagramValid(v4Layout, byteCount: badUDPLength.count) { badUDPLength[$0] })

    var v6 = [UInt8](repeating: 0, count: 1_220)
    v6[12] = 0x86
    v6[13] = 0xdd
    v6[14] = 0x60
    v6[20] = 17
    finishIPv6Datagram(&v6)
    finishUDPLength(&v6, transport: 54)
    let v6Layout = try XCTUnwrap(netTransportLayout(byteCount: v6.count) { v6[$0] })
    XCTAssertTrue(netTransportDatagramValid(v6Layout, byteCount: v6.count) { v6[$0] })

    var badPayloadLength = v6
    badPayloadLength[14 + 5] ^= 1
    XCTAssertFalse(
      netTransportDatagramValid(v6Layout, byteCount: badPayloadLength.count) {
        badPayloadLength[$0]
      })

    var extended = v6
    extended[20] = 0
    extended[54] = 17
    extended[55] = 0
    finishUDPLength(&extended, transport: 62)
    finishIPv6Datagram(&extended)
    let extendedLayout = try XCTUnwrap(
      netTransportLayout(byteCount: extended.count) { extended[$0] })
    XCTAssertEqual(extendedLayout.checksumStart, 62)
    XCTAssertTrue(
      netTransportDatagramValid(extendedLayout, byteCount: extended.count) { extended[$0] })
  }

  func testDatagramValidationCoversTcpAndIpv6ChainDiscipline() throws {
    // A TCPv4 datagram with a five-word header is exact wire evidence.
    var tcp = [UInt8](repeating: 0, count: 1_200)
    tcp[12] = 8
    tcp[14] = 0x45
    tcp[23] = 6
    tcp[34 + 12] = 0x50
    finishIPv4Datagram(&tcp)
    let tcpLayout = try XCTUnwrap(netTransportLayout(byteCount: tcp.count) { tcp[$0] })
    XCTAssertEqual(tcpLayout.transportHeaderBytes, 20)
    XCTAssertTrue(netTransportDatagramValid(tcpLayout, byteCount: tcp.count) { tcp[$0] })

    // TCP options widen the header the same way in the layout and the proof.
    var options = [UInt8](repeating: 0, count: 1_200)
    options[12] = 8
    options[14] = 0x45
    options[23] = 6
    options[34 + 12] = 0x80
    finishIPv4Datagram(&options)
    let optionsLayout = try XCTUnwrap(netTransportLayout(byteCount: options.count) { options[$0] })
    XCTAssertEqual(optionsLayout.transportHeaderBytes, 32)
    XCTAssertTrue(netTransportDatagramValid(optionsLayout, byteCount: options.count) { options[$0] })

    // IPv4 options participate in the header checksum the proof verifies.
    var v4Options = [UInt8](repeating: 0, count: 1_200)
    v4Options[12] = 8
    v4Options[14] = 0x46
    v4Options[23] = 17
    finishUDPLength(&v4Options, transport: 38)
    finishIPv4Datagram(&v4Options)
    let v4OptionsLayout = try XCTUnwrap(
      netTransportLayout(byteCount: v4Options.count) { v4Options[$0] })
    XCTAssertEqual(v4OptionsLayout.checksumStart, 38)
    XCTAssertTrue(
      netTransportDatagramValid(v4OptionsLayout, byteCount: v4Options.count) { v4Options[$0] })
    var damagedOption = v4Options
    damagedOption[14 + 20] ^= 1
    XCTAssertFalse(
      netTransportDatagramValid(v4OptionsLayout, byteCount: damagedOption.count) {
        damagedOption[$0]
      })

    // A caller-constructed layout that names the wrong transport or family
    // for the same frame is exactly the contradictory offload evidence the
    // proof exists to refuse.
    let udpLayout = NetTransportLayout(
      checksumStart: tcpLayout.checksumStart, checksumOffset: 6,
      networkStart: tcpLayout.networkStart, transportBytes: tcpLayout.transportBytes,
      ipVersion: 4, transportProtocol: 17, transportHeaderBytes: 8)
    XCTAssertFalse(netTransportDatagramValid(udpLayout, byteCount: tcp.count) { tcp[$0] })
    let wrongFamily = NetTransportLayout(
      checksumStart: tcpLayout.checksumStart, checksumOffset: 16,
      networkStart: tcpLayout.networkStart, transportBytes: tcpLayout.transportBytes,
      ipVersion: 6, transportProtocol: 6, transportHeaderBytes: 20)
    XCTAssertFalse(netTransportDatagramValid(wrongFamily, byteCount: tcp.count) { tcp[$0] })

    // Hop-by-hop options are valid evidence exactly once and exactly first.
    var hbh = [UInt8](repeating: 0, count: 1_220)
    hbh[12] = 0x86
    hbh[13] = 0xdd
    hbh[14] = 0x60
    hbh[20] = 0  // hop-by-hop
    hbh[54] = 17  // then UDP, eight bytes total
    hbh[55] = 0
    finishUDPLength(&hbh, transport: 62)
    finishIPv6Datagram(&hbh)
    let hbhLayout = try XCTUnwrap(netTransportLayout(byteCount: hbh.count) { hbh[$0] })
    XCTAssertEqual(hbhLayout.checksumStart, 62)
    XCTAssertTrue(netTransportDatagramValid(hbhLayout, byteCount: hbh.count) { hbh[$0] })

    // A second hop-by-hop header later in the chain is outside RFC 2460's
    // ordering even though placement parsing can walk it.
    var doubled = [UInt8](repeating: 0, count: 1_228)
    doubled[12] = 0x86
    doubled[13] = 0xdd
    doubled[14] = 0x60
    doubled[20] = 0  // hop-by-hop
    doubled[54] = 0  // hop-by-hop again, first eight bytes total
    doubled[55] = 0
    doubled[62] = 17  // then UDP, second eight bytes total
    doubled[63] = 0
    finishUDPLength(&doubled, transport: 70)
    finishIPv6Datagram(&doubled)
    let doubledLayout = try XCTUnwrap(netTransportLayout(byteCount: doubled.count) { doubled[$0] })
    XCTAssertEqual(doubledLayout.checksumStart, 70)
    XCTAssertFalse(
      netTransportDatagramValid(doubledLayout, byteCount: doubled.count) { doubled[$0] })

    // Destination options before the hop-by-hop header: placement parsing
    // walks the chain, but the proof refuses the misordered hop-by-hop.
    var misordered = [UInt8](repeating: 0, count: 1_228)
    misordered[12] = 0x86
    misordered[13] = 0xdd
    misordered[14] = 0x60
    misordered[20] = 60  // destination options first
    misordered[54] = 0  // then hop-by-hop, first eight bytes total
    misordered[55] = 0
    misordered[62] = 17  // then UDP, second eight bytes total
    misordered[63] = 0
    finishUDPLength(&misordered, transport: 70)
    finishIPv6Datagram(&misordered)
    let misorderedLayout = try XCTUnwrap(
      netTransportLayout(byteCount: misordered.count) { misordered[$0] })
    XCTAssertFalse(
      netTransportDatagramValid(misorderedLayout, byteCount: misordered.count) { misordered[$0] })

    // AH lengths are 32-bit words minus two rather than 8-byte units minus
    // one: an encoded length of one is twelve bytes, not sixteen.
    var ah = [UInt8](repeating: 0, count: 1_224)
    ah[12] = 0x86
    ah[13] = 0xdd
    ah[14] = 0x60
    ah[20] = 51  // AH
    ah[54] = 17  // then UDP
    ah[55] = 1  // twelve bytes total
    finishUDPLength(&ah, transport: 66)
    finishIPv6Datagram(&ah)
    let ahLayout = try XCTUnwrap(netTransportLayout(byteCount: ah.count) { ah[$0] })
    XCTAssertEqual(ahLayout.checksumStart, 66)
    XCTAssertTrue(netTransportDatagramValid(ahLayout, byteCount: ah.count) { ah[$0] })

    // A chain whose final header ends short of or past the transport start
    // the layout names is not the same datagram.
    var shifted = ah
    shifted[55] = 2  // twenty bytes: the chain now ends past the transport
    finishIPv6Datagram(&shifted)
    XCTAssertFalse(
      netTransportDatagramValid(ahLayout, byteCount: shifted.count) { shifted[$0] })
  }

  func testGuestUsoCompletionBenchmarkAtMaximumFrameScale() {
    let byteCount = 65_550
    var frame = [UInt8](repeating: 0, count: byteCount)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60
    frame[20] = 17
    finishIPv6Datagram(&frame)
    finishUDPLength(&frame, transport: 54)
    var highestRead = -1
    let byteAt: (Int) -> UInt8? = {
      highestRead = max(highestRead, $0)
      return $0 >= 0 && $0 < frame.count ? frame[$0] : nil
    }
    let capabilities = NetReceiveSegmentationCapabilities(udp6: true)
    let iterations = 512
    var observed = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard case .received(let count, let offloads, let segment) = frameResult(
        true, UInt32(byteCount), UInt32(byteCount + 12), 1, 5, checksumOffload: true,
        receiveSegmentation: capabilities, segmentBytes: 1_400, receiveFrameByteAt: byteAt),
        offloads == 5, segment == 1_400
      else {
        XCTFail("valid maximum-frame USO completion rejected")
        return
      }
      observed += Int(count)
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "virtio-net USO completion benchmark: \(elapsed) ns for \(iterations) maximum-frame validations")
    XCTAssertEqual(observed, byteCount * iterations)
    XCTAssertLessThan(highestRead, 100)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  func testTransportChecksumOffsetsRefuseIndeterminateIpv6Chains() {
    var frame = [UInt8](repeating: 0, count: 82)
    frame[12] = 0x86
    frame[13] = 0xdd
    frame[14] = 0x60

    frame[20] = 44  // fragmentation hides whole-datagram checksum placement
    XCTAssertNil(netTransportChecksumOffsets(frame))

    frame[20] = 50  // ESP encrypts the following header
    XCTAssertNil(netTransportChecksumOffsets(frame))

    frame[20] = 99  // an unknown extension cannot be skipped safely
    XCTAssertNil(netTransportChecksumOffsets(frame))

    frame[20] = 0
    XCTAssertNil(netTransportChecksumOffsets(Array(frame.prefix(55))))

    frame[54] = 6
    frame[55] = 1
    XCTAssertNil(netTransportChecksumOffsets(Array(frame.prefix(62))))
  }
  private static func nanoseconds() -> UInt64 {
    var timespec = timespec()
    clock_gettime(CLOCK_MONOTONIC, &timespec)
    return UInt64(timespec.tv_sec) * 1_000_000_000 + UInt64(timespec.tv_nsec)
  }

}
