import XCTest
@testable import TarwinNet

final class TcpChecksumOffloadTests: XCTestCase {
  private func wirePacket() -> [UInt8] {
    let path = TcpPath(
      local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 0xa12b, remotePort: 4242,
      mtu: 1500)!
    return path.encode(100, 200, 0x18, 4096, [], [1, 2, 3, 4])
  }

  func testValidSegmentDecodesEitherWay() {
    let packet = wirePacket()
    XCTAssertNotNil(tcpSegment(packet))
    XCTAssertNotNil(tcpSegment(packet, checksumValidated: true))
  }

  func testCorruptedChecksumRejectedWithoutReportAcceptedWith() {
    var packet = wirePacket()
    // v4: checksum field at offset 20 + 16.
    packet[36] ^= 0xff
    XCTAssertNil(tcpSegment(packet))
    XCTAssertNotNil(tcpSegment(packet, checksumValidated: true))
  }

  func testStructuralCorruptionStillRejectedWithReport() {
    // Truncated below the minimum TCP header: structural, not checksum.
    var packet = wirePacket()
    packet = Array(packet.dropLast(20))
    XCTAssertNil(tcpSegment(packet, checksumValidated: true))
    // Fragmented datagram: structural rejection independent of checksums.
    var fragmented = wirePacket()
    fragmented[6] = 0x20
    // Recompute the IP header checksum for the mutated fragment bits so the
    // rejection is attributable to fragmentation alone.
    fragmented[10] = 0
    fragmented[11] = 0
    let sum = sumBytes(fragmented, 0, 20, 0)
    fragmented[10] = UInt8((0xffff ^ sum) >> 8)
    fragmented[11] = UInt8((0xffff ^ sum) & 0xff)
    XCTAssertNil(tcpSegment(fragmented, checksumValidated: true))
  }
}
