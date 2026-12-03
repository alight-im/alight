import UsbHost
import XCTest

/// Which interfaces the driver of one interface may reach.
final class FunctionScopeTests: XCTestCase {
  private func interface(_ number: UInt8, class code: UInt8 = 0xff) -> [UInt8] {
    [9, 4, number, 0, 0, code, 0, 0, 0]
  }
  private let header: [UInt8] = [9, 2, 0, 0, 4, 1, 0, 0x80, 50]

  func testUnionDescriptorGivesTheControlInterfaceItsDataInterfaces() {
    let bytes =
      header + interface(0, class: 2) + [5, 0x24, 0x00, 0x20, 0x01] + [6, 0x24, 0x06, 0, 1, 2]
      + interface(1, class: 0x0a) + interface(2, class: 0x0a) + interface(3, class: 3)
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 0), [0, 1, 2])
    // The governed interfaces lead nothing, and the unrelated one is alone.
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 1), [1])
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 3), [3])
  }

  func testAssociationGivesItsFirstInterfaceTheRange() {
    let bytes =
      header + interface(0) + [8, 0x0b, 1, 2, 0x0e, 3, 0, 0] + interface(1, class: 0x0e)
      + interface(2, class: 0x0e) + interface(3)
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 1), [1, 2])
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 2), [2])
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 0), [0])
  }

  /// A device cannot talk its driver into interfaces it does not have, nor
  /// one interface into another's function.
  func testDescriptorsThatClaimTooMuchAddNothing() {
    // A Union that names a missing interface, and one whose control
    // interface is not the interface it sits under.
    let bytes =
      header + interface(0, class: 2) + [5, 0x24, 0x06, 0, 9] + interface(1, class: 2)
      + [5, 0x24, 0x06, 0, 2] + interface(2, class: 0x0a)
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 0), [0])
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: bytes, interface: 1), [1])
    // An association running past the interfaces there are.
    let wide = header + [8, 0x0b, 0, 200, 2, 0, 0, 0] + interface(0) + interface(1)
    XCTAssertEqual(usbFunctionInterfaces(configurationBytes: wide, interface: 0), [0, 1])
    // Cut short anywhere, the answer still holds the interface asked about.
    for cut in 0..<bytes.count {
      XCTAssertTrue(
        usbFunctionInterfaces(configurationBytes: Array(bytes.prefix(cut)), interface: 0)
          .contains(0))
    }
  }
}
