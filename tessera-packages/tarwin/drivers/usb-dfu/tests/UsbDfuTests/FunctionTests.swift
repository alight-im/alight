import TarwinDeviceKit
import UsbDfu
import UsbDfuSimulation
import UsbHost
import UsbSimulation
import XCTest

/// What the driver reads from the descriptors of real enumerations.
final class FunctionTests: XCTestCase {
  private func enumerate(_ options: SimulatedDfuDevice.Options) throws
    -> (SimulatedDfuDevice, UsbDeviceInfo)
  {
    let device = SimulatedDfuDevice(options)
    let bus = try SimulatedBus { $0.attach(device, port: 1) }
    return (device, try XCTUnwrap(bus.device(port: 1)))
  }

  func testTheRuntimeInterfaceIsFoundBesideTheOthers() throws {
    var options = SimulatedDfuDevice.Options()
    options.detachTimeoutMilliseconds = 1234
    options.transferBytes = 2048
    options.willDetach = true
    options.canUpload = false
    let (_, info) = try enumerate(options)
    let found = UsbDfuFunction.functions(
      configuration: info.configuration, descriptors: info.configurationBytes)
    XCTAssertEqual(found.count, 1)
    let function = try XCTUnwrap(found.first)
    XCTAssertEqual(function.interface, 1)
    XCTAssertEqual(function.mode, .runtime)
    XCTAssertEqual(function.detachTimeoutMilliseconds, 1234)
    XCTAssertEqual(function.transferBytes, 2048)
    XCTAssertTrue(function.willDetach)
    XCTAssertTrue(function.canDownload)
    XCTAssertFalse(function.canUpload)
    XCTAssertFalse(function.manifestationTolerant)
    // The vendor interface beside it is none.
    XCTAssertNil(
      UsbDfuFunction(
        configuration: info.configuration, descriptors: info.configurationBytes, interface: 0))
  }

  func testTheUpgradeInterfaceHasASettingPerMemory() throws {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    options.targets = 4
    options.manifestationTolerant = true
    let (_, info) = try enumerate(options)
    let function = try XCTUnwrap(
      UsbDfuFunction(
        configuration: info.configuration, descriptors: info.configurationBytes, interface: 0))
    XCTAssertEqual(function.mode, .upgrade)
    XCTAssertEqual(function.settings, [0, 1, 2, 3])
    XCTAssertTrue(function.manifestationTolerant)
    XCTAssertEqual(function.version, 0x0110)
  }

  /// The descriptor of DFU 1.0 has no version field.
  func testTheShortFunctionalDescriptorIsRead() throws {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    options.shortDescriptor = true
    let (_, info) = try enumerate(options)
    let function = try XCTUnwrap(
      UsbDfuFunction(
        configuration: info.configuration, descriptors: info.configurationBytes, interface: 0))
    XCTAssertEqual(function.transferBytes, 1024)
    XCTAssertEqual(function.version, 0x0100)
  }

  func testDescriptorsThatAreNotADfuInterfaceGiveNone() throws {
    var options = SimulatedDfuDevice.Options()
    options.startsInUpgradeMode = true
    let (_, info) = try enumerate(options)
    // Without its functional descriptor the interface cannot be driven.
    var bytes = info.configurationBytes
    let at = try XCTUnwrap(bytes.indices.first { bytes[$0] == 9 && bytes[$0 + 1] == 0x21 })
    bytes[at + 1] = 0x22
    XCTAssertNil(
      UsbDfuFunction(configuration: info.configuration, descriptors: bytes, interface: 0))
    // A transfer size of nothing moves nothing.
    bytes = info.configurationBytes
    bytes[at + 5] = 0
    bytes[at + 6] = 0
    XCTAssertNil(
      UsbDfuFunction(configuration: info.configuration, descriptors: bytes, interface: 0))
    // Truncated or malformed descriptors are read as far as they hold.
    for cut in 0..<info.configurationBytes.count {
      _ = UsbDfuFunction(
        configuration: info.configuration, descriptors: Array(info.configurationBytes[..<cut]),
        interface: 0)
    }
    XCTAssertNil(
      UsbDfuFunction(configuration: info.configuration, descriptors: [0, 0, 0], interface: 0))
  }

  func testStatusAnswersAreRead() {
    XCTAssertNil(UsbDfuStatus([0, 1, 2, 3, 4]))
    let status = UsbDfuStatus([7, 0x10, 0x20, 0x30, 4, 0])
    XCTAssertEqual(status?.status, 7)
    XCTAssertEqual(status?.pollMilliseconds, 0x302010)
    XCTAssertEqual(status?.state, .downloadBusy)
    XCTAssertNil(UsbDfuStatus([0, 0, 0, 0, 99, 0])?.state)
  }
}
