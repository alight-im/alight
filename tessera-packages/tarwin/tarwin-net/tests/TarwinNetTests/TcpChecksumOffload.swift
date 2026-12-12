import TarwinNetIPv6
import XCTest
@testable import TarwinNet

final class TcpChecksumOffloadTests: XCTestCase {
  private func wirePacket() -> [UInt8] {
    let path = TcpPath(
      local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 0xa12b, remotePort: 4242,
      mtu: 1500)!
    return path.encode(100, 200, 0x18, 4096, [], [1, 2, 3, 4])
  }

  private func completingChecksum(_ packet: [UInt8]) -> UInt16 {
    // Emulate hardware finalization for a v4 TCP frame: start from the
    // partial field, add the header+payload words with the field zeroed,
    // complement.
    var completing = packet
    completing[36] = 0
    completing[37] = 0
    var sum = UInt32(packet[36]) << 8 | UInt32(packet[37])
    let tcpLength = (Int(packet[2]) << 8 | Int(packet[3])) - 20
    for i in stride(from: 20, to: 20 + tcpLength - (tcpLength % 2), by: 2) {
      sum += UInt32(completing[i]) << 8 | UInt32(completing[i + 1])
      sum = (sum & 0xffff) + (sum >> 16)
    }
    if tcpLength % 2 != 0 { sum += UInt32(completing[20 + tcpLength - 1]) << 8 }
    sum = (sum & 0xffff) + (sum >> 16)
    sum = (sum & 0xffff) + (sum >> 16)
    return UInt16(0xffff ^ sum)
  }

  func testTransmitPartialEncodingCompletesToFullChecksum() {
    var fullPath = TcpPath(
      local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 0xa12b, remotePort: 4242,
      mtu: 1500)!
    let full = fullPath.encode(100, 200, 0x18, 4096, [], [1, 2, 3, 4])
    fullPath.checksumOffload = true
    let partial = fullPath.encode(100, 200, 0x18, 4096, [], [1, 2, 3, 4])
    XCTAssertEqual(full.count, partial.count)
    XCTAssertNotEqual(full[36], partial[36])
    // The partial frame fails software validation — hardware must complete it.
    XCTAssertNil(tcpSegment(partial))
    // Hardware finalization yields exactly the full-encoding checksum.
    XCTAssertEqual(completingChecksum(partial), UInt16(full[36]) << 8 | UInt16(full[37]))
  }

  func testResetPacketHonorsChecksumOffload() {
    let packet = wirePacket()
    guard let segment = tcpSegment(packet) else { return XCTFail("fixture must decode") }
    guard let full = tcpResetPacket(segment, hops: 64),
      let partial = tcpResetPacket(segment, hops: 64, checksumOffload: true)
    else { return XCTFail("reset must encode") }
    XCTAssertNotEqual(full[36], partial[36])
    XCTAssertNil(tcpSegment(partial))
    XCTAssertEqual(completingChecksum(partial), UInt16(full[36]) << 8 | UInt16(full[37]))
  }

  func testOffloadStateIsNotPathIdentity() {
    var a = TcpPath(
      local: [10, 0, 0, 2], remote: [10, 0, 0, 1], localPort: 0xa12b, remotePort: 4242,
      mtu: 1500)!
    let b = a
    a.checksumOffload = true
    XCTAssertEqual(a, b)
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
