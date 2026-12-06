import DesignWareI2C
import DesignWareI2CSimulation
import I2CBus
import TarwinDeviceKit
import XCTest

/// The bus master against the register-level model of the controller.
final class MasterTests: XCTestCase {
  private func check(
    _ rig: inout Rig, write: [UInt8], read: Int, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    rig.memory.forgetEvents()
    let before = rig.memory.bytes
    let answer = try rig.transfer(write, read).get()
    XCTAssertEqual(answer.count, read, file: file, line: line)
    XCTAssertEqual(
      rig.memory.events, expectedEvents(write: write, read: answer), file: file, line: line)
    if read > 0, write.count == 1 {
      let start = Int(write[0])
      XCTAssertEqual(
        answer, (0..<read).map { before[(start + $0) % before.count] }, file: file, line: line)
    }
    XCTAssertEqual(rig.model.findings, [], file: file, line: line)
  }

  func testWriteReadAndCombinedTransactionsReachTheDevice() throws {
    for interruptDriven in [true, false] {
      var rig = try Rig(interruptDriven: interruptDriven)
      try check(&rig, write: [0x10, 1, 2, 3], read: 0)
      XCTAssertEqual(Array(rig.memory.bytes[0x10..<0x13]), [1, 2, 3])
      try check(&rig, write: [0x10], read: 3)
      try check(&rig, write: [], read: 5)
      try check(&rig, write: [0x20], read: 1)
      try check(&rig, write: [0x7f], read: 0)
      XCTAssertEqual(rig.master.counters.transactions, 5)
    }
  }

  func testTransactionsLongerThanTheFIFOsArriveWhole() throws {
    let depths = [(2, 2), (8, 4), (4, 16), (16, 16), (64, 256), (256, 64)]
    for (transmit, receive) in depths {
      for interruptDriven in [true, false] {
        var rig = try Rig(
          {
            $0.transmitDepth = transmit
            $0.receiveDepth = receive
          }, interruptDriven: interruptDriven)
        XCTAssertEqual(rig.master.transmitDepth, transmit)
        XCTAssertEqual(rig.master.receiveDepth, receive)
        let payload = (0..<700).map { UInt8(truncatingIfNeeded: $0 &* 13) }
        try check(&rig, write: [0] + payload, read: 0)
        try check(&rig, write: [0], read: 700)
        try check(&rig, write: [5] + payload, read: 900)
        try check(&rig, write: [], read: I2CLimits.readBytes)
        try check(&rig, write: [UInt8](repeating: 9, count: I2CLimits.writeBytes), read: 1)
      }
    }
  }

  func testRandomTransactionsMatchTheDevice() throws {
    var random = Lehmer(state: 0x1234_5678)
    for round in 0..<12 {
      var rig = try Rig(
        {
          $0.transmitDepth = [2, 3, 8, 32, 64][round % 5]
          $0.receiveDepth = [2, 5, 16, 32, 7][round % 5]
        }, interruptDriven: round % 2 == 0)
      for _ in 0..<40 {
        let writeCount = Int.random(in: 0...70, using: &random)
        let readCount = Int.random(in: (writeCount == 0 ? 1 : 0)...90, using: &random)
        let write = (0..<writeCount).map { _ in UInt8.random(in: 0...255, using: &random) }
        try check(&rig, write: write, read: readCount)
      }
    }
  }

  func testTransactionOutsideTheLimitsIsRefusedWithoutTouchingTheBus() throws {
    var rig = try Rig()
    let before = rig.model.bytesOnWire
    for (write, read) in [
      ([UInt8](), 0), ([UInt8](repeating: 0, count: I2CLimits.writeBytes + 1), 0),
      ([1], I2CLimits.readBytes + 1), ([1], -1),
    ] {
      guard case .failure(.invalidRequest) = rig.transfer(write, read) else {
        return XCTFail("\(write.count)/\(read) was not refused")
      }
    }
    XCTAssertEqual(rig.model.bytesOnWire, before)
    XCTAssertEqual(rig.memory.events, [])
  }

  func testTenBitAddressReachesOnlyTheTenBitDevice() throws {
    var rig = try Rig(target: I2CTarget(address: 0x2a5, tenBit: true, hertz: 400_000)!)
    let other = SimulatedI2CMemory()
    rig.model.attach(other, address: 0x25, hertz: 400_000)
    try check(&rig, write: [3, 9], read: 0)
    try check(&rig, write: [3], read: 2)
    XCTAssertEqual(other.events, [])
    // And a seven-bit address is a different device on the same bus.
    let seven = I2CTarget(address: 0x25, hertz: 400_000)!
    XCTAssertEqual(try rig.master.transfer(to: seven, write: [4], readLength: 1).get().count, 1)
    XCTAssertEqual(other.events, expectedEvents(write: [4], read: [other.bytes[4]]))
    XCTAssertEqual(rig.model.findings, [])
  }

  func testAddressesTheBusCannotCarryAreNotTargets() {
    XCTAssertNil(I2CTarget(address: 0x80, hertz: 100_000))
    XCTAssertNil(I2CTarget(address: 0x400, tenBit: true, hertz: 100_000))
    XCTAssertNil(I2CTarget(address: 0x10, hertz: 0))
    XCTAssertNotNil(I2CTarget(address: 0x3ff, tenBit: true, hertz: 100_000))
  }

  func testEachDeviceIsClockedNoFasterThanItTakes() throws {
    var rig = try Rig(timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 1_000_000))
    let slow = SimulatedI2CMemory()
    let quick = SimulatedI2CMemory()
    rig.model.attach(slow, address: 0x50, hertz: 100_000)
    rig.model.attach(quick, address: 0x51, hertz: 1_000_000)
    let targets = [
      (I2CTarget(address: 0x50, hertz: 100_000)!, slow), (rig.target, rig.memory),
      (I2CTarget(address: 0x51, hertz: 1_000_000)!, quick),
    ]
    var rates: [UInt64] = []
    // Back and forth, so every change of speed is made both ways.
    for index in [0, 1, 2, 1, 0, 2, 0] {
      let (target, memory) = targets[index]
      memory.forgetEvents()
      let answer = try rig.master.transfer(to: target, write: [1], readLength: 4).get()
      XCTAssertEqual(memory.events, expectedEvents(write: [1], read: answer))
      XCTAssertLessThanOrEqual(rig.model.clockHertz, UInt64(target.hertz))
      rates.append(rig.model.clockHertz)
    }
    XCTAssertLessThan(rates[0], rates[1])
    XCTAssertLessThan(rates[1], rates[2])
    XCTAssertEqual(rates[0], rates[4])
    XCTAssertEqual(rig.model.findings, [])
  }

  func testBusRateFromFirmwareCapsFasterDevices() throws {
    var rig = try Rig(timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 100_000))
    try check(&rig, write: [1], read: 2)
    XCTAssertLessThanOrEqual(rig.model.clockHertz, 100_000)
  }

  func testHighSpeedTransactionCarriesOneMasterCodeThenUsesHighSpeed() throws {
    let target = I2CTarget(address: 0x2c, hertz: 3_400_000)!
    var rig = try Rig(
      { $0.highSpeedCapable = true },
      timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 3_400_000),
      target: target)
    let bytesBefore = rig.model.bytesOnWire
    try check(&rig, write: [0x10], read: 4)
    XCTAssertEqual(rig.model.controlSpeedMode, 3)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 1)
    // Each directed phase carries its target address. The extra byte over
    // the two addresses, one written byte and four read bytes is the
    // high-speed master code; the repeated start does not carry another.
    XCTAssertEqual(rig.model.bytesOnWire - bytesBefore, 8)
    XCTAssertGreaterThan(rig.model.clockHertz, 1_000_000)
    XCTAssertLessThanOrEqual(rig.model.clockHertz, 3_400_000)

    // A second transaction needs the prefix again, and switching back to a
    // fast device restores the fast-mode control encoding.
    let secondBytes = rig.model.bytesOnWire
    try check(&rig, write: [0x11], read: 1)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 2)
    XCTAssertEqual(rig.model.bytesOnWire - secondBytes, 5)
    let fastTarget = I2CTarget(address: 0x2d, hertz: 400_000)!
    let fastMemory = SimulatedI2CMemory()
    rig.model.attach(fastMemory, address: fastTarget.address, hertz: fastTarget.hertz)
    _ = try rig.master.transfer(to: fastTarget, write: [0], readLength: 1).get()
    XCTAssertEqual(rig.model.controlSpeedMode, 2)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 2)
    XCTAssertEqual(rig.model.findings, [])
  }

  func testHighSpeedIsNotInventedOnAControllerBuiltWithoutIt() throws {
    let target = I2CTarget(address: 0x2c, hertz: 3_400_000)!
    var rig = try Rig(
      timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 3_400_000),
      target: target)
    try check(&rig, write: [1], read: 2)
    XCTAssertEqual(rig.model.controlSpeedMode, 2)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 0)
    XCTAssertLessThanOrEqual(rig.model.clockHertz, 1_000_000)
  }

  func testHighSpeedWithoutFastMasterCodeTimingIsRefusedBeforeTheWire() throws {
    let counts = DesignWareSCLCounts(high: 20, low: 40)
    let target = I2CTarget(address: 0x2c, hertz: 3_400_000)!
    var rig = try Rig(
      { $0.highSpeedCapable = true },
      timing: DesignWareI2CTiming(counts: [.highSpeed: counts], busHertz: 3_400_000),
      target: target)
    let wire = rig.model.bytesOnWire
    guard case .failure(.unsupported) = rig.transfer([1], 1) else {
      return XCTFail("high-speed data without master-code timing was admitted")
    }
    XCTAssertEqual(rig.model.bytesOnWire, wire)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 0)
    XCTAssertEqual(rig.memory.events, [])
  }

  func testHighSpeedCountsForAControllerWithoutTheModeAreContradictory() {
    do throws(DriverError) {
      _ = try Rig(
        timing: DesignWareI2CTiming(
          counts: [.highSpeed: DesignWareSCLCounts(high: 20, low: 40)], busHertz: 3_400_000))
      XCTFail("high-speed firmware timing widened the controller by itself")
    } catch {
      guard case .invalidRequest = error else { return XCTFail("\(error)") }
    }
  }

  func testFirmwareHighSpeedCountsWinOverComputedOnes() throws {
    let target = I2CTarget(address: 0x2c, hertz: 3_400_000)!
    let given = DesignWareSCLCounts(high: 300, low: 500)
    var rig = try Rig(
      { $0.highSpeedCapable = true },
      timing: DesignWareI2CTiming(
        inputClockHertz: 100_000_000, counts: [.highSpeed: given], busHertz: 3_400_000),
      target: target)
    try check(&rig, write: [1], read: 2)
    let givenRate = rig.model.clockHertz

    var computed = try Rig(
      { $0.highSpeedCapable = true },
      timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 3_400_000),
      target: target)
    try check(&computed, write: [1], read: 2)
    XCTAssertLessThan(givenRate, computed.model.clockHertz)
    XCTAssertEqual(rig.model.highSpeedMasterCodes, 1)
  }

  func testRateBelowStandardModeIsMetWhenTheClockIsKnown() throws {
    let target = I2CTarget(address: 0x2c, hertz: 20_000)!
    var rig = try Rig(target: target)
    try check(&rig, write: [1], read: 2)
    XCTAssertLessThanOrEqual(rig.model.clockHertz, 20_000)

    // Without the clock's rate nothing says what counts make 20 kHz.
    var blind = try Rig(
      { $0.presetStandard = (400, 470) }, timing: DesignWareI2CTiming(), target: target)
    guard case .failure(.unsupported) = blind.transfer([1], 1) else {
      return XCTFail("a rate nobody can work out was accepted")
    }
    XCTAssertEqual(blind.memory.events, [])
  }

  func testTimingIsLegalForEveryInputClock() throws {
    let clocks: [UInt32] = [
      1_000_000, 4_000_000, 12_000_000, 19_200_000, 32_000_000, 48_000_000, 100_000_000,
      120_000_000, 133_000_000, 216_000_000, 250_000_000,
    ]
    for clock in clocks {
      for speed in I2CSpeed.allCases {
        for spike in [UInt32(1), 5, 12] {
          let target = I2CTarget(address: 0x2c, hertz: speed.hertz)!
          var rig = try Rig(
            {
              $0.inputClockHertz = clock
              $0.spikeLength = spike
              $0.highSpeedSpikeLength = spike
              $0.highSpeedCapable = true
            }, timing: DesignWareI2CTiming(inputClockHertz: clock, busHertz: 3_400_000),
            target: target)
          try check(&rig, write: [1], read: 2)
          XCTAssertLessThanOrEqual(rig.model.clockHertz, UInt64(speed.hertz), "\(clock) \(speed)")
          if clock >= 48_000_000, spike <= 5 {
            if speed == .highSpeed {
              // High-speed mode's smallest legal counts make its nominal
              // rate unreachable on a slow input clock, but it still clocks
              // faster than Fast-mode Plus where the input clock allows one.
              XCTAssertGreaterThan(rig.model.clockHertz, 1_000_000, "\(clock) \(speed)")
            } else {
              // A clock that can make the rate gets close to it.
              XCTAssertGreaterThan(
                rig.model.clockHertz * 4, UInt64(speed.hertz) * 3, "\(clock) \(speed)")
            }
          }
        }
      }
    }
  }

  func testFirmwareCountsWinOverComputedOnes() throws {
    // Counts that make a slower bus than the clock alone would.
    let counts = DesignWareSCLCounts(high: 300, low: 500)
    var rig = try Rig(
      timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, counts: [.fast: counts]))
    try check(&rig, write: [1], read: 2)
    let given = rig.model.clockHertz
    var plain = try Rig()
    try check(&plain, write: [1], read: 2)
    XCTAssertLessThan(given, plain.model.clockHertz)
  }

  func testCountsLeftInTheRegistersServeWhenFirmwareSaysNothing() throws {
    var rig = try Rig(
      {
        $0.presetStandard = (400, 470)
        $0.presetFast = (100, 150)
      }, timing: DesignWareI2CTiming())
    try check(&rig, write: [1], read: 2)
    XCTAssertEqual(rig.master.fastestSpeed, .fast)

    // With nothing at all there is no legal way to clock the bus.
    do throws(DriverError) {
      _ = try Rig(timing: DesignWareI2CTiming())
      XCTFail("a controller without timing came up")
    } catch {
      guard case .unsupported = error else { return XCTFail("\(error)") }
    }
  }

  func testFirmwareCountOfZeroIsRefused() {
    do throws(DriverError) {
      _ = try Rig(
        timing: DesignWareI2CTiming(
          inputClockHertz: 100_000_000,
          counts: [.fast: DesignWareSCLCounts(high: 0, low: 130)]))
      XCTFail("a count of zero was accepted")
    } catch {
      guard case .invalidRequest = error else { return XCTFail("\(error)") }
    }
  }

  func testStandardModeControllerNeverRunsFaster() throws {
    var rig = try Rig({ $0.fastCapable = false })
    XCTAssertEqual(rig.master.fastestSpeed, .standard)
    try check(&rig, write: [1], read: 2)
    XCTAssertLessThanOrEqual(rig.model.clockHertz, 100_000)
  }

  func testControllerWithoutParameterRegisterIsMeasured() throws {
    var rig = try Rig({
      $0.hasParameters = false
      $0.transmitDepth = 24
      $0.receiveDepth = 12
    })
    XCTAssertEqual(rig.master.transmitDepth, 24)
    XCTAssertEqual(rig.master.receiveDepth, 12)
    try check(&rig, write: [0] + [UInt8](repeating: 7, count: 100), read: 100)
  }

  func testDataHoldFromFirmwareIsProgrammedWhereTheControllerHasIt() throws {
    var timing = DesignWareI2CTiming(inputClockHertz: 100_000_000)
    timing.dataHold = 0x1c
    let rig = try Rig(timing: timing)
    XCTAssertEqual(rig.model.dataHold, 0x1c)
    let old = try Rig({ $0.version = 0x3130_302a }, timing: timing)
    XCTAssertNotEqual(old.model.dataHold, 0x1c)
    XCTAssertEqual(old.model.findings, [])
  }

  func testControllerBehindIntelWrapperIsTakenOutOfReset() throws {
    var rig = try Rig(lpssWrapper: true)
    try check(&rig, write: [1, 2], read: 0)
    try check(&rig, write: [1], read: 1)
  }

  func testBlockThatIsNotTheControllerIsRefused() {
    // Held in reset, the block answers zero where its type should be.
    do throws(DriverError) {
      _ = try Rig({ $0.lpssWrapper = true }, lpssWrapper: false)
      XCTFail("a block that does not identify itself came up")
    } catch {
      XCTAssertEqual(error, .deviceNotResponding)
    }
  }

  func testEveryInterruptDeliveryIsCompleted() throws {
    var rig = try Rig({
      $0.transmitDepth = 4
      $0.receiveDepth = 4
    })
    try check(&rig, write: [0] + [UInt8](repeating: 1, count: 60), read: 60)
    XCTAssertGreaterThan(rig.clock.deliveries, 0)
    XCTAssertEqual(rig.clock.handled, rig.clock.deliveries)
    XCTAssertFalse(rig.model.interruptAsserted)
  }

  func testQuiesceLeavesTheControllerOffAndRestoreBringsItBack() throws {
    var rig = try Rig()
    try check(&rig, write: [1], read: 2)
    XCTAssertTrue(rig.model.enabled)
    try rig.master.quiesce().get()
    XCTAssertFalse(rig.model.enabled)
    XCTAssertFalse(rig.model.interruptAsserted)
    rig.model.powerCycle()
    try rig.master.restore().get()
    try check(&rig, write: [1, 5], read: 0)
    try check(&rig, write: [1], read: 1)
  }

  // MARK: Cost

  private func accesses(_ rig: inout Rig, write: [UInt8], read: Int) throws -> Int {
    let before = rig.model.accesses
    _ = try rig.transfer(write, read).get()
    return rig.model.accesses - before
  }

  func testHighSpeedTransactionCostStaysFlat() throws {
    let target = I2CTarget(address: 0x2c, hertz: 3_400_000)!
    var rig = try Rig(
      { $0.highSpeedCapable = true },
      timing: DesignWareI2CTiming(inputClockHertz: 100_000_000, busHertz: 3_400_000),
      target: target)
    _ = try accesses(&rig, write: [0], read: 8)
    let early = try accesses(&rig, write: [0], read: 8)
    for index in 0..<2000 {
      _ = try rig.transfer([UInt8(truncatingIfNeeded: index)], 8).get()
    }
    let late = try accesses(&rig, write: [0], read: 8)
    XCTAssertEqual(late, early)
    XCTAssertEqual(rig.model.findings, [])
  }

  func testTransactionCostStaysFlat() throws {
    var rig = try Rig()
    _ = try accesses(&rig, write: [0], read: 8)
    let early = try accesses(&rig, write: [0], read: 8)
    for index in 0..<5000 {
      _ = try rig.transfer([UInt8(truncatingIfNeeded: index)], 8).get()
    }
    let late = try accesses(&rig, write: [0], read: 8)
    XCTAssertEqual(late, early)

    // And a long transaction costs no more per byte than a short one.
    let short = try accesses(&rig, write: [0], read: 512)
    let long = try accesses(&rig, write: [0], read: I2CLimits.readBytes)
    XCTAssertLessThanOrEqual(long * 512, short * I2CLimits.readBytes * 5 / 4)
    XCTAssertEqual(rig.model.findings, [])
  }
}
