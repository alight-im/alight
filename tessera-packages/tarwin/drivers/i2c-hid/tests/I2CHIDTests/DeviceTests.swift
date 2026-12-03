import HIDInput
import I2CBus
import I2CHID
import I2CHIDSimulation
import TarwinDeviceKit
import XCTest

/// The class driver's device half against the model of a device.
final class DeviceTests: XCTestCase {
  private func bring(
    _ model: SimulatedI2CHIDDevice, _ listener: Listener
  ) throws -> I2CHIDDevice {
    try I2CHIDDevice(
      bus: model, descriptorRegister: 1, bringUp: Wire(model: model),
      writer: listener.memory.writer())
  }

  /// Why the device could not be brought up, if it could not.
  private func refusal(_ model: SimulatedI2CHIDDevice, _ listener: Listener) -> DriverError? {
    do throws(DriverError) {
      _ = try I2CHIDDevice(
        bus: model, descriptorRegister: 1, bringUp: Wire(model: model),
        writer: listener.memory.writer())
      return nil
    } catch { return error }
  }

  /// Serves the device's interrupt for as long as it holds its line up.
  private func pump(
    _ device: inout I2CHIDDevice, _ model: SimulatedI2CHIDDevice, timestamp: UInt64 = 1
  ) -> [Result<I2CHIDService, DriverError>] {
    var results: [Result<I2CHIDService, DriverError>] = []
    var stamp = timestamp
    while model.interruptAsserted, results.count < 4096 {
      let result = device.interrupt(timestampNanoseconds: stamp)
      results.append(result)
      stamp += 1
      if case .failure = result { break }
    }
    return results
  }

  // MARK: The HID descriptor

  private func descriptor(_ change: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
    var bytes: [UInt8] = [
      30, 0, 0x00, 0x01, 63, 0, 2, 0, 3, 0, 10, 0, 4, 0, 3, 0, 5, 0, 6, 0,
      0xcb, 0x06, 0x13, 0x7a, 0x02, 0x01, 0, 0, 0, 0,
    ]
    change(&bytes)
    return bytes
  }

  func testDescriptorCarriesWhatTheDeviceDeclares() throws {
    let parsed = try I2CHIDDescriptor(bytes: descriptor())
    XCTAssertEqual(parsed.reportDescriptorLength, 63)
    XCTAssertEqual(parsed.reportDescriptorRegister, 2)
    XCTAssertEqual(parsed.inputRegister, 3)
    XCTAssertEqual(parsed.maxInputLength, 10)
    XCTAssertEqual(parsed.outputRegister, 4)
    XCTAssertEqual(parsed.maxOutputLength, 3)
    XCTAssertEqual(parsed.commandRegister, 5)
    XCTAssertEqual(parsed.dataRegister, 6)
    XCTAssertEqual(parsed.vendor, 0x06cb)
    XCTAssertEqual(parsed.product, 0x7a13)
    XCTAssertEqual(parsed.version, 0x0102)
  }

  func testDescriptorThatDoesNotAddUpIsRefused() {
    let broken: [(String, [UInt8])] = [
      ("short", Array(descriptor().dropLast())),
      ("long", descriptor() + [0]),
      ("declares another length", descriptor { $0[0] = 28 }),
      ("another protocol version", descriptor { $0[3] = 2 }),
      ("no report descriptor", descriptor { $0[4] = 0 }),
      ("huge report descriptor", descriptor { $0[5] = 0xff }),
      ("input shorter than its length field", descriptor { $0[10] = 1 }),
      ("huge input", descriptor { $0[10] = 0xff; $0[11] = 0xff }),
      ("output of one byte", descriptor { $0[14] = 1 }),
      ("huge output", descriptor { $0[14] = 0xff; $0[15] = 0xff }),
      ("commands and output share a register", descriptor { $0[12] = 5 }),
    ]
    for (what, bytes) in broken {
      XCTAssertThrowsError(try I2CHIDDescriptor(bytes: bytes), what)
    }
    // A device without an output register may leave that register's number
    // at anything.
    XCTAssertNoThrow(try I2CHIDDescriptor(bytes: descriptor { $0[12] = 5; $0[14] = 0 }))
  }

  // MARK: Bring-up and input

  func testBringUpFollowsTheProtocolAndReportsArriveUnchanged() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    XCTAssertEqual(model.findings, [])
    XCTAssertFalse(model.interruptAsserted)
    XCTAssertEqual(device.device.descriptorBytes, Fixtures.keyboard)
    XCTAssertEqual(device.descriptor.vendor, 0x06cb)
    XCTAssertEqual(device.device.nativeMode, .notNeeded)

    let down: [UInt8] = [0x02, 0, 0x04, 0, 0, 0, 0, 0]
    let up: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0]
    model.input(down)
    model.input(up)
    let served = pump(&device, model, timestamp: 500)
    XCTAssertEqual(served.count, 2)
    let events = listener.events()
    XCTAssertEqual(events.map(\.report), [down, up])
    XCTAssertEqual(events.map(\.timestampNanoseconds), [500, 501])
    XCTAssertEqual(events.map(\.kind), [.input, .input])
    XCTAssertEqual(device.counters.delivered, 2)
    XCTAssertEqual(model.findings, [])
  }

  func testDeviceThatNeverAcknowledgesItsResetIsNotBroughtUp() {
    var configuration = Fixtures.keyboardDevice()
    configuration.resetMilliseconds = 1 << 40
    let model = SimulatedI2CHIDDevice(configuration)
    let listener = Listener()
    XCTAssertEqual(refusal(model, listener), .deviceNotResponding)
    // The driver waited, and no longer than the protocol allows a reset.
    XCTAssertGreaterThanOrEqual(model.milliseconds, 5000)
    XCTAssertLessThan(model.milliseconds, 6000)
    XCTAssertEqual(model.findings, [])
  }

  func testDeviceThatIsNotThereIsNotBroughtUp() {
    let silent = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    silent.silence(true)
    XCTAssertEqual(refusal(silent, Listener()), .deviceNotResponding)
    let gone = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    gone.remove()
    XCTAssertEqual(refusal(gone, Listener()), .deviceRemoved)
  }

  func testReportDescriptorThatIsNotHIDIsRefused() {
    var configuration = Fixtures.keyboardDevice()
    configuration.reportDescriptor = [0xa1, 0x01, 0xc0, 0xc0]
    XCTAssertNotNil(refusal(SimulatedI2CHIDDevice(configuration), Listener()))
  }

  // MARK: Precision touchpad

  func testTouchpadIsSwitchedToReportingContactsAndAgainAfterItResetsItself() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    XCTAssertEqual(device.device.nativeMode, .selected)
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 3])
    XCTAssertEqual(model.stored(type: 3, reportID: 7), [7, 3])
    XCTAssertEqual(model.findings, [])

    let first = Fixtures.touch(x: 300, y: 200, scan: 10)
    model.input(first)
    XCTAssertEqual(pump(&device, model).count, 1)
    XCTAssertEqual(listener.events().map(\.report), [first])

    // A brown-out: the device forgets what it was told and says so.
    model.resetItself()
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 0])
    let served = pump(&device, model)
    XCTAssertEqual(served.count, 1)
    guard case .success(.reset) = served[0] else { return XCTFail("\(served)") }
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 3])
    XCTAssertEqual(model.stored(type: 3, reportID: 7), [7, 3])
    XCTAssertEqual(device.counters.resets, 2)

    let second = Fixtures.touch(x: 301, y: 202, scan: 30)
    model.input(second)
    _ = pump(&device, model)
    XCTAssertEqual(listener.events().map(\.report), [second])
    XCTAssertEqual(model.findings, [])
  }

  // MARK: Output and feature reports

  func testOutputGoesThroughTheOutputRegisterWhenTheDeviceHasOne() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice(outputRegister: true))
    var device = try bring(model, Listener())
    try device.send([0x02], kind: .output).get()
    XCTAssertEqual(
      model.written, [.init(path: .outputRegister, type: 2, reportID: 0, bytes: [0x02])])
    XCTAssertEqual(model.findings, [])
  }

  func testOutputGoesBySetReportWhenTheDeviceHasNoOutputRegister() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice(outputRegister: false))
    var device = try bring(model, Listener())
    try device.send([0x05], kind: .output).get()
    XCTAssertEqual(model.written, [.init(path: .setReport, type: 2, reportID: 0, bytes: [0x05])])
    XCTAssertEqual(model.findings, [])
  }

  func testReportsWithHighIDsAreReadAndWritten() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.vendorDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    XCTAssertEqual(try device.read(.feature, reportID: 0x21).get(), [0x21, 1, 2, 3])
    XCTAssertEqual(try device.read(.input, reportID: 0x20).get(), [0x20, 7, 8])
    try device.send([0x21, 9, 8, 7], kind: .feature).get()
    XCTAssertEqual(try device.read(.feature, reportID: 0x21).get(), [0x21, 9, 8, 7])
    try device.send([0x22, 4, 5], kind: .output).get()
    XCTAssertEqual(
      model.written.last, .init(path: .setReport, type: 2, reportID: 0x22, bytes: [0x22, 4, 5]))
    model.input([0x20, 0xaa, 0x55])
    _ = pump(&device, model)
    XCTAssertEqual(listener.events().map(\.report), [[0x20, 0xaa, 0x55]])
    XCTAssertEqual(model.findings, [])
  }

  func testReportsTheDescriptorDoesNotDeclareNeverReachTheDevice() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.vendorDevice())
    var device = try bring(model, Listener())
    let before = model.transactions
    XCTAssertThrowsError(try device.send([0x21, 1], kind: .feature).get())
    XCTAssertThrowsError(try device.send([0x30, 1, 2], kind: .output).get())
    XCTAssertThrowsError(try device.send([0x20, 1, 2], kind: .input).get())
    XCTAssertThrowsError(try device.read(.feature, reportID: 0x33).get())
    XCTAssertEqual(model.transactions, before)
  }

  func testAnswerThatIsNotTheReportAskedForIsRefused() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.vendorDevice())
    var device = try bring(model, Listener())
    // Another report's ID, a length that does not match, no length at all.
    for lie: [UInt8] in [[6, 0, 0x20, 1, 2, 3], [5, 0, 0x21, 1, 2, 0], [0, 0, 0, 0, 0, 0],
      [0xff, 0xff, 0x21, 1, 2, 3]]
    {
      model.tamper { write, answer in write.count > 2 ? lie : answer }
      XCTAssertThrowsError(try device.read(.feature, reportID: 0x21).get(), "\(lie)")
    }
    model.tamper(nil)
    XCTAssertEqual(try device.read(.feature, reportID: 0x21).get(), [0x21, 1, 2, 3])
  }

  // MARK: A device that misbehaves

  func testInputThatDoesNotMatchTheDescriptorIsCountedAndNotPassedOn() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    model.input([4, 1, 2])  // the touchpad's report, far too short
    model.input([9, 1, 2, 3])  // a report the descriptor does not declare
    let good = Fixtures.touch(x: 5, y: 6, scan: 7)
    model.input(good)
    XCTAssertEqual(pump(&device, model).count, 3)
    XCTAssertEqual(listener.events().map(\.report), [good])
    XCTAssertEqual(device.counters.refused, 2)
    XCTAssertEqual(device.counters.delivered, 1)
  }

  func testDeviceWhoseInputCannotBeReadIsResetOnceThenGivenUp() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    // Every input read claims more bytes than the device may send.
    model.tamper { write, answer in write.isEmpty ? [0xff, 0x7f] + answer.dropFirst(2) : answer }
    var served = 0
    var final: DriverError?
    while final == nil, served < 10_000 {
      model.advance(milliseconds: 1)
      model.input([0, 0, 4, 0, 0, 0, 0, 0])
      for result in pump(&device, model) {
        served += 1
        if case .failure(let error) = result { final = error }
      }
    }
    guard case .hardware? = final else { return XCTFail("served \(served) without giving up") }
    XCTAssertEqual(device.phase, .failed)
    XCTAssertEqual(listener.events().count, 0)
    // Bounded: a handful of bad reads, one reset, a handful more.
    XCTAssertLessThan(served, 64)
    XCTAssertEqual(device.counters.malformed, UInt64(served))
    // Given up means left alone.
    let before = model.transactions
    XCTAssertThrowsError(try device.interrupt(timestampNanoseconds: 1).get())
    XCTAssertThrowsError(try device.send([1], kind: .output).get())
    XCTAssertEqual(model.transactions, before)
  }

  func testDeviceThatRecoversAfterTheDriversResetKeepsWorking() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    model.tamper { write, answer in write.isEmpty ? [1, 0] + answer.dropFirst(2) : answer }
    // Unreadable input, until the driver has had enough and resets it.
    var rounds = 0
    while device.counters.malformed < 8, rounds < 64 {
      model.input(Fixtures.touch(x: 1, y: 1, scan: 1))
      _ = pump(&device, model)
      rounds += 1
    }
    XCTAssertEqual(device.counters.malformed, 8)
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 0])
    // The reset clears what was wrong with the device.
    model.tamper(nil)
    model.advance(milliseconds: 50)
    _ = pump(&device, model)
    XCTAssertEqual(device.counters.resets, 2)
    XCTAssertEqual(device.phase, .running)
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 3])
    let good = Fixtures.touch(x: 9, y: 9, scan: 9)
    model.input(good)
    _ = pump(&device, model)
    XCTAssertEqual(listener.events().last?.report, good)
  }

  func testRemovalIsFinal() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    var device = try bring(model, Listener())
    model.input([0, 0, 4, 0, 0, 0, 0, 0])
    model.remove()
    XCTAssertEqual(device.interrupt(timestampNanoseconds: 1), .failure(.deviceRemoved))
    XCTAssertEqual(device.phase, .failed)
  }

  func testFullRingDropsReportsAndSaysSoOnTheNextOne() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.keyboardDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    // More than the ring holds, with nobody reading it.
    let sent = Int(listener.memory.count) + 26
    for key in 0..<sent { model.input([0, 0, UInt8(4 + key % 90), 0, 0, 0, 0, 0]) }
    XCTAssertEqual(pump(&device, model).count, sent)
    XCTAssertFalse(model.interruptAsserted)
    let kept = listener.events()
    XCTAssertEqual(UInt64(kept.count), device.counters.delivered)
    XCTAssertEqual(device.counters.delivered + device.counters.dropped, UInt64(sent))
    XCTAssertGreaterThan(device.counters.dropped, 0)
    model.input([0, 0, 0x20, 0, 0, 0, 0, 0])
    _ = pump(&device, model)
    XCTAssertEqual(listener.events().map(\.followsLoss), [true])
  }

  // MARK: Power

  func testSleepAndWakeKeepTheDeviceSetUp() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    try device.sleep().get()
    XCTAssertTrue(model.asleep)
    let before = model.transactions
    XCTAssertThrowsError(try device.read(.feature, reportID: 5).get())
    XCTAssertEqual(model.transactions, before)
    try device.wake().get()
    XCTAssertFalse(model.asleep)
    XCTAssertEqual(model.stored(type: 3, reportID: 3), [3, 3])
    XCTAssertEqual(try device.read(.feature, reportID: 5).get(), [5, 0x52])
    XCTAssertEqual(model.findings, [])
  }

  // MARK: Cost

  /// One report costs one bus transaction, however many came before.
  func testReportCostStaysFlat() throws {
    let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
    let listener = Listener()
    var device = try bring(model, listener)
    func cost(_ reports: Int) -> (transactions: Int, seconds: Double) {
      let before = model.transactions
      let clock = ContinuousClock()
      let start = clock.now
      for index in 0..<reports {
        model.input(Fixtures.touch(x: UInt16(index % 1000), y: 7, scan: UInt16(index & 0x7fff)))
        _ = device.interrupt(timestampNanoseconds: UInt64(index))
        if index % 16 == 15 { _ = listener.events() }
      }
      let elapsed = clock.now - start
      let seconds =
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
      return (model.transactions - before, seconds)
    }
    let small = cost(1000)
    let large = cost(100_000)
    XCTAssertEqual(small.transactions, 1000)
    XCTAssertEqual(large.transactions, 100_000)
    XCTAssertEqual(device.counters.delivered, 101_000)
    XCTAssertEqual(device.counters.dropped, 0)
    let perLarge = large.seconds / 100_000
    print("i2c-hid: \(Int(perLarge * 1e9)) ns per report over 100000 reports")
  }
}
