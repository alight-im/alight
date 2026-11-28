import LibTesseraNative
import TarwinPower
import TarwinThermal
import XCTest

final class ThermalChangedEventWireTests: XCTestCase {
  private func encode(
    _ band: ThermalBand, bufferCount: Int = ThermalChangedEventWire.byteCount
  ) -> (bytes: [UInt8], length: Int?) {
    var bytes = [UInt8](repeating: 0xA5, count: bufferCount)
    let length = bytes.withUnsafeMutableBytes {
      ThermalChangedEventWire.encode(band: band, into: $0)
    }
    return (bytes, length)
  }

  func testEveryVisibleBandDecodesAsLibTesseraThermalChanged() throws {
    let expected: [(ThermalBand, UInt32)] = [
      (.nominal, 0), (.fair, 1), (.serious, 2), (.critical, 3),
    ]
    for (band, level) in expected {
      let encoded = encode(band)
      XCTAssertEqual(encoded.length, ThermalChangedEventWire.byteCount)
      let event = try encoded.bytes.withUnsafeBytes { raw in
        try SystemEvent(bytes: raw, handles: UnsafeBufferPointer(start: nil, count: 0))
      }
      guard case .thermalChanged(let decoded) = event, decoded == level else {
        XCTFail("band \(band) did not decode as thermalChanged(\(level))")
        continue
      }
    }
  }

  func testWireHeaderUsesTheSystemEventContract() {
    var bytes = [UInt8](repeating: 0, count: ThermalChangedEventWire.byteCount)
    let length = bytes.withUnsafeMutableBytes {
      ThermalChangedEventWire.encode(level: 2, into: $0)
    }
    XCTAssertEqual(length, ThermalChangedEventWire.byteCount)
    let header = bytes.withUnsafeBytes { MessageHeader(wire: $0) }
    XCTAssertEqual(header?.transactionId, 0)
    XCTAssertEqual(
      header?.ordinal,
      MessageHeader.ordinal(service: "tessera.system", method: "thermalChanged"))
    XCTAssertEqual(header?.flags, [.event])
    XCTAssertEqual(header?.version, SystemProtocol.version)
    XCTAssertEqual(ThermalChangedEventWire.ordinal, header?.ordinal)
    // A UInt32 at offset 24 and the event padding to the 8-byte message
    // boundary are little-endian and otherwise zero.
    XCTAssertEqual(Array(bytes[24..<28]), [2, 0, 0, 0])
    XCTAssertEqual(Array(bytes[28..<32]), [0, 0, 0, 0])
  }

  func testMalformedLevelAndShortStorageWriteNothing() {
    for level in [UInt32(4), UInt32.max] {
      var bytes = [UInt8](repeating: 0xA5, count: ThermalChangedEventWire.byteCount)
      let length = bytes.withUnsafeMutableBytes {
        ThermalChangedEventWire.encode(level: level, into: $0)
      }
      XCTAssertNil(length)
      XCTAssertEqual(bytes, [UInt8](repeating: 0xA5, count: bytes.count))
    }
    var short = [UInt8](repeating: 0xA5, count: ThermalChangedEventWire.byteCount - 1)
    let length = short.withUnsafeMutableBytes {
      ThermalChangedEventWire.encode(level: 1, into: $0)
    }
    XCTAssertNil(length)
    XCTAssertEqual(short, [UInt8](repeating: 0xA5, count: short.count))
  }
}
