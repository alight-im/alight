import TarwinNetIPv6
import XCTest

@testable import TarwinNet
import TarwinNetWire

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class EthernetInputTests: XCTestCase {
  private func frame(
    etherType: UInt16 = 0x0800, payloadBytes: Int = 4, tagged: Bool = false
  ) -> [UInt8] {
    var bytes: [UInt8] = [2, 0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 1]
    if tagged {
      bytes += [0x81, 0, 0xa0, 0x64]
    }
    bytes += [UInt8(etherType >> 8), UInt8(etherType & 0xff)]
    bytes += (0..<payloadBytes).map { UInt8(truncatingIfNeeded: $0 + 1) }
    return bytes
  }

  func testUntaggedFrameReadsAddressesTypeAndPayloadInPlace() {
    let wire = frame(payloadBytes: 33)
    wire.withPacketBytes { bytes in
      guard let view = ethernetFrameView(bytes) else { return XCTFail("untagged frame did not parse") }
      XCTAssertEqual(view.destination, LinkAddress(0x0200_0000_0002))
      XCTAssertEqual(view.source, LinkAddress(0x0200_0000_0001))
      XCTAssertEqual(view.etherType, 0x0800)
      XCTAssertEqual(view.payload, 14)
      XCTAssertEqual(view.vlan, 0)
      XCTAssertFalse(view.hardwareTagged)
      guard let payload = view.payload(in: bytes) else { return XCTFail("payload outside the frame") }
      XCTAssertEqual(payload.count, 33)
      XCTAssertEqual(payload[0], 1)
      XCTAssertEqual(payload[32], 33)
    }
  }

  func testTaggedAndHardwareReportedFramesKeepDistinctTagFacts() {
    let tagged = frame(etherType: 0x86dd, tagged: true)
    tagged.withPacketBytes { bytes in
      guard let view = ethernetFrameView(bytes) else { return XCTFail("tagged frame did not parse") }
      XCTAssertEqual(view.etherType, 0x86dd)
      XCTAssertEqual(view.payload, 18)
      XCTAssertEqual(view.vlan, 100)
      XCTAssertFalse(view.hardwareTagged)
    }
    frame().withPacketBytes { bytes in
      guard let view = ethernetFrameView(
        bytes, offloads: netFrameOffloadVlan, vlanTag: 0xa064)
      else { return XCTFail("reported tag did not parse") }
      XCTAssertEqual(view.payload, 14)
      XCTAssertEqual(view.vlan, 100)
      XCTAssertTrue(view.hardwareTagged)
    }
  }

  func testFramesOutsideTheReceiveProfileAreRefused() {
    func refuse(_ bytes: [UInt8], offloads: UInt32 = 0) {
      bytes.withPacketBytes { view in
        XCTAssertNil(ethernetFrameView(view, offloads: offloads, vlanTag: 100))
      }
    }
    refuse([UInt8](repeating: 0, count: 13))
    var service = frame(tagged: true)
    service[12] = 0x88
    service[13] = 0xa8
    refuse(service)
    var nested = frame(tagged: true)
    nested[16] = 0x81
    nested[17] = 0
    refuse(nested)
    refuse(frame(tagged: true), offloads: netFrameOffloadVlan)
    var shortTagged = frame(payloadBytes: 0, tagged: true)
    shortTagged.removeLast()
    refuse(shortTagged)
  }
}

/// Header classification never scans the payload; its cost is independent
/// of frame size.
final class EthernetInputBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testParseCostDoesNotGrowWithFrameSize() {
    func make(_ payloadBytes: Int) -> [UInt8] {
      var bytes: [UInt8] = [2, 0, 0, 0, 0, 2, 2, 0, 0, 0, 0, 1, 0x08, 0]
      bytes += [UInt8](repeating: 7, count: payloadBytes)
      return bytes
    }
    func measureCost(_ frame: [UInt8]) -> UInt64 {
      frame.withPacketBytes { bytes in
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for _ in 0..<100_000 {
            if let view = ethernetFrameView(bytes) { held &+= UInt64(view.payload) }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertNotEqual(held, 0)
        return best
      }
    }
    let short = measureCost(make(1))
    let long = measureCost(make(8192))
    print("ethernet-input short=\(short)ns long=\(long)ns")
    XCTAssertLessThanOrEqual(
      long, short * 8, "header parsing grew from \(short) to \(long) ns with frame size")
  }
}
