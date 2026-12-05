import TarwinDeviceKit
import UsbBluetooth
import UsbBluetoothSimulation
import XCTest

final class FunctionTests: XCTestCase {
  func testADeviceThatIsAControllerTakesCommandsAsADevice() throws {
    let rig = try Rig()
    XCTAssertEqual(rig.function.interface, rig.adapter.interface)
    XCTAssertEqual(rig.function.commandRecipient, .device)
    XCTAssertEqual(rig.function.events.transferType, .interrupt)
    XCTAssertTrue(rig.function.events.isInput)
    XCTAssertEqual(rig.function.dataIn.transferType, .bulk)
    XCTAssertTrue(rig.function.dataIn.isInput)
    XCTAssertEqual(rig.function.dataOut.transferType, .bulk)
    XCTAssertFalse(rig.function.dataOut.isInput)
    XCTAssertEqual(rig.function.interfaces, [rig.adapter.interface, rig.adapter.interface + 1])
  }

  func testAControllerInsideACompositeDeviceTakesCommandsOnItsInterface() throws {
    var options = SimulatedBluetoothController.Options()
    options.composite = true
    let rig = try Rig(options)
    XCTAssertEqual(rig.function.interface, rig.adapter.interface)
    XCTAssertEqual(rig.function.commandRecipient, .interface)
    // The interface in front of it is something else.
    XCTAssertNil(
      UsbBluetoothFunction(
        device: rig.info.descriptor, configuration: rig.info.configuration, interface: 0))
  }

  func testTheVoiceInterfaceIsNotAControllerOfItsOwn() throws {
    let rig = try Rig()
    XCTAssertNil(
      UsbBluetoothFunction(
        device: rig.info.descriptor, configuration: rig.info.configuration,
        interface: rig.adapter.interface + 1))
    XCTAssertNil(
      UsbBluetoothFunction(
        device: rig.info.descriptor, configuration: rig.info.configuration, interface: 9))
  }

  func testAControllerWithoutAVoiceInterfaceIsFound() throws {
    var options = SimulatedBluetoothController.Options()
    options.voice = false
    let rig = try Rig(options)
    XCTAssertEqual(rig.function.interface, rig.adapter.interface)
  }
}
