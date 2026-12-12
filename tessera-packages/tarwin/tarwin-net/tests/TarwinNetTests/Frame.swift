import TarwinNetIPv6
import TarwinIPC
@testable import TarwinNetWire
import XCTest

final class FrameWireTests: XCTestCase {
  func testOffloadFlagsRoundTripExactly() {
    let frame = NetFrame(
      direction: .transmit, queue: 3, id: 7, epoch: 2, iova: 4096, bytes: 1514,
      offloads: 1 | 4, segmentSize: 1400)!
    let decoded = NetFrame(record: frame.record())!
    XCTAssertEqual(decoded, frame)
    XCTAssertEqual(decoded.offloads, 1 | 4)
    XCTAssertEqual(decoded.segmentSize, 1400)

    let done = NetFrameDone(
      direction: .receive, queue: 1, id: 9, epoch: 4, bytes: 900,
      offloads: 1 | 2 | 8, segmentSize: 300)!
    XCTAssertEqual(NetFrameDone(record: done.record()), done)
  }

  func testZeroOffloadsStayWireCompatible() {
    let frame = NetFrame(direction: .receive, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 14)!
    XCTAssertEqual(frame.offloads, 0)
    XCTAssertEqual(frame.segmentSize, 0)
    let record = frame.record()
    for i in 9..<32 { XCTAssertEqual(record.words[i], 0) }
    XCTAssertEqual(NetFrame(record: record), frame)
  }

  func testRejectsUnknownBitsAndSegmentationShape() {
    // Unknown bit outside the §21.4 offload mask.
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60, offloads: 0x20))
    // Segmentation without a segment size is meaningless.
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60, offloads: 2))
    XCTAssertNil(NetFrameDone(
      direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 60, offloads: 4))
    // Coalescing that names no merged protocol describes no frame.
    XCTAssertNil(NetFrameDone(
      direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 60, offloads: 1 | 8))
    // A segment size without segmentation is noise the peer could misread.
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60, segmentSize: 1400))
    XCTAssertNil(NetFrameDone(
      direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 60, segmentSize: 1400))
    // Receive coalescing or checksum alone carry no segment size.
    XCTAssertNotNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60, offloads: 1 | 8 | 16))
    // TCP and UDP segmentation with valid sizes are legal.
    XCTAssertNotNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60, offloads: 2,
      segmentSize: 1448))
    XCTAssertNotNil(NetFrameDone(
      direction: .receive, queue: 0, id: 1, epoch: 1, bytes: 60, offloads: 4, segmentSize: 1400))
  }

  func testTrailingGarbageStillRejects() {
    let frame = NetFrame(direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60)!
    var record = frame.record()
    record.words[11] = 1
    XCTAssertNil(NetFrame(record: record))
    let done = NetFrameDone(direction: .transmit, queue: 0, id: 1, epoch: 1, bytes: 60)!
    var doneRecord = done.record()
    doneRecord.words[9] = 1
    XCTAssertNil(NetFrameDone(record: doneRecord))
  }
  func testScatterVectorListRoundTripsExactly() {
    let frame = NetFrame(
      direction: .transmit, queue: 2, id: 8, epoch: 3, iova: 0, bytes: 4096,
      scatterList: 0x3000, scatterVectors: 3)!
    let record = frame.record()
    XCTAssertEqual(record.words[11], 0x3000)
    XCTAssertEqual(record.words[12], 0)
    XCTAssertEqual(record.words[13], 3)
    for i in 14..<32 { XCTAssertEqual(record.words[i], 0) }
    XCTAssertEqual(NetFrame(record: record), frame)
  }

  func testScatterVectorListShapeValidation() {
    // A list without vectors is noise; a vector count without a list is meaningless.
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterList: 0x1000))
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterVectors: 1))
    // Vector lists are 16-byte entries and use the block protocol's 8-byte alignment.
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterList: 0x1004, scatterVectors: 1))
    XCTAssertNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterList: 0x1000, scatterVectors: 65537))
    XCTAssertNotNil(NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterList: 0x1000, scatterVectors: 65536))
  }

  func testScatterTrailingGarbageStillRejects() {
    let frame = NetFrame(
      direction: .transmit, queue: 0, id: 1, epoch: 1, iova: 0, bytes: 60,
      scatterList: 0x1000, scatterVectors: 1)!
    var record = frame.record()
    record.words[14] = 1
    XCTAssertNil(NetFrame(record: record))
  }

}
