import NetworkInterface
import XCTest

final class DescriptionTests: XCTestCase {
  private let station = NetworkHardwareAddress(2, 0, 0, 0, 0, 1)
  private let keyBytes = (0..<40).map { UInt8($0) }

  private func validate(
    station: NetworkHardwareAddress? = nil, minimum: Int = 68, maximum: Int = 1500,
    queues: Int = 1, offloads: NetworkInterfaceOffloads = [],
    scaling: NetworkReceiveScaling? = nil
  ) -> Result<Void, NetworkInterfaceDescriptionRefusal> {
    NetworkInterfaceDescription.validate(
      hardwareAddress: station ?? self.station, minimumTransmissionUnit: minimum,
      maximumTransmissionUnit: maximum, queues: queues, offloads: offloads,
      receiveScaling: scaling)
  }

  private func refusal(
    station: NetworkHardwareAddress? = nil, minimum: Int = 68, maximum: Int = 1500,
    queues: Int = 1, offloads: NetworkInterfaceOffloads = [],
    scaling: NetworkReceiveScaling? = nil, file: StaticString = #filePath, line: UInt = #line
  ) -> NetworkInterfaceDescriptionRefusal? {
    guard
      case .failure(let refusal) = validate(
        station: station, minimum: minimum, maximum: maximum, queues: queues,
        offloads: offloads, scaling: scaling)
    else {
      XCTFail("registration unexpectedly passed", file: file, line: line)
      return nil
    }
    return refusal
  }

  func testAValidSingleQueueDescriptionIsImmutableEvidence() throws {
    let description = try XCTUnwrap(
      NetworkInterfaceDescription(
        hardwareAddress: station, minimumTransmissionUnit: 68, maximumTransmissionUnit: 1500,
        queues: 1, offloads: [.checksum, .vlan], reportsLink: true, wakeOnPattern: true))
    XCTAssertEqual(description.hardwareAddress, station)
    XCTAssertEqual(description.offloads, [.checksum, .vlan])
    XCTAssertTrue(NetworkInterfaceFamily.validQueue(0, in: description))
    XCTAssertFalse(NetworkInterfaceFamily.validQueue(1, in: description))
    XCTAssertFalse(NetworkInterfaceFamily.validQueue(-1, in: description))
  }

  func testInvalidRegistrationShapeIsRefusedBeforePublication() {
    XCTAssertEqual(
      refusal(station: NetworkHardwareAddress(1, 0, 0, 0, 0, 1)),
      .nonStationHardwareAddress(NetworkHardwareAddress(1, 0, 0, 0, 0, 1)))
    XCTAssertEqual(refusal(minimum: 67), .transmissionUnitBelowMinimum(67))
    XCTAssertEqual(
      refusal(minimum: 1501, maximum: 1500),
      .transmissionUnitRangeInverted(minimum: 1501, maximum: 1500))
    XCTAssertEqual(refusal(maximum: 65_536), .transmissionUnitAboveWireLimit(65_536))
    XCTAssertEqual(refusal(queues: 0), .noQueues)
  }

  func testUnknownOffloadBitsDoNotBecomeRegisteredCapability() {
    XCTAssertEqual(
      refusal(offloads: NetworkInterfaceOffloads(rawValue: 0x20)), .unknownOffloadBits(0x20))
    XCTAssertNil(
      NetworkInterfaceDescription(
        hardwareAddress: station, minimumTransmissionUnit: 68, maximumTransmissionUnit: 1500,
        queues: 1, offloads: NetworkInterfaceOffloads(rawValue: 0x20), reportsLink: false,
        wakeOnPattern: false))
  }

  func testMultiQueueRegistrationNeedsMatchingReceiveScalingEvidence() {
    XCTAssertEqual(refusal(queues: 2), .missingReceiveScaling)
    let wrong = NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 4)
    XCTAssertEqual(
      refusal(queues: 2, scaling: wrong), .receiveScalingQueueMismatch(described: 2, scaling: 4))
    let matching = NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 2)
    guard case .success = validate(queues: 2, scaling: matching)
    else { return XCTFail("matching receive-scaling registration was refused") }
  }
}
