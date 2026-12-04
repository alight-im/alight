import XCTest
@testable import TVMMDevices

final class DeviceStateTests: XCTestCase {
  func testDriverInitializationSequenceReachesLiveState() throws {
    var device = VirtioDeviceState(offeredFeatures: VirtioFeature.ringEventIndex)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringEventIndex)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    XCTAssertTrue(device.live)
    XCTAssertEqual(device.acceptedFeatures, VirtioFeature.version1 | VirtioFeature.ringEventIndex)
  }

  func testUnofferedFeatureSelectionIsRejectedAndNotRemembered() throws {
    var device = VirtioDeviceState(offeredFeatures: 0)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
    XCTAssertEqual(device.acceptedFeatures, 0)
  }

  func testModernSelectionMustAcceptVersion1() throws {
    var device = VirtioDeviceState(offeredFeatures: VirtioFeature.ringEventIndex)
    XCTAssertThrowsError(try device.selectFeatures(VirtioFeature.ringEventIndex)) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .version1Required)
    }
  }

  func testStatusResetClearsDriverState() throws {
    var device = VirtioDeviceState(offeredFeatures: 0)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1)
    try device.writeStatus(0)
    XCTAssertEqual(device.status, [])
    XCTAssertEqual(device.acceptedFeatures, 0)
  }

  func testDriverMayWriteFailedButNotDeviceNeedsReset() throws {
    var device = VirtioDeviceState(offeredFeatures: 0)
    try device.writeStatus(VirtioDeviceStatus.failed.rawValue)
    XCTAssertTrue(device.failed)
    XCTAssertThrowsError(try device.writeStatus(VirtioDeviceStatus.deviceNeedsReset.rawValue)) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .invalidStatusWrite)
    }
  }

  func testFeatureSelectionCannotChangeAfterFeaturesOK() throws {
    var device = VirtioDeviceState(offeredFeatures: VirtioFeature.ringEventIndex)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    XCTAssertThrowsError(
      try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringEventIndex)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .deviceAlreadyLive)
    }
  }

  func testConfigurationGenerationWrapsAsTransportByte() {
    var device = VirtioDeviceState(offeredFeatures: 0)
    for _ in 0..<256 { device.configurationChanged() }
    XCTAssertEqual(device.configurationGeneration, 0)
    device.configurationChanged()
    XCTAssertEqual(device.configurationGeneration, 1)
  }
}
