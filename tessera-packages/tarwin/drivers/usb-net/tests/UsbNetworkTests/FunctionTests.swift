import TarwinDeviceKit
import UsbHost
import UsbNetwork
import UsbNetworkSimulation
import XCTest

final class FunctionTests: XCTestCase {
  func testNetworkControlFunctionIsFoundFromItsDescriptors() throws {
    let rig = try Rig()
    let function = rig.function
    XCTAssertEqual(function.model, .networkControl)
    XCTAssertEqual(function.interfaces, [0, 1])
    XCTAssertEqual(function.idleSetting, 0)
    XCTAssertEqual(function.dataSetting, 1)
    XCTAssertEqual(function.notification?.address, 0x81)
    XCTAssertEqual(function.bulkIn.address, 0x82)
    XCTAssertEqual(function.bulkOut.address, 0x02)
    XCTAssertEqual(function.maxSegmentBytes, rig.adapter.options.maxSegmentBytes)
    XCTAssertEqual(function.multicastFilters, rig.adapter.options.multicastFilters)
    XCTAssertEqual(function.capabilities, rig.adapter.options.capabilities)
  }

  func testEthernetControlFunctionWithOneSettingAndNoNotifications() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.model = .ethernetControl
    options.idleSetting = false
    options.notifies = false
    let rig = try Rig(options)
    XCTAssertEqual(rig.function.model, .ethernetControl)
    XCTAssertNil(rig.function.idleSetting)
    XCTAssertEqual(rig.function.dataSetting, 0)
    XCTAssertNil(rig.function.notification)
  }

  /// Descriptors that leave out what the class requires, or are cut short,
  /// describe no function.
  func testIncompleteDescriptorsDescribeNoFunction() throws {
    let rig = try Rig()
    let bytes = rig.info.configurationBytes
    let configuration = rig.info.configuration
    func functions(_ changed: [UInt8]) -> Int {
      UsbNetworkFunction.functions(configuration: configuration, bytes: changed).count
    }
    XCTAssertEqual(functions(bytes), 1)
    // Walk the descriptors and take out each class-specific one in turn.
    var offset = 0
    var removed: [UInt8: Int] = [:]
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      if bytes[offset + 1] == 0x24 {
        var without = bytes
        without.removeSubrange(offset..<offset + size)
        removed[bytes[offset + 2]] = functions(without)
      }
      offset += size
    }
    XCTAssertEqual(removed[0x06], 0)  // Union
    XCTAssertEqual(removed[0x0f], 0)  // Ethernet Networking
    XCTAssertEqual(removed[0x1a], 0)  // NCM
    XCTAssertEqual(removed[0x00], 1)  // the Header is not needed to run it
    for cut in 1..<bytes.count where functions(Array(bytes.prefix(cut))) != 0 {
      // Whatever is left has to hold all three descriptors whole.
      XCTAssertGreaterThanOrEqual(cut, 9 + 9 + 5 + 5 + 13 + 6)
    }
    XCTAssertEqual(functions([]), 0)
    // An interface of another class is not a communication interface.
    XCTAssertNil(UsbNetworkFunction(configuration: configuration, bytes: bytes, controlInterface: 1))
  }

  func testHardwareAddressComesFromTwelveHexDigits() {
    func descriptor(_ text: String) -> [UInt8] {
      var out: [UInt8] = [0, 3]
      for unit in text.utf16 { out += [UInt8(unit & 0xff), UInt8(unit >> 8)] }
      out[0] = UInt8(out.count)
      return out
    }
    XCTAssertEqual(
      usbNetworkAddress(stringDescriptor: descriptor("0A1b2C3d4E5f")),
      [0x0a, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f])
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("0A1B2C3D4E5")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("0A1B2C3D4E5F0")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("0A1B2C3D4E5G")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("0A:1B:2C:3D:")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("000000000000")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("01005E000001")))  // a group
    XCTAssertNil(usbNetworkAddress(stringDescriptor: descriptor("0A1B2C3D4E\u{ff15}F")))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: []))
    XCTAssertNil(usbNetworkAddress(stringDescriptor: Array(descriptor("0A1B2C3D4E5F").dropLast())))
  }

  func testManifestMatchesBothModelsAndNothingElse() {
    let entry = UsbNetworkDriver.manifestEntry
    func matches(_ subclass: UInt64, class code: UInt64 = 2) -> Bool {
      entry.matchDictionaries.contains {
        $0.matches(["usb.interfaceClass": .u64(code), "usb.interfaceSubclass": .u64(subclass)])
      }
    }
    XCTAssertTrue(matches(0x06))
    XCTAssertTrue(matches(0x0d))
    XCTAssertFalse(matches(0x02))  // a modem
    XCTAssertFalse(matches(0x06, class: 0x0a))
  }
}
