import XCTest

@testable import VirtioGuest

final class NetTests: XCTestCase {
  func testVirtioNetBuffersAreBoundedDirectionSpecificAndChecksumReported() {
    var q = SplitQueue()
    XCTAssertTrue(q.initialize(8))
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
    XCTAssertTrue(
      frameResult(true, 1518, 26, 4, 0, checksumOffload: true)
        == FrameResult.received(14, offloads: 0, segmentSize: 0))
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
    XCTAssertEqual(UInt16(writtenHeader[8]) | UInt16(writtenHeader[9]) << 8, 34)
    XCTAssertEqual(UInt16(writtenHeader[10]) | UInt16(writtenHeader[11]) << 8, 16)
    checksumPacket = NetPacket(header: 0x1000, frame: 0x2000, bytes: 14, checksumStart: 60, checksumOffset: 16)
    XCTAssertFalse(submitFrame(&q, 5, checksumPacket, false, 1518, write, desc, { i, h in }, { idx in }))
  }

  func testTransportChecksumOffsetsAreExactForTcpAndUdp() {
    var v4Tcp = [UInt8](repeating: 0, count: 54)
    v4Tcp[12] = 8
    v4Tcp[14] = 0x45
    v4Tcp[23] = 6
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
    checksum = netTransportChecksumOffsets(v6Tcp)
    XCTAssertEqual(checksum?.start, 54)
    XCTAssertEqual(checksum?.offset, 16)
    v6Tcp[20] = 0
    XCTAssertNil(netTransportChecksumOffsets(v6Tcp))
  }
}
