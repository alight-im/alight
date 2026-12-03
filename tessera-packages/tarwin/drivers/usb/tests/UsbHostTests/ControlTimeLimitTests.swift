import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

/// Queued control requests have the host's time limit: a device that never
/// answers one does not hold its default endpoint, or the class driver that
/// asked, for good.
final class ControlTimeLimitTests: XCTestCase {
  private let deviceDescriptor = UsbSetup(requestType: 0x80, request: 6, value: 0x0100, index: 0)

  /// Services the controller, a millisecond of bus time a round, until
  /// `tag` has completed.
  private func outcome(
    _ bus: inout SimulationTests.Bus, tag: UInt64, milliseconds: Int = 60_000
  ) throws -> UsbCompletion? {
    for _ in 0..<milliseconds {
      bus.completions += try bus.controller.service().get().completions
      if let done = bus.take(tag: tag) { return done }
      bus.model.advance(microseconds: 1000)
    }
    return nil
  }

  func testARequestTheDeviceNeverAnswersTimesOutAndTheEndpointWorksAgain() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))

    keyboard.unresponsive = true
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 1)
      .get()
    // It is given time: a device may be slow.
    for _ in 0..<200 {
      bus.completions += try bus.controller.service().get().completions
      bus.model.advance(microseconds: 1000)
    }
    XCTAssertNil(bus.take(tag: 1))
    let expired = try XCTUnwrap(try outcome(&bus, tag: 1))
    XCTAssertEqual(expired.status, .timedOut)
    XCTAssertEqual(expired.transferred, 0)

    // The endpoint carries the next request, queued or waited for.
    keyboard.unresponsive = false
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 2)
      .get()
    let answered = try XCTUnwrap(try outcome(&bus, tag: 2))
    XCTAssertEqual(answered.status, .completed)
    XCTAssertEqual(answered.data.count, 18)
    let direct = try bus.controller.control(slot: info.slot, deviceDescriptor, .input(length: 18))
      .get()
    XCTAssertEqual(direct.data, answered.data)
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(keyboard.protocolErrors, [])
  }

  /// What is queued behind the request that ran out of time is given back
  /// cancelled, not reported as the device's silence.
  func testRequestsBehindTheOneThatTimedOutAreCancelled() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    keyboard.unresponsive = true
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 1)
      .get()
    // Queued well after the first: its own time has not run out when the
    // first one's has.
    for _ in 0..<1000 {
      bus.completions += try bus.controller.service().get().completions
      bus.model.advance(microseconds: 1000)
    }
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 2)
      .get()
    XCTAssertEqual(try outcome(&bus, tag: 1)?.status, .timedOut)
    XCTAssertEqual(try outcome(&bus, tag: 2)?.status, .cancelled)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// A request answered long ago leaves nothing that could take a later
  /// one off the bus early.
  func testARequestAnsweredInTimeCostsLaterRequestsNothing() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 1)
      .get()
    XCTAssertEqual(try outcome(&bus, tag: 1)?.status, .completed)
    // Long enough for the first request's time to have run out twice over.
    for _ in 0..<600 {
      bus.completions += try bus.controller.service().get().completions
      bus.model.advance(microseconds: 50_000)
    }
    // A device that is slow, not silent.
    keyboard.unresponsive = true
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 2)
      .get()
    for _ in 0..<300 {
      bus.completions += try bus.controller.service().get().completions
      bus.model.advance(microseconds: 1000)
    }
    XCTAssertNil(bus.take(tag: 2))
    keyboard.unresponsive = false
    XCTAssertEqual(try outcome(&bus, tag: 2)?.status, .completed)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// A waited-for request keeps the time its caller gave it.
  func testAWaitedForRequestIsNotCutShortByTheQueueLimit() throws {
    let keyboard = SimulatedKeyboard()
    let bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    keyboard.unresponsive = true
    let short = try bus.controller.control(
      slot: info.slot, deviceDescriptor, .input(length: 18), timeoutMicroseconds: 20_000
    ).get()
    XCTAssertEqual(short.status, .timedOut)
    keyboard.unresponsive = false
    XCTAssertEqual(
      try bus.controller.control(slot: info.slot, deviceDescriptor, .input(length: 18)).get()
        .status, .completed)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// The class driver of one interface cannot cancel the default endpoint;
  /// the host's limit is what gives it its answer.
  func testAClassDriversRequestOverTheRingTimesOut() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    let host = UsbDeviceRingHost(controller: bus.controller)
    let ring = RingMemory()
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    let region = UsbTransferRegion(bytes)
    let session = try host.open(
      device: info, scope: .interfaces([0]), ring: ring.view, region: region
    ).get()
    guard var client = UsbDeviceRingClient(ring: ring.view) else {
      return XCTFail("the ring is not a ring")
    }
    func turn() throws -> UsbRingCompletion? {
      _ = host.deliver(try bus.controller.service().get().completions)
      _ = host.pump(session)
      return client.next().completion
    }
    func answer(milliseconds: Int = 60_000) throws -> UsbRingCompletion? {
      for _ in 0..<milliseconds {
        if let completion = try turn() { return completion }
        bus.model.advance(microseconds: 1000)
      }
      return nil
    }
    // GET_REPORT, a class request to the interface the session holds.
    let getReport = UsbSetup(requestType: 0xa1, request: 1, value: 0x0100, index: 0)
    keyboard.unresponsive = true
    guard case .transferred = client.control(getReport, offset: 0, length: 8, tag: 11) else {
      return XCTFail("the request ring refused a record")
    }
    let expired = try XCTUnwrap(try answer())
    XCTAssertEqual(expired.tag, 11)
    XCTAssertEqual(expired.status, .timedOut)
    XCTAssertEqual(session.outstanding, 0)

    keyboard.unresponsive = false
    guard case .transferred = client.control(getReport, offset: 0, length: 8, tag: 12) else {
      return XCTFail("the request ring refused a record")
    }
    let answered = try XCTUnwrap(try answer())
    XCTAssertEqual(answered.tag, 12)
    XCTAssertEqual(answered.status, .completed)
    host.close(session)
    XCTAssertEqual(bus.model.findings, [])
    XCTAssertEqual(keyboard.protocolErrors, [])
  }

  /// A device unplugged with a request waiting answers `deviceRemoved`,
  /// and its limit expiring afterwards touches nothing.
  func testUnpluggingBeforeTheLimitLeavesNothingToExpire() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    keyboard.unresponsive = true
    try bus.controller.submitControl(slot: info.slot, deviceDescriptor, .input(length: 18), tag: 1)
      .get()
    bus.model.detach(port: 1)
    XCTAssertEqual(try outcome(&bus, tag: 1)?.status, .deviceRemoved)
    // Another device takes the slot; the old request's time runs out.
    let next = SimulatedKeyboard()
    bus.model.attach(next, port: 1)
    try bus.settle()
    let again = try XCTUnwrap(bus.device(at: [1]))
    for _ in 0..<400 {
      bus.completions += try bus.controller.service().get().completions
      bus.model.advance(microseconds: 50_000)
    }
    XCTAssertEqual(
      try bus.controller.control(slot: again.slot, deviceDescriptor, .input(length: 18)).get()
        .status, .completed)
    XCTAssertEqual(bus.model.findings, [])
  }

  /// Benchmark: a queued control request costs the same after a hundred
  /// thousand of them as at the start; finished requests leave nothing the
  /// limit has to look at.
  func testQueuedControlCostStaysFlat() throws {
    let keyboard = SimulatedKeyboard()
    var bus = try SimulationTests.Bus { $0.attach(keyboard, port: 1) }
    let info = try XCTUnwrap(bus.device(at: [1]))
    let clock = ContinuousClock()
    var tag: UInt64 = 1
    func batch(_ count: Int) throws -> (rounds: Int, time: Duration) {
      var rounds = 0
      let time = try clock.measure {
        var finished = 0
        var queued = 0
        while finished < count {
          while queued < count, queued - finished < 8 {
            try bus.controller.submitControl(
              slot: info.slot, deviceDescriptor, .input(length: 18), tag: tag
            ).get()
            tag += 1
            queued += 1
          }
          let done = try bus.controller.service().get().completions
          XCTAssertTrue(done.allSatisfy { $0.status == .completed })
          finished += done.count
          bus.model.advance(microseconds: 125)
          rounds += 1
          guard rounds < count * 50 else { return XCTFail("requests stopped completing") }
        }
      }
      return (rounds, time)
    }
    _ = try batch(500)
    let early = try batch(5000)
    _ = try batch(100_000)
    let late = try batch(5000)
    print(
      "queued control request: \(late.time / 5000) each in \(late.rounds) rounds",
      "(\(early.time / 5000) in \(early.rounds) rounds early) after \(tag - 1) requests")
    // The rounds are the bus's work and may not grow at all; the time
    // depends on what else the machine is doing.
    XCTAssertLessThanOrEqual(late.rounds * 10, early.rounds * 11)
    XCTAssertLessThan(late.time, early.time * 3)
    XCTAssertEqual(bus.model.findings, [])
  }
}
