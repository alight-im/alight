import HIDInput
import TarwinDeviceKit
import TarwinIPC
import XCTest

final class InputRingTests: XCTestCase {
  private func drain(_ ring: inout RingEndpoint, _ reader: inout InputReportReader) -> [InputEvent]
  {
    var events: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = ring.pop(into: &record) {
      if let event = reader.accept(record) { events.append(event) }
    }
    return events
  }

  func testReportsOfEverySizeArriveUnchangedOnBothRecordSizes() {
    for stride in [64, 128] {
      let memory = RingMemory(stride: stride, count: 256)
      var writer = memory.writer(device: 7)
      var consumer = memory.consumer()
      var reader = InputReportReader(stride: stride)
      var random = Lehmer(state: UInt64(stride))
      for length in [1, 3, 8, 43, 44, 45, 107, 108, 109, 512, 4097] {
        let report = (0..<length).map { _ in UInt8(truncatingIfNeeded: random.next()) }
        let stamp = random.next()
        guard case .delivered = writer.deliver(report, kind: .input, timestampNanoseconds: stamp)
        else { return XCTFail("a report of \(length) bytes found no room on an empty ring") }
        let events = drain(&consumer, &reader)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.report, report)
        XCTAssertEqual(events.first?.timestampNanoseconds, stamp)
        XCTAssertEqual(events.first?.device, 7)
        XCTAssertEqual(events.first?.followsLoss, false)
      }
      withExtendedLifetime(memory) {}
    }
  }

  func testAConsumerThatFallsBehindLosesWholeReportsAndIsTold() {
    let memory = RingMemory(stride: 64, count: 64)
    var writer = memory.writer()
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    // Each 100-byte report takes several records; fill the ring.
    var delivered: [[UInt8]] = []
    var value: UInt8 = 0
    while true {
      value &+= 1
      let report = [UInt8](repeating: value, count: 100)
      guard case .delivered = writer.deliver(report, kind: .input, timestampNanoseconds: 1) else {
        break
      }
      delivered.append(report)
    }
    XCTAssertFalse(delivered.isEmpty)
    XCTAssertEqual(
      writer.deliver([0xee], kind: .input, timestampNanoseconds: 2), .dropped,
      "a full ring must refuse, not block")
    let before = drain(&consumer, &reader)
    XCTAssertEqual(before.map(\.report), delivered, "only whole reports may come out")
    XCTAssertTrue(before.allSatisfy { !$0.followsLoss })

    guard case .delivered = writer.deliver([0xab, 0xcd], kind: .input, timestampNanoseconds: 3)
    else { return XCTFail("a drained ring refused a report") }
    guard case .delivered = writer.deliver([0x01], kind: .input, timestampNanoseconds: 4) else {
      return XCTFail("a drained ring refused a report")
    }
    let after = drain(&consumer, &reader)
    XCTAssertEqual(after.map(\.report), [[0xab, 0xcd], [0x01]])
    XCTAssertEqual(after.map(\.followsLoss), [true, false])
    // Sequence numbers show the gap.
    XCTAssertGreaterThan(after[0].sequence &- before.last!.sequence, 0)
    withExtendedLifetime(memory) {}
  }

  func testInterleavedDevicesReassembleIndependently() {
    let memory = RingMemory(stride: 64, count: 64)
    var first = InputReportWriter(
      ring: RingEndpoint(fresh: memory.view, completion: false, producer: true)!, count: 64,
      stride: 64, device: 1)
    // Capture device 1's fragments, then replay them interleaved with
    // another device's, as two producers multiplexed by a hub driver would.
    var consumer = memory.consumer()
    let a = [UInt8](0..<120)
    _ = first.deliver(a, kind: .input, timestampNanoseconds: 10)
    var fragmentsA: [RingRecord] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) { fragmentsA.append(record) }
    let b = [UInt8]((0..<120).map { 255 - $0 })
    var fragmentsB = fragmentsA
    for index in fragmentsB.indices {
      fragmentsB[index].words[4] = fragmentsB[index].words[4] & 0xffff | 2 << 16
      for word in InputRingFormat.headerWords..<16 { fragmentsB[index].words[word] ^= 0xffff_ffff }
    }
    var reader = InputReportReader(stride: 64)
    var events: [InputEvent] = []
    for index in fragmentsA.indices {
      if let event = reader.accept(fragmentsA[index]) { events.append(event) }
      if let event = reader.accept(fragmentsB[index]) { events.append(event) }
    }
    XCTAssertEqual(events.map(\.device), [1, 2])
    XCTAssertEqual(events.first?.report, a)
    XCTAssertEqual(events.last?.report, b)
    withExtendedLifetime(memory) {}
  }

  /// The reader sits in the input service and the records come from a driver
  /// process: a run that does not add up yields nothing.
  func testRecordsThatDoNotAddUpYieldNoReport() {
    let memory = RingMemory(stride: 64, count: 64)
    var writer = memory.writer()
    var consumer = memory.consumer()
    let report = [UInt8](0..<100)
    _ = writer.deliver(report, kind: .input, timestampNanoseconds: 5)
    var fragments: [RingRecord] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) { fragments.append(record) }
    XCTAssertGreaterThan(fragments.count, 2)

    func outcome(_ records: [RingRecord]) -> [InputEvent] {
      var reader = InputReportReader(stride: 64)
      return records.compactMap { reader.accept($0) }
    }
    XCTAssertEqual(outcome(fragments).map(\.report), [report])
    XCTAssertTrue(outcome(Array(fragments.dropFirst())).isEmpty, "no first fragment")
    XCTAssertTrue(outcome(Array(fragments.dropLast())).isEmpty, "no last fragment")
    var skipped = fragments
    skipped.remove(at: 1)
    XCTAssertTrue(outcome(skipped).isEmpty, "a fragment is missing")
    var repeated = fragments
    repeated.insert(fragments[1], at: 1)
    XCTAssertTrue(outcome(repeated).isEmpty, "a fragment is repeated")
    for word in 0..<5 {
      for bit in 0..<32 {
        var changed = fragments
        changed[1].words[word] ^= 1 << UInt32(bit)
        let events = outcome(changed)
        XCTAssertTrue(
          events.isEmpty, "header word \(word) bit \(bit) changed mid-report and was accepted")
      }
    }
    // An unfinished run followed by a sound report: the sound one arrives,
    // marked as following a loss.
    let recovered = outcome(Array(fragments.dropLast()) + fragments)
    XCTAssertEqual(recovered.map(\.report), [report])
    XCTAssertEqual(recovered.first?.followsLoss, true)
    withExtendedLifetime(memory) {}
  }

  func testAReaderBoundsTheDevicesItTracks() {
    var reader = InputReportReader(stride: 64, deviceLimit: 4)
    var open = RingRecord()
    open.words[3] = 100 | 1 << 24  // first fragment of a 100-byte report
    for device in 0..<1000 {
      open.words[4] = UInt32(device) << 16
      XCTAssertNil(reader.accept(open))
    }
    // A device beyond the bound gets nothing even when its run is sound,
    // while one inside the bound still completes.
    var whole = RingRecord()
    whole.words[3] = 1 | 1 << 24 | 1 << 25
    whole.words[4] = 999 << 16
    whole.words[5] = 0x5a
    XCTAssertNil(reader.accept(whole))
    whole.words[4] = 2 << 16
    XCTAssertEqual(reader.accept(whole)?.report, [0x5a])
  }
}

/// A scripted HID device behind the transport boundary.
struct ScriptedDevice: HIDTransport {
  var vendor: UInt16 = 0x1234
  var product: UInt16 = 0x5678
  var descriptor: [UInt8]
  var declaredLength: Int?
  var removed = false
  var stallsOptionalRequests = false
  var sent: [[UInt8]] = []
  var feature: [UInt8] = []
  var requests: [String] = []

  var reportDescriptorLength: Int { declaredLength ?? descriptor.count }
  mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    removed ? .failure(.deviceRemoved) : .success(descriptor)
  }
  mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    removed ? .failure(.deviceRemoved) : .success(feature)
  }
  mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    if removed { return .failure(.deviceRemoved) }
    sent.append(bytes)
    return .success(())
  }
  mutating func setIdleIndefinite() -> Result<Void, DriverError> {
    requests.append("idle")
    return stallsOptionalRequests ? .failure(.hardware(4, "stall")) : .success(())
  }
  mutating func selectReportProtocol() -> Result<Void, DriverError> {
    requests.append("protocol")
    return stallsOptionalRequests ? .failure(.hardware(4, "stall")) : .success(())
  }
}

final class HIDInputDeviceTests: XCTestCase {
  private func bringUp(_ device: ScriptedDevice, _ memory: RingMemory) throws(DriverError)
    -> HIDInputDevice<ScriptedDevice>
  {
    try HIDInputDevice(transport: device, writer: memory.writer())
  }

  func testOnlySoundReportsReachTheInputServiceAndArriveUnchanged() throws {
    let memory = RingMemory(stride: 64)
    var device = try bringUp(ScriptedDevice(descriptor: Fixtures.pen), memory)
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    let sound: [UInt8] = [1, 0b11, 0xfe, 0xff, 0x01, 0x80, 0xbc, 0x0a]

    XCTAssertEqual(
      device.received([9, 1, 2], timestampNanoseconds: 1), .failure(.malformed(.unknownReport)))
    XCTAssertEqual(
      device.received([1, 0], timestampNanoseconds: 2), .failure(.malformed(.truncated)))
    XCTAssertEqual(device.received([], timestampNanoseconds: 3), .failure(.malformed(.empty)))
    guard case .success = device.received(sound, timestampNanoseconds: 77) else {
      return XCTFail("a sound report was refused")
    }
    var record = RingRecord()
    var events: [InputEvent] = []
    while case .transferred = consumer.pop(into: &record) {
      if let event = reader.accept(record) { events.append(event) }
    }
    XCTAssertEqual(events.map(\.report), [sound])
    XCTAssertEqual(events.first?.timestampNanoseconds, 77)
    XCTAssertEqual(events.first?.followsLoss, false, "a refused report is not a lost one")
    withExtendedLifetime(memory) {}
  }

  func testTheNodeNamesTheDeviceByItsFirstApplication() throws {
    let memory = RingMemory(stride: 64)
    let device = try bringUp(ScriptedDevice(descriptor: Fixtures.keyboard), memory)
    let properties = Dictionary(uniqueKeysWithValues: device.nodeProperties)
    XCTAssertEqual(properties["hid.usagePage"], .u64(1))
    XCTAssertEqual(properties["hid.usage"], .u64(6))
    XCTAssertEqual(properties["hid.vendor"], .u64(0x1234))
    XCTAssertEqual(properties["hid.product"], .u64(0x5678))
    XCTAssertEqual(device.descriptorBytes, Fixtures.keyboard)
    XCTAssertEqual(device.transport.requests, ["protocol", "idle"])
    withExtendedLifetime(memory) {}
  }

  func testADeviceWhoseDescriptorCannotBeTrustedIsNotBroughtUp() {
    let memory = RingMemory(stride: 64)
    func failure(_ device: ScriptedDevice) -> DriverError? {
      do {
        _ = try bringUp(device, RingMemory(stride: 64))
        return nil
      } catch { return error }
    }
    XCTAssertNil(failure(ScriptedDevice(descriptor: Fixtures.mouse)))
    // Optional requests may stall on real devices without stopping bring-up.
    XCTAssertNil(failure(ScriptedDevice(descriptor: Fixtures.mouse, stallsOptionalRequests: true)))
    guard case .unsupported = failure(ScriptedDevice(descriptor: Array(Fixtures.mouse.dropLast())))
    else { return XCTFail("an unbalanced descriptor was accepted") }
    guard case .hardware = failure(ScriptedDevice(descriptor: Fixtures.mouse, declaredLength: 49))
    else { return XCTFail("a descriptor shorter than declared was accepted") }
    guard case .unsupported = failure(ScriptedDevice(descriptor: [], declaredLength: 0)) else {
      return XCTFail("an empty descriptor was accepted")
    }
    guard case .unsupported = failure(ScriptedDevice(descriptor: Fixtures.mouse, declaredLength: 1 << 20))
    else { return XCTFail("an oversized descriptor was requested") }
    XCTAssertEqual(failure(ScriptedDevice(descriptor: Fixtures.mouse, removed: true)), .deviceRemoved)
    withExtendedLifetime(memory) {}
  }

  func testOutputReportsMustBeOnesTheDeviceDeclares() throws {
    let memory = RingMemory(stride: 64)
    var keyboard = try bringUp(ScriptedDevice(descriptor: Fixtures.keyboard), memory)
    guard case .success = keyboard.send([0b10]) else { return XCTFail("lights were refused") }
    XCTAssertEqual(keyboard.transport.sent, [[0b10]])
    for wrong in [[], [0, 0], [UInt8](repeating: 0, count: 64)] as [[UInt8]] {
      guard case .failure(.invalidRequest) = keyboard.send(wrong) else {
        return XCTFail("a report of \(wrong.count) bytes was sent to a one-byte report")
      }
    }
    guard case .failure(.invalidRequest) = keyboard.send([0], kind: .feature) else {
      return XCTFail("a feature report the keyboard does not have was sent")
    }
    guard case .failure(.invalidRequest) = keyboard.send([0], kind: .input) else {
      return XCTFail("an input report was sent to the device")
    }
    XCTAssertEqual(keyboard.transport.sent.count, 1, "refused reports must not reach the device")

    let other = RingMemory(stride: 64)
    var scripted = ScriptedDevice(descriptor: Fixtures.pen)
    scripted.feature = [3, 1, 2, 3, 4]
    var pen = try bringUp(scripted, other)
    XCTAssertEqual(try pen.read(.feature, reportID: 3).get(), [3, 1, 2, 3, 4])
    guard case .failure(.invalidRequest) = pen.read(.feature, reportID: 1) else {
      return XCTFail("a report the device does not declare was requested")
    }
    guard case .success = pen.send([3, 9, 9, 9, 9], kind: .feature) else {
      return XCTFail("a declared feature report was refused")
    }
    withExtendedLifetime(memory) {}
    withExtendedLifetime(other) {}
  }

  func testADeviceAnsweringWithAnotherReportIsNotBelieved() throws {
    let memory = RingMemory(stride: 64)
    var scripted = ScriptedDevice(descriptor: Fixtures.pen)
    scripted.feature = [2, 1, 2, 3, 4]
    var pen = try bringUp(scripted, memory)
    guard case .failure(.hardware) = pen.read(.feature, reportID: 3) else {
      return XCTFail("report 2's bytes were returned as report 3")
    }
    withExtendedLifetime(memory) {}
  }
}
