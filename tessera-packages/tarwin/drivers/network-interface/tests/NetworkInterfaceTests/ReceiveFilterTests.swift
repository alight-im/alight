import NetworkInterface
import TarwinDeviceKit
import XCTest

final class ReceiveFilterTests: XCTestCase {
  private let station = NetworkHardwareAddress(2, 0, 0, 0, 0, 1)
  private let otherStation = NetworkHardwareAddress(2, 0, 0, 0, 0, 2)
  private let group = NetworkHardwareAddress(1, 0, 0x5e, 0, 0, 3)
  private let otherGroup = NetworkHardwareAddress(0x33, 0x33, 0, 0, 0, 1)

  func testUnicastToStationAndBroadcastAlwaysPass() {
    let filter = NetworkReceiveFilter(promiscuous: false, multicast: [])
    XCTAssertTrue(filter.accepts(destination: station, station: station))
    XCTAssertTrue(filter.accepts(destination: .broadcast, station: station))
    XCTAssertFalse(filter.accepts(destination: otherStation, station: station))
  }

  func testNilMulticastEvidencePassesEveryGroupAndEmptyEvidencePassesNone() {
    let every = NetworkReceiveFilter()
    XCTAssertTrue(every.accepts(destination: group, station: station))
    let none = NetworkReceiveFilter(multicast: [])
    XCTAssertFalse(none.accepts(destination: group, station: station))
  }

  func testGroupMembershipIsExact() {
    let filter = NetworkReceiveFilter(multicast: [group])
    XCTAssertTrue(filter.accepts(destination: group, station: station))
    XCTAssertFalse(filter.accepts(destination: otherGroup, station: station))
  }

  func testPromiscuousPassesEveryDestination() {
    let filter = NetworkReceiveFilter(promiscuous: true, multicast: [])
    XCTAssertTrue(filter.accepts(destination: otherStation, station: station))
    XCTAssertTrue(filter.accepts(destination: otherGroup, station: station))
  }

  func testAnIndividualGroupEntryIsRefusedAndFailsClosed() {
    let filter = NetworkReceiveFilter(multicast: [otherStation])
    XCTAssertEqual(filter.validationRefusal, .individualAddress(otherStation))
    guard case .failure(.invalidRequest) = filter.validate() else {
      return XCTFail("an individual address was accepted as a group filter")
    }
    XCTAssertFalse(filter.accepts(destination: otherStation, station: station))
    XCTAssertFalse(filter.accepts(destination: group, station: station))
  }

  func testWireBytesConvertOnlyWhenEveryEntryIsFixedWidth() throws {
    let converted = try XCTUnwrap(
      NetworkReceiveFilter(multicastBytes: [[1, 0, 0x5e, 0, 0, 3]]))
    XCTAssertEqual(converted.multicast, [group])
    XCTAssertNil(NetworkReceiveFilter(multicastBytes: [[1, 0, 0x5e, 0, 0]]))
  }

  func testFrameAdmissionUsesTheDestinationPrefixAndNothingElse() {
    let filter = NetworkReceiveFilter(multicast: [group])
    var frame = group.bytes + station.bytes + [0x08, 0x00, 1, 2, 3]
    XCTAssertTrue(filter.accepts(frame: frame, station: station))
    frame[0] = 3
    XCTAssertFalse(filter.accepts(frame: frame, station: station))
    XCTAssertFalse(filter.accepts(frame: Array(frame.prefix(5)), station: station))
  }

  func testLogicalFrameAdmissionReadsOnlyTheDestinationPrefix() {
    let filter = NetworkReceiveFilter(multicast: [group])
    let frame = group.bytes + station.bytes + [0x08, 0x00, 1, 2, 3]
    var reads: [Int] = []
    XCTAssertTrue(
      filter.accepts(frameCount: frame.count, byteAt: { index in
        reads.append(index)
        return frame[index]
      }, station: station))
    XCTAssertEqual(reads, [0, 1, 2, 3, 4, 5])
    XCTAssertFalse(
      filter.accepts(frameCount: frame.count, byteAt: { index in
        index == 2 ? nil : frame[index]
      }, station: station))
    XCTAssertFalse(
      filter.accepts(frameCount: 5, byteAt: { frame[$0] }, station: station))
  }

  func testLargeGroupListsStayExactWhenMutated() {
    let groups = (0..<4096).map {
      NetworkHardwareAddress(
        1, 0, 0x5e, UInt8($0 >> 16), UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0))
    }
    var filter = NetworkReceiveFilter(multicast: groups)
    XCTAssertTrue(filter.accepts(destination: groups[0], station: station))
    XCTAssertTrue(filter.accepts(destination: groups[2048], station: station))
    XCTAssertTrue(filter.accepts(destination: groups[4095], station: station))
    let replacement = NetworkHardwareAddress(0x33, 0x33, 0, 0, 0, 2)
    XCTAssertFalse(filter.accepts(destination: replacement, station: station))
    filter.multicast?[2048] = replacement
    XCTAssertFalse(filter.accepts(destination: groups[2048], station: station))
    XCTAssertTrue(filter.accepts(destination: replacement, station: station))
  }

  func testLargeGroupListAdmissionAtScale() {
    let groups = (0..<4096).map {
      NetworkHardwareAddress(
        1, 0, 0x5e, UInt8($0 >> 16), UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0))
    }
    let filter = NetworkReceiveFilter(multicast: groups)
    var admitted = 0
    let repetitions = 100_000
    let time = ContinuousClock().measure {
      for index in 0..<repetitions {
        if filter.accepts(destination: groups[index & 4095], station: station) { admitted += 1 }
      }
    }
    XCTAssertEqual(admitted, repetitions)
    print("4096-group filter: \(time / repetitions) an admission decision")
  }
}
