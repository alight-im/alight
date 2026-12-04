import UsbTypeC
import XCTest

/// Power Delivery's objects, against the values the specification's field
/// tables give (USB PD 3.1 tables 6-9 to 6-25).
final class PowerDeliveryTests: XCTestCase {
  func testEachKindOfSupplyIsDecoded() {
    // 20 V at 5 A, from a source with unconstrained power and dual roles.
    let fixed: UInt32 = 1 << 29 | 1 << 27 | 1 << 25 | 400 << 10 | 500
    XCTAssertEqual(
      PowerDataObject(fixed),
      .fixed(
        millivolts: 20000, milliamperes: 5000,
        flags: [.dualRolePower, .unconstrainedPower, .dualRoleData]))
    XCTAssertEqual(PowerDataObject(fixed).maximumMilliwatts, 100_000)

    let battery: UInt32 = 1 << 30 | 240 << 20 | 100 << 10 | 80
    XCTAssertEqual(
      PowerDataObject(battery),
      .battery(minimumMillivolts: 5000, maximumMillivolts: 12000, milliwatts: 20000))

    let variable: UInt32 = 2 << 30 | 300 << 20 | 180 << 10 | 225
    XCTAssertEqual(
      PowerDataObject(variable),
      .variable(minimumMillivolts: 9000, maximumMillivolts: 15000, milliamperes: 2250))

    let programmable: UInt32 = 3 << 30 | 110 << 17 | 33 << 8 | 60
    XCTAssertEqual(
      PowerDataObject(programmable),
      .programmable(minimumMillivolts: 3300, maximumMillivolts: 11000, milliamperes: 3000))

    let adjustable: UInt32 = 3 << 30 | 1 << 28 | 480 << 17 | 150 << 8 | 240
    XCTAssertEqual(
      PowerDataObject(adjustable),
      .adjustable(minimumMillivolts: 15000, maximumMillivolts: 48000, milliwatts: 240_000))

    let unknown: UInt32 = 3 << 30 | 3 << 28 | 5
    XCTAssertEqual(PowerDataObject(unknown), .other(unknown))
  }

  func testARequestIsReadAgainstTheOfferItNames() {
    let offers = [
      PowerDataObject(100 << 10 | 300), PowerDataObject(1 << 30 | 240 << 20 | 100 << 10 | 80),
      PowerDataObject(3 << 30 | 110 << 17 | 33 << 8 | 60),
      PowerDataObject(3 << 30 | 1 << 28 | 480 << 17 | 150 << 8 | 240),
    ]
    XCTAssertEqual(
      powerContract(request: 1 << 28 | 200 << 10 | 200, offers: offers),
      PowerContract(millivolts: 5000, milliamperes: 2000))
    // With the mismatch bit: the sink wanted more than was offered.
    XCTAssertEqual(
      powerContract(request: 1 << 28 | 1 << 26 | 300 << 10 | 300, offers: offers),
      PowerContract(millivolts: 5000, milliamperes: 3000, mismatch: true))
    // A battery supply is asked for power; the current follows from its
    // highest voltage.
    let battery = powerContract(request: 2 << 28 | 48 << 10 | 48, offers: offers)
    XCTAssertEqual(battery?.millivolts, 12000)
    XCTAssertEqual(battery?.milliwatts, 12000)
    // A programmable supply is asked for a voltage in 20 mV and a current
    // in 50 mA steps.
    XCTAssertEqual(
      powerContract(request: 3 << 28 | 450 << 9 | 40, offers: offers),
      PowerContract(millivolts: 9000, milliamperes: 2000))
    // An adjustable one for a voltage in 25 mV steps.
    XCTAssertEqual(
      powerContract(request: 4 << 28 | 1120 << 9 | 100, offers: offers),
      PowerContract(millivolts: 28000, milliamperes: 5000))
    // A request for an offer that was never made says nothing.
    XCTAssertNil(powerContract(request: 5 << 28 | 100 << 10, offers: offers))
    XCTAssertNil(powerContract(request: 100 << 10, offers: offers))
    XCTAssertNil(powerContract(request: 1 << 28, offers: []))
  }

  func testNoWordTrapsTheDecoder() {
    var word: UInt32 = 1
    for _ in 0..<200_000 {
      word = word &* 1_664_525 &+ 1_013_904_223
      let object = PowerDataObject(word)
      _ = object.maximumMilliwatts
      _ = powerContract(request: word, offers: [object, PowerDataObject(~word)])
    }
  }
}
