import PL022SPI
import PL022Simulation
import SPIBus
import Synchronization
import TarwinDeviceKit
import XCTest

/// The PL022 SPI controller against its independent register/peripheral
/// model. These tests observe wire order, full-duplex answers, validation
/// ordering and lifecycle refusal rather than merely register constants.
final class PL022Tests: XCTestCase {
  private func target(frameBits: UInt8 = 8, mode: SPIMode = .mode0, hertz: UInt32 = 1_000_000)
    -> SPITarget
  {
    SPITarget(chipSelect: 0, frameBits: frameBits, mode: mode, hertz: hertz)!
  }

  func testFullDuplexFramesAndWriteThenReadOrdering() {
    let peripheral = PL022ScriptedPeripheral(answers: [0x11, 0x22, 0x33, 0x44])
    let model = SimulatedPL022(peripheral: peripheral)
    let bus = PL022Bus(registers: model, inputHertz: 10_000_000)!

    let answer = bus.transfer(to: target(), outgoing: [0x9f], additionalReadFrames: 3)
    guard case .success(let frames) = answer else {
      return XCTFail("transfer failed: \(answer)")
    }
    XCTAssertEqual(frames, [0x11, 0x22, 0x33, 0x44])
    XCTAssertEqual(peripheral.received, [0x9f, 0, 0, 0])
    XCTAssertTrue(model.findings.isEmpty)
  }

  func testFrameWidthAndClockModeAreProgrammedPerTransaction() {
    let peripheral = PL022RecordingPeripheral(answer: 0x3fff)
    let model = SimulatedPL022(peripheral: peripheral)
    let bus = PL022Bus(registers: model, inputHertz: 24_000_000)!
    let wide = target(frameBits: 12, mode: .mode3, hertz: 3_000_000)

    guard case .success(let frames) = bus.transfer(
      to: wide, outgoing: [0x0abc], additionalReadFrames: 0)
    else { return XCTFail("wide transfer failed") }
    XCTAssertEqual(frames.count, 1)
    XCTAssertEqual(frames[0] & ~wide.frameMask, 0)
    XCTAssertEqual(peripheral.received, [0x0abc])
    XCTAssertEqual(model.control0 & 0x0f, UInt32(wide.frameBits - 1))
    XCTAssertNotEqual(model.control0 & 0xc0, 0)
    XCTAssertEqual(model.control1 & 0x02, 0, "chip select is released after the transaction")
  }

  func testValidationRefusesBeforeAnyRegisterWrite() {
    let model = SimulatedPL022()
    let bus = PL022Bus(registers: model, inputHertz: 10_000_000)!
    let before = model.writes.count

    XCTAssertEqual(
      bus.transfer(to: target(), outgoing: [], additionalReadFrames: 0),
      .failure(.invalidRequest("empty SPI transaction")))
    XCTAssertEqual(
      bus.transfer(to: target(), outgoing: [0x100], additionalReadFrames: 0),
      .failure(.invalidRequest("outgoing frame does not fit the target width")))
    let wrongChip = SPITarget(chipSelect: 1, frameBits: 8, mode: .mode0, hertz: 1_000_000)!
    XCTAssertEqual(
      bus.transfer(to: wrongChip, outgoing: [0], additionalReadFrames: 0),
      .failure(.unsupported("the PL022 has only chip select zero")))
    let activeHigh = SPITarget(
      chipSelect: 0, frameBits: 8, mode: .mode0, hertz: 1_000_000,
      chipSelectPolarity: .activeHigh)!
    XCTAssertEqual(
      bus.transfer(to: activeHigh, outgoing: [0], additionalReadFrames: 0),
      .failure(.unsupported("the PL022 drives chip select active low")))
    XCTAssertEqual(model.writes.count, before)
  }

  func testTransferBoundIsEnforcedWithoutGrowingHardwareState() {
    let model = SimulatedPL022()
    let bus = PL022Bus(registers: model, inputHertz: 10_000_000)!
    let long = [UInt16](repeating: 0, count: SPILimits.framesPerTransfer + 1)

    guard case .failure(.invalidRequest(let message)) = bus.transfer(
      to: target(), outgoing: long, additionalReadFrames: 0)
    else { return XCTFail("overlong transfer was admitted") }
    XCTAssertTrue(message.contains("too long"))
    XCTAssertTrue(model.writes.isEmpty)
  }

  func testClockSelectionUsesHardwareDividerAndNeverExceedsTarget() {
    let exact = PL022ClockSelection(inputHertz: 10_000_000, maximumHertz: 1_000_000)
    XCTAssertNotNil(exact)
    XCTAssertEqual(exact?.hertz, 1_000_000)
    let awkward = PL022ClockSelection(inputHertz: 48_000_000, maximumHertz: 1_100_000)!
    XCTAssertLessThanOrEqual(awkward.hertz, 1_100_000)
    XCTAssertGreaterThan(awkward.hertz, 900_000)
    let divisor = UInt64(awkward.prescaler) * (UInt64(awkward.scaler) + 1)
    XCTAssertEqual(UInt64(awkward.hertz), UInt64(48_000_000) / divisor)
  }

  func testSuspendedAndRemovedControllersRefuseWithoutTouchingHardware() {
    let model = SimulatedPL022()
    let bus = PL022Bus(registers: model, inputHertz: 10_000_000)!
    guard case .success = bus.move(to: .suspended, from: [.running], quiesce: true)
    else { return XCTFail("suspend failed") }
    let writes = model.writes.count
    XCTAssertEqual(
      bus.transfer(to: target(), outgoing: [1], additionalReadFrames: 0),
      .failure(.invalidRequest("controller is suspended")))
    XCTAssertEqual(model.writes.count, writes)
    guard case .success = bus.resume() else { return XCTFail("resume failed") }
    guard case .success = bus.transfer(to: target(), outgoing: [1], additionalReadFrames: 0)
    else { return XCTFail("resume did not restore transfers") }

    model.remove()
    guard case .failure(.deviceRemoved) = bus.transfer(
      to: target(), outgoing: [1], additionalReadFrames: 0)
    else { return XCTFail("removed controller answered") }
    guard case .failure(.deviceRemoved) = bus.transfer(
      to: target(), outgoing: [1], additionalReadFrames: 0)
    else { return XCTFail("terminal removal was not retained") }
  }

  func testScopedEndpointPinsTheTargetItCanName() {
    final class Recorder: SPIController {
      private let seen = Mutex<SPITarget?>(nil)
      var target: SPITarget? { seen.withLock { $0 } }
      func transfer(
        to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
      ) -> Result<[UInt16], DriverError> {
        seen.withLock { $0 = target }
        return .success(Array(repeating: 0, count: outgoing.count + additionalReadFrames))
      }
    }
    let controller = Recorder()
    let device = SPIScopedDevice(controller: controller, target: target(frameBits: 16, mode: .mode2))
    guard case .success(let frames) = device.transfer(outgoing: [0xffff], additionalReadFrames: 2)
    else { return XCTFail("scoped endpoint failed") }
    XCTAssertEqual(frames.count, 3)
    XCTAssertEqual(controller.target, device.target)
  }

  func testRepeatedTransfersHaveFixedHardwareCostAndNoStaleAnswers() {
    let model = SimulatedPL022(peripheral: PL022RecordingPeripheral(answer: 0x5a))
    let bus = PL022Bus(registers: model, inputHertz: 10_000_000)!
    guard case .success = bus.move(to: .running, from: [.running], quiesce: false)
    else { return XCTFail("already-running transition failed") }

    guard case .success = bus.transfer(to: target(), outgoing: [1], additionalReadFrames: 1)
    else { return XCTFail("first transfer failed") }
    let afterOne = model.accesses
    guard case .success = bus.transfer(to: target(), outgoing: [2], additionalReadFrames: 1)
    else { return XCTFail("second transfer failed") }
    let afterTwo = model.accesses
    for index in 0..<64 {
      guard case .success(let frames) = bus.transfer(
        to: target(), outgoing: [UInt16(index & 0xff)], additionalReadFrames: 1)
      else { return XCTFail("transfer \(index) failed") }
      XCTAssertEqual(frames, [0x5a, 0x5a])
    }
    let afterMany = model.accesses
    let firstCost = afterTwo - afterOne
    let repeatedCost = (afterMany - afterTwo) / 64
    XCTAssertEqual(repeatedCost, firstCost)
    XCTAssertEqual((afterMany - afterTwo) % 64, 0)
    XCTAssertTrue(model.findings.isEmpty)
  }

  func testDriverMatchEvidenceIsExact() {
    XCTAssertTrue(PL022Driver.matches(["dt.compatible": .string("arm,pl022")]))
    XCTAssertTrue(PL022Driver.matches(["acpi.cid": .array([.string("ARMH0220")])]))
    XCTAssertFalse(PL022Driver.matches(["dt.compatible": .string("arm,pl061")]))
    XCTAssertEqual(PL022Driver.manifestEntry.familiesOffered, [SPIFamily.familyName])
  }
}
