import TarwinDeviceKit
import XCTest

final class DriverProcessModelTests: XCTestCase {
  private let usbHid = DriverIdentity(package: "com.tessera.usb-hid", driver: "UsbHid")

  func testPerDeviceModelLaunchesOneProcessPerNode() {
    var registry = DriverProcessRegistry()
    let one = registry.bind(usbHid, node: 1, model: .perDevice)
    let two = registry.bind(usbHid, node: 2, model: .perDevice)
    XCTAssertEqual(one?.key, .perDevice(usbHid, node: 1))
    XCTAssertEqual(two?.key, .perDevice(usbHid, node: 2))
    XCTAssertTrue(one?.launchNewProcess == true)
    XCTAssertTrue(two?.launchNewProcess == true)
    XCTAssertNotEqual(one?.key, two?.key)
    XCTAssertEqual(registry.members(of: one!.key), [1])
    XCTAssertEqual(registry.members(of: two!.key), [2])
  }

  func testSharedModelAttachesEveryNodeToOneProcessAndCrashFansOutToAll() {
    var registry = DriverProcessRegistry()
    let first = registry.bind(usbHid, node: 1, model: .shared)
    let second = registry.bind(usbHid, node: 2, model: .shared)
    let third = registry.bind(usbHid, node: 3, model: .shared)
    XCTAssertEqual(first?.key, .shared(usbHid))
    XCTAssertEqual(first?.key, second?.key)
    XCTAssertEqual(second?.key, third?.key)
    XCTAssertTrue(first?.launchNewProcess == true)
    XCTAssertFalse(second?.launchNewProcess == true)
    XCTAssertFalse(third?.launchNewProcess == true)
    // A crash of the shared process restarts all its nodes in deterministic
    // registry order; grants themselves remain per node.
    XCTAssertEqual(registry.members(of: .shared(usbHid)), [1, 2, 3])
  }

  func testSharedProcessStopsOnlyWhenItsLastNodeLeaves() {
    var registry = DriverProcessRegistry()
    _ = registry.bind(usbHid, node: 1, model: .shared)
    _ = registry.bind(usbHid, node: 2, model: .shared)
    XCTAssertEqual(registry.unbind(node: 1), .detach(.shared(usbHid)))
    XCTAssertEqual(registry.members(of: .shared(usbHid)), [2])
    XCTAssertEqual(registry.unbind(node: 2), .stopProcess(.shared(usbHid)))
    XCTAssertEqual(registry.members(of: .shared(usbHid)), [])
    XCTAssertEqual(registry.unbind(node: 2), .unknownNode)
  }

  func testNodeCannotBindTwiceWithoutUnbind() {
    var registry = DriverProcessRegistry()
    XCTAssertNotNil(registry.bind(usbHid, node: 1, model: .shared))
    XCTAssertNil(registry.bind(usbHid, node: 1, model: .perDevice))
    XCTAssertEqual(registry.process(for: 1), .shared(usbHid))
  }
}
