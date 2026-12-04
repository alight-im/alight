import XCTest
@testable import Usb4

final class WireTests: XCTestCase {
  func testCrc32cKnownVector() {
    // CRC32C of the ASCII string "123456789" is 0xE3069283.
    XCTAssertEqual(Crc32c.checksum(Array("123456789".utf8)), 0xe306_9283)
    XCTAssertEqual(Crc32c.checksum([]), 0)
  }

  func testReadRequestRoundTrips() {
    let packet = Usb4Packet.readRequest(
      route: Usb4Route(raw: 0x0304), port: 5, space: .port, offset: 0x42, length: 7, seq: 2)
    let bytes = Usb4ControlChannel.encode(type: .read, packet: packet)
    XCTAssertEqual(bytes.count % 4, 0)
    let payload = Array(bytes.dropLast(4))
    XCTAssertEqual(Crc32c.checksum(payload), be32(bytes, bytes.count - 4))
    let words = beWords(payload, count: payload.count / 4)
    XCTAssertEqual(Usb4Packet.decode(type: Usb4PacketType.read.rawValue, words: words), packet)
  }

  func testWriteRequestRoundTripsWithData() {
    let data = [UInt32](repeating: 0xdead_beef, count: 20)
    let packet = Usb4Packet.writeRequest(
      route: .host, port: 0, space: .router, offset: 0, length: 20, seq: 1, data: data)
    let bytes = Usb4ControlChannel.encode(type: .write, packet: packet)
    let words = beWords(Array(bytes.dropLast(4)), count: (bytes.count - 4) / 4)
    XCTAssertEqual(Usb4Packet.decode(type: Usb4PacketType.write.rawValue, words: words), packet)
  }

  func testPlugEventRoundTrips() {
    for unplug in [false, true] {
      let packet = Usb4Packet.plugEvent(route: Usb4Route(raw: 0x05), port: 3, unplug: unplug)
      let bytes = Usb4ControlChannel.encode(type: .event, packet: packet)
      let words = beWords(Array(bytes.dropLast(4)), count: (bytes.count - 4) / 4)
      XCTAssertEqual(Usb4Packet.decode(type: Usb4PacketType.event.rawValue, words: words), packet)
    }
  }

  func testErrorRoundTrips() {
    let packet = Usb4Packet.error(route: .host, error: .noSuchPort, port: 7, pg: 2)
    let bytes = Usb4ControlChannel.encode(type: .error, packet: packet)
    let words = beWords(Array(bytes.dropLast(4)), count: (bytes.count - 4) / 4)
    XCTAssertEqual(Usb4Packet.decode(type: Usb4PacketType.error.rawValue, words: words), packet)
  }

  func testTruncatedAndShapelessPacketsDoNotDecode() {
    XCTAssertNil(Usb4Packet.decode(type: Usb4PacketType.read.rawValue, words: []))
    XCTAssertNil(Usb4Packet.decode(type: Usb4PacketType.read.rawValue, words: [0, 0]))
    XCTAssertNil(Usb4Packet.decode(type: Usb4PacketType.event.rawValue, words: [0, 0, 0, 0]))
  }

  func testRoutesComposeUpAndDown() {
    XCTAssertEqual(Usb4Route.host.depth, 0)
    let child = Usb4Route.host.down(3)
    XCTAssertEqual(child.raw, 3)
    XCTAssertEqual(child.depth, 1)
    let grandchild = child.down(5)
    XCTAssertEqual(grandchild.depth, 2)
    XCTAssertEqual(grandchild.up?.port, 5)
    XCTAssertEqual(grandchild.up?.route, child)
    XCTAssertEqual(child.up?.route, .host)
    XCTAssertNil(Usb4Route.host.up)
  }
}
