import XCTest
@testable import MacHIDCapture

final class KeyboardLEDTests: XCTestCase {
  func testBootKeyboardBitmapMapsToStandardLEDUsages() {
    for bit in UInt8(0)..<5 {
      XCTAssertEqual(HIDKeyboardLEDs.usage(forReportBit: bit), UInt32(bit + 1))
    }
    XCTAssertNil(HIDKeyboardLEDs.usage(forReportBit: 5))

    let state: UInt8 = 0b1_0101
    XCTAssertEqual(HIDKeyboardLEDs.outputValue(for: 1, in: state), 1)
    XCTAssertEqual(HIDKeyboardLEDs.outputValue(for: 2, in: state), 0)
    XCTAssertEqual(HIDKeyboardLEDs.outputValue(for: 3, in: state), 1)
    XCTAssertEqual(HIDKeyboardLEDs.outputValue(for: 4, in: state), 0)
    XCTAssertEqual(HIDKeyboardLEDs.outputValue(for: 5, in: state), 1)
  }

  func testOnlyWritableLEDPageElementsAreControlled() {
    for type in [kIOHIDElementTypeOutput, kIOHIDElementTypeFeature] {
      XCTAssertTrue(HIDKeyboardLEDs.isWritableLED(type: type, usagePage: 0x08, usage: 1))
      XCTAssertTrue(HIDKeyboardLEDs.isWritableLED(type: type, usagePage: 0x08, usage: 5))
    }
    XCTAssertFalse(HIDKeyboardLEDs.isWritableLED(type: kIOHIDElementTypeInput_Misc, usagePage: 0x08, usage: 2))
    XCTAssertFalse(HIDKeyboardLEDs.isWritableLED(type: kIOHIDElementTypeOutput, usagePage: 0x07, usage: 2))
    XCTAssertFalse(HIDKeyboardLEDs.isWritableLED(type: kIOHIDElementTypeOutput, usagePage: 0x08, usage: 0))
    XCTAssertFalse(HIDKeyboardLEDs.isWritableLED(type: kIOHIDElementTypeOutput, usagePage: 0x08, usage: 6))
  }
}
