import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpSegmentationTests: XCTestCase {
  func testSoftwareExpansionProducesIndependentChecksummedSegments() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let payload = [UInt8](0..<200) + [UInt8](repeating: 9, count: 2720)
    let superframe = path.encode(
      100, 700, 0x18, 60_000, [], payload, segmentedChecksumSeed: true)
    guard let segments = tcpSoftwareSegments(superframe, segmentSize: 1460)
    else { return XCTFail("superframe did not expand") }
    XCTAssertEqual(segments.count, 2)
    var reassembled: [UInt8] = []
    for (index, bytes) in segments.enumerated() {
      guard let segment = tcpSegment(bytes) else { return XCTFail("expanded checksum invalid") }
      XCTAssertEqual(segment.sequence, 100 &+ UInt32(index * 1460))
      XCTAssertFalse(segment.payload.isEmpty)
      reassembled += segment.payload
    }
    XCTAssertEqual(reassembled, payload)
    XCTAssertEqual(segments[0].count, 20 + 20 + 1460)
    XCTAssertEqual(segments[1].count, 20 + 20 + payload.count - 1460)
  }

  func testSoftwareExpansionRejectsInputThatIsNotASuperframe() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let ordinary = path.encode(100, 700, 0x18, 60_000, [], [1, 2, 3])
    XCTAssertNil(tcpSoftwareSegments(ordinary, segmentSize: 1460))
    XCTAssertNil(tcpSoftwareSegments([], segmentSize: 1460))
  }

  /// Fixed expansion memory is measured by exactly the first wire packet:
  /// the full segment is its largest output and later segments never need
  /// more room. This is a behavior relation to the writer, not a restated
  /// header-size constant.
  func testSoftwareExpansionScratchBoundAdmitsTheWriter() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let payload = [UInt8](repeating: 7, count: 2920)
    let superframe = path.encode(
      100, 700, 0x18, 60_000, [], payload, segmentedChecksumSeed: true)
    let measured = superframe.withPacketBytes {
      tcpSoftwareSegmentationScratchBytes($0, segmentSize: 1460)
    }
    guard let measured else { return XCTFail("superframe had no scratch measurement") }
    var scratch = [UInt8](repeating: 0, count: measured)
    let written = scratch.withUnsafeMutableBytes { raw in
      var writer = PacketWriter(raw)
      let first = superframe.withPacketBytes {
        writeTcpSoftwareSegment($0, segmentSize: 1460, index: 0, to: &writer)
      }
      return first ? writer.count : nil
    }
    XCTAssertEqual(written, measured)
  }
}
