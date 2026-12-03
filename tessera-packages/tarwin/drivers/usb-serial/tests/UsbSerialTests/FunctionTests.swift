import TarwinDeviceKit
import UsbHost
import UsbSerial
import UsbSerialSimulation
import UsbSimulation
import XCTest

/// What the driver makes of a configuration descriptor.
final class FunctionTests: XCTestCase {
  private func described(_ options: SimulatedSerialAdapter.Options) throws -> (
    UsbConfigurationDescription, [UInt8]
  ) {
    let rig = try Rig(options)
    return (rig.info.configuration, rig.info.configurationBytes)
  }

  func testTheFunctionIsFoundFromEitherDescriptor() throws {
    for union in [true, false] {
      var options = SimulatedSerialAdapter.Options()
      options.union = union
      let (configuration, bytes) = try described(options)
      let functions = UsbSerialFunction.functions(configuration: configuration, bytes: bytes)
      XCTAssertEqual(functions.count, 1)
      let function = try XCTUnwrap(functions.first)
      XCTAssertEqual(function.interfaces, [0, 1])
      XCTAssertTrue(function.bulkIn.isInput)
      XCTAssertFalse(function.bulkOut.isInput)
      XCTAssertNotNil(function.notification)
      XCTAssertTrue(function.sendsBreak)
      // The data interface is not a function of its own.
      XCTAssertNil(
        UsbSerialFunction(configuration: configuration, bytes: bytes, controlInterface: 1))
    }
  }

  func testTheSettingWithTheBulkPairIsChosen() throws {
    var options = SimulatedSerialAdapter.Options()
    options.idleSetting = true
    options.notifies = false
    options.capabilities = 0b0010
    let (configuration, bytes) = try described(options)
    let function = try XCTUnwrap(
      UsbSerialFunction(configuration: configuration, bytes: bytes, controlInterface: 0))
    XCTAssertEqual(function.dataSetting, 1)
    XCTAssertNil(function.notification)
    XCTAssertFalse(function.sendsBreak)
  }

  func testDescriptorsThatDescribeNoFunctionAreRefused() throws {
    let (configuration, bytes) = try described(.init())
    XCTAssertNotNil(
      UsbSerialFunction(configuration: configuration, bytes: bytes, controlInterface: 0))
    // Without the class descriptors nothing names the data interface.
    var stripped: [UInt8] = []
    var offset = 0
    while offset + 2 <= bytes.count, bytes[offset] >= 2 {
      let end = min(bytes.count, offset + Int(bytes[offset]))
      if bytes[offset + 1] != 0x24 { stripped += bytes[offset..<end] }
      offset = end
    }
    XCTAssertNil(
      UsbSerialFunction(configuration: configuration, bytes: stripped, controlInterface: 0))
    // Truncated or corrupt descriptors never crash the walk.
    for cut in 0..<bytes.count {
      _ = UsbSerialFunction(
        configuration: configuration, bytes: Array(bytes[..<cut]), controlInterface: 0)
    }
    for index in bytes.indices {
      var corrupt = bytes
      corrupt[index] ^= 0xff
      _ = UsbSerialFunction(configuration: configuration, bytes: corrupt, controlInterface: 0)
    }
    // A union that names the communication interface as its own data
    // interface describes nothing.
    var selfish = bytes
    offset = 0
    while offset + 2 <= selfish.count, selfish[offset] >= 2 {
      if selfish[offset + 1] == 0x24, selfish[offset + 2] == 0x06 { selfish[offset + 4] = 0 }
      offset += Int(selfish[offset])
    }
    XCTAssertNil(
      UsbSerialFunction(configuration: configuration, bytes: selfish, controlInterface: 0))
  }

  func testTheManifestMatchesTheCommunicationInterfaceOnly() throws {
    let rig = try Rig()
    let entry = UsbSerialDriver.manifestEntry
    var matched: [UInt64] = []
    for interface in rig.info.interfaces {
      if entry.matchDictionaries.contains(where: { $0.matches(interface.properties) }),
        let number = interface.properties["usb.interfaceNumber"]?.numeric
      {
        matched.append(number)
      }
    }
    XCTAssertEqual(matched, [UInt64(rig.function.controlInterface)])
    XCTAssertTrue(entry.familiesOffered.contains("Serial"))
  }
}
