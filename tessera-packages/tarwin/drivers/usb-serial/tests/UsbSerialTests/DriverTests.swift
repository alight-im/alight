import SerialPort
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbSerial
import UsbSerialSimulation
import UsbSimulation
import XCTest

/// The class driver against a simulated adapter, through the USB driver's
/// ring session and a simulated xHCI.
final class DriverTests: XCTestCase {
  private let fast = SerialLineCoding(
    bitsPerSecond: 115_200, dataBits: 8, parity: .none, stopBits: .one)

  // MARK: Bring-up

  func testBringUpLowersTheLinesAndLearnsTheLineCoding() throws {
    let rig = try Rig()
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.events, [.ready(registration)])
    XCTAssertTrue(registration.sendsBreak)
    XCTAssertTrue(registration.reportsSignals)
    XCTAssertEqual(rig.adapter.journal.first, .controlLines(0, sentBefore: 0))
    XCTAssertEqual(
      rig.driver.lineCoding,
      SerialLineCoding(bitsPerSecond: 9600, dataBits: 8, parity: .none, stopBits: .one))
    XCTAssertEqual(rig.driver.controlLines, [])
    rig.assertClean()
  }

  func testAFunctionWithoutLineRequestsStillCarriesBytes() throws {
    var options = SimulatedSerialAdapter.Options()
    options.capabilities = 0
    options.notifies = false
    let rig = try Rig(options)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertFalse(registration.sendsBreak)
    XCTAssertFalse(registration.reportsSignals)
    XCTAssertNil(rig.driver.lineCoding)
    let bytes = pattern(300, seed: 1)
    XCTAssertEqual(rig.client.send(bytes), bytes.count)
    rig.adapter.receive(bytes.reversed())
    XCTAssertTrue(
      try rig.run { rig.adapter.sent.count == bytes.count && rig.client.received.count == bytes.count })
    XCTAssertEqual(rig.adapter.sent, bytes)
    XCTAssertEqual(rig.client.received, bytes.reversed())
    // What the function does not have, the client is told.
    rig.client.request(.setLineCoding(fast, tag: 1))
    rig.client.request(.setControlLines(.dataTerminalReady, tag: 2))
    rig.client.request(.sendBreak(milliseconds: 100, tag: 3))
    XCTAssertTrue(try rig.run { rig.client.replies.count == 3 })
    XCTAssertEqual(rig.client.replies, [1: .unsupported, 2: .unsupported, 3: .unsupported])
    XCTAssertNil(rig.driver.lineCoding)
    XCTAssertEqual(rig.driver.controlLines, [])
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testTheDataSettingIsSelectedBeforeBytesMove() throws {
    var options = SimulatedSerialAdapter.Options()
    options.idleSetting = true
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    let bytes = pattern(1000, seed: 2)
    rig.client.send(bytes)
    rig.adapter.receive(bytes)
    XCTAssertTrue(
      try rig.run { rig.adapter.sent.count == bytes.count && rig.client.received.count == bytes.count })
    XCTAssertEqual(rig.adapter.sent, bytes)
    XCTAssertEqual(rig.client.received, bytes)
    rig.assertClean()
  }

  func testNothingHappensBeforeStart() throws {
    let rig = try Rig()
    rig.client.send([1, 2, 3])
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.driver.state, .idle)
    XCTAssertEqual(rig.adapter.sent, [])
    XCTAssertEqual(rig.adapter.journal, [])
    // What waited goes once the function is up.
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(try rig.run { rig.adapter.sent == [1, 2, 3] })
  }

  // MARK: Bytes

  func testBytesArriveInOrderBothWays() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    // More than the stream or the lanes hold at once, in uneven pieces.
    let outgoing = pattern(60_000, seed: 3)
    let incoming = pattern(70_001, seed: 4)
    var next = 0
    var fed = 0
    var piece = 1
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        while next < outgoing.count {
          let end = min(outgoing.count, next + piece)
          guard rig.client.request(.data(Array(outgoing[next..<end]))) else { break }
          next = end
          piece = piece % SerialStreamLimits.recordBytes + 1
        }
        if fed < incoming.count, rig.adapter.bytesWaiting < 3000 {
          let end = min(incoming.count, fed + 1 + (fed * 7) % 1500)
          rig.adapter.receive(Array(incoming[fed..<end]))
          fed = end
        }
        return rig.adapter.sent.count == outgoing.count
          && rig.client.received.count == incoming.count
      })
    XCTAssertEqual(rig.adapter.sent, outgoing)
    XCTAssertEqual(rig.client.received, incoming)
    let counters = rig.driver.counters
    XCTAssertEqual(counters.bytesSent, UInt64(outgoing.count))
    XCTAssertEqual(counters.bytesReceived, UInt64(incoming.count))
    XCTAssertEqual(counters.bytesLost + counters.receiveErrors + counters.recordsRefused, 0)
    // Bytes that waited together left together.
    XCTAssertLessThan(rig.adapter.transfersTaken, outgoing.count / 100)
    XCTAssertGreaterThan(rig.hostSignals, 0)
    rig.assertClean()
  }

  func testAClientThatDoesNotReadHoldsTheDeviceOffAndLosesNothing() throws {
    var configuration = UsbSerialConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    let incoming = pattern(40_000, seed: 5)
    rig.adapter.receive(incoming)
    rig.client.reads = false
    for _ in 0..<400 { try rig.turn() }
    // The driver took what its lanes hold and no more.
    let held = incoming.count - rig.adapter.bytesWaiting
    XCTAssertGreaterThan(held, 0)
    XCTAssertGreaterThan(rig.adapter.bytesWaiting, 0)
    for _ in 0..<200 { try rig.turn() }
    XCTAssertEqual(incoming.count - rig.adapter.bytesWaiting, held)
    // And still serves the other direction meanwhile.
    rig.client.send([9, 8, 7])
    XCTAssertTrue(try rig.run { rig.adapter.sent == [9, 8, 7] })
    rig.client.reads = true
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.client.received.count == incoming.count })
    XCTAssertEqual(rig.client.received, incoming)
    XCTAssertEqual(rig.driver.counters.bytesLost, 0)
    rig.assertClean()
  }

  func testADeviceThatDoesNotTakeBytesHoldsTheClientOff() throws {
    var configuration = UsbSerialConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    let outgoing = pattern(100_000, seed: 6)
    var next = 0
    for _ in 0..<600 {
      next += rig.client.send(Array(outgoing[next..<min(outgoing.count, next + 4000)]))
      try rig.turn()
    }
    // The driver holds a bounded amount; the rest stays with the client.
    let taken = next
    XCTAssertLessThan(taken, outgoing.count)
    for _ in 0..<200 {
      next += rig.client.send(Array(outgoing[next..<min(outgoing.count, next + 4000)]))
      try rig.turn()
    }
    XCTAssertEqual(next, taken)
    XCTAssertEqual(rig.adapter.sent, [])
    rig.adapter.holdsOutput = false
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        next += rig.client.send(Array(outgoing[next..<min(outgoing.count, next + 4000)]))
        return rig.adapter.sent.count == outgoing.count
      })
    XCTAssertEqual(rig.adapter.sent, outgoing)
    rig.assertClean()
  }

  func testRecordsThatAreNoRequestAreCountedAndSkipped() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.client.send([1])
    var junk = RingRecord()
    junk.words[0] = 0xdead_beef
    guard case .transferred = rig.client.toDriver.push(junk) else { return XCTFail("ring full") }
    // An event is not a request either.
    let event = try XCTUnwrap(SerialEvent.signals([.overrun]).record())
    guard case .transferred = rig.client.toDriver.push(event) else { return XCTFail("ring full") }
    rig.client.send([2])
    XCTAssertTrue(try rig.run { rig.adapter.sent.count == 2 })
    XCTAssertEqual(rig.adapter.sent, [1, 2])
    XCTAssertEqual(rig.driver.counters.recordsRefused, 2)
    XCTAssertEqual(rig.driver.state, .running)
  }

  // MARK: Line requests

  func testALineRequestTakesEffectBetweenTheBytesAroundIt() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let before = rig.adapter.journal.count
    let first = pattern(9000, seed: 7)
    let second = pattern(5000, seed: 8)
    let third = pattern(700, seed: 9)
    var script: [SerialRequest] = []
    func data(_ bytes: [UInt8]) {
      var at = 0
      while at < bytes.count {
        let end = min(bytes.count, at + SerialStreamLimits.recordBytes)
        script.append(.data(Array(bytes[at..<end])))
        at = end
      }
    }
    data(first)
    script.append(.setLineCoding(fast, tag: 1))
    data(second)
    script.append(.setControlLines([.dataTerminalReady, .requestToSend], tag: 2))
    script.append(.sendBreak(milliseconds: 250, tag: 3))
    data(third)
    script.append(.drain(tag: 4))
    var next = 0
    var drainedAt: Int?
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        while next < script.count, rig.client.request(script[next]) { next += 1 }
        if drainedAt == nil, rig.client.replies[4] != nil { drainedAt = rig.adapter.sent.count }
        return rig.client.replies.count == 4
      })
    XCTAssertEqual(rig.adapter.sent, first + second + third)
    XCTAssertEqual(
      Array(rig.adapter.journal[before...]),
      [
        .lineCoding([0x00, 0xc2, 0x01, 0x00, 0, 0, 8], sentBefore: first.count),
        .controlLines(3, sentBefore: first.count + second.count),
        .sendBreak(250, sentBefore: first.count + second.count),
      ])
    XCTAssertEqual(rig.client.replies, [1: .done, 2: .done, 3: .done, 4: .done])
    // The drain was answered only once everything before it had left.
    XCTAssertEqual(drainedAt, first.count + second.count + third.count)
    // Replies come in the order of the requests.
    let tags: [UInt32] = rig.client.events.compactMap {
      if case .reply(let tag, _) = $0 { return tag }
      return nil
    }
    XCTAssertEqual(tags, [1, 2, 3, 4])
    XCTAssertEqual(rig.driver.lineCoding, fast)
    XCTAssertEqual(rig.driver.controlLines, [.dataTerminalReady, .requestToSend])
    rig.assertClean()
  }

  func testEveryLineCodingReachesTheDeviceAsTheClassWritesIt() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let codings: [(SerialLineCoding, [UInt8])] = [
      (
        SerialLineCoding(bitsPerSecond: 300, dataBits: 7, parity: .odd, stopBits: .one),
        [0x2c, 0x01, 0, 0, 0, 1, 7]
      ),
      (
        SerialLineCoding(bitsPerSecond: 1_000_000, dataBits: 8, parity: .even, stopBits: .two),
        [0x40, 0x42, 0x0f, 0, 2, 2, 8]
      ),
      (
        SerialLineCoding(bitsPerSecond: 50, dataBits: 5, parity: .mark, stopBits: .onePointFive),
        [50, 0, 0, 0, 1, 3, 5]
      ),
      (
        SerialLineCoding(bitsPerSecond: 19200, dataBits: 6, parity: .space, stopBits: .one),
        [0x00, 0x4b, 0, 0, 0, 4, 6]
      ),
    ]
    for (index, (coding, bytes)) in codings.enumerated() {
      let tag = UInt32(index + 1)
      rig.client.request(.setLineCoding(coding, tag: tag))
      XCTAssertTrue(try rig.run { rig.client.replies[tag] != nil })
      XCTAssertEqual(rig.client.replies[tag], .done)
      XCTAssertEqual(rig.adapter.lineCoding, bytes)
      XCTAssertEqual(rig.driver.lineCoding, coding)
    }
    rig.assertClean()
  }

  func testALineCodingNoLineHasIsRefusedWithoutAskingTheDevice() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let before = rig.adapter.journal
    let was = rig.driver.lineCoding
    rig.client.request(
      .setLineCoding(
        SerialLineCoding(bitsPerSecond: 0, dataBits: 8, parity: .none, stopBits: .one), tag: 1))
    rig.client.request(
      .setLineCoding(
        SerialLineCoding(bitsPerSecond: 9600, dataBits: 9, parity: .none, stopBits: .one), tag: 2))
    XCTAssertTrue(try rig.run { rig.client.replies.count == 2 })
    XCTAssertEqual(rig.client.replies, [1: .invalid, 2: .invalid])
    XCTAssertEqual(rig.adapter.journal, before)
    XCTAssertEqual(rig.driver.lineCoding, was)
    rig.assertClean()
  }

  /// Runs turns with `step` of bus time each: the USB host's time limits
  /// are long next to a turn.
  private func pass(
    _ rig: Rig, step: UInt64 = 10_000, turns: Int = 4000, until finished: () -> Bool
  ) throws -> Bool {
    for _ in 0..<turns {
      if finished() { return true }
      try rig.turn()
      rig.model.advance(microseconds: step)
    }
    return finished()
  }

  func testARequestTheDeviceNeverAnswersFailsAndThePortGoesOn() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let was = rig.driver.lineCoding
    rig.adapter.unresponsive = true
    rig.client.request(.setLineCoding(SerialLineCoding(bitsPerSecond: 115_200), tag: 1))
    XCTAssertTrue(try pass(rig) { rig.client.replies[1] != nil })
    XCTAssertEqual(rig.client.replies[1], .failed)
    XCTAssertEqual(rig.driver.lineCoding, was)
    XCTAssertEqual(rig.driver.state, .running)

    // The device comes back: the same request and bytes after it go through.
    rig.adapter.unresponsive = false
    rig.client.request(.setLineCoding(SerialLineCoding(bitsPerSecond: 115_200), tag: 2))
    let bytes = pattern(300, seed: 5)
    XCTAssertEqual(rig.client.send(bytes), bytes.count)
    XCTAssertTrue(try pass(rig) { rig.client.replies[2] != nil && rig.adapter.sent == bytes })
    XCTAssertEqual(rig.client.replies[2], .done)
    XCTAssertEqual(rig.driver.lineCoding, SerialLineCoding(bitsPerSecond: 115_200))
    rig.assertClean()
  }

  func testAFunctionThatNeverAnswersIsNotBroughtUp() throws {
    let rig = try Rig()
    rig.adapter.unresponsive = true
    rig.collect(rig.driver.start())
    XCTAssertTrue(try pass(rig) { rig.driver.state != .starting })
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertNil(rig.driver.registration)
    XCTAssertTrue(
      rig.events.contains { event in
        if case .failed = event { return true }
        return false
      })
    rig.assertClean()
  }

  func testABreakIsNotAskedOfAFunctionWithoutOne() throws {
    var options = SimulatedSerialAdapter.Options()
    options.capabilities = 0b0010
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    rig.client.request(.sendBreak(milliseconds: 100, tag: 1))
    rig.client.request(.setControlLines(.requestToSend, tag: 2))
    XCTAssertTrue(try rig.run { rig.client.replies.count == 2 })
    XCTAssertEqual(rig.client.replies, [1: .unsupported, 2: .done])
    XCTAssertEqual(rig.adapter.controlLines, 2)
    // The adapter would have recorded a break it does not have.
    rig.assertClean()
  }

  // MARK: Signals

  func testLineStateReachesTheClient() throws {
    for packet: UInt16 in [16, 8, 10] {
      var options = SimulatedSerialAdapter.Options()
      options.notificationPacket = packet
      let rig = try Rig(options)
      XCTAssertNotNil(try rig.start())
      rig.adapter.serialState(0b11)  // carrier and data set ready
      XCTAssertTrue(try rig.run { rig.client.signals.count == 1 }, "packets of \(packet)")
      XCTAssertEqual(rig.client.signals, [[.carrierDetect, .dataSetReady]])
      XCTAssertEqual(rig.driver.signals, [.carrierDetect, .dataSetReady])
      // The same levels again say nothing new.
      rig.adapter.serialState(0b11)
      // An occurrence is reported each time, and is not a level.
      rig.adapter.serialState(0b0100_0011)
      XCTAssertTrue(try rig.run { rig.client.signals.count == 2 })
      XCTAssertEqual(rig.client.signals.last, [.carrierDetect, .dataSetReady, .overrun])
      XCTAssertEqual(rig.driver.signals, [.carrierDetect, .dataSetReady])
      rig.adapter.serialState(0)
      XCTAssertTrue(try rig.run { rig.client.signals.count == 3 })
      XCTAssertEqual(rig.client.signals.last, [])
      XCTAssertEqual(rig.driver.signals, [])
      for _ in 0..<50 { try rig.turn() }
      XCTAssertEqual(rig.client.signals.count, 3)
      rig.assertClean()
    }
  }

  func testSignalsNobodyReadFoldIntoOne() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    // The client stops reading with the stream full of received bytes.
    rig.client.reads = false
    rig.adapter.receive(pattern(20_000, seed: 10))
    for _ in 0..<300 { try rig.turn() }
    rig.adapter.serialState(0b0010_0001)  // carrier, parity error
    for _ in 0..<50 { try rig.turn() }
    rig.adapter.serialState(0b0001_0011)  // carrier, data set ready, framing error
    for _ in 0..<50 { try rig.turn() }
    rig.adapter.serialState(0b0000_0010)  // data set ready only
    for _ in 0..<50 { try rig.turn() }
    rig.client.reads = true
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.client.received.count == 20_000 })
    for _ in 0..<50 { try rig.turn() }
    // The newest levels, and everything that happened meanwhile.
    XCTAssertEqual(rig.client.signals, [[.dataSetReady, .parityError, .framingError]])
    XCTAssertEqual(rig.driver.signals, [.dataSetReady])
    rig.assertClean()
  }

  func testNotificationsThatAreNotSerialStateAreIgnored() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.notify([0xa1, 0x00, 1, 0, 0, 0, 0, 0])  // network connection
    rig.adapter.notify([0xa1, 0x20, 0, 0, 5, 0, 2, 0, 3, 0])  // another interface's
    rig.adapter.notify([0xa1, 0x20, 0, 0, 0, 0, 0xff, 0xff, 3, 0])  // absurd length
    rig.adapter.notify([0xa1, 0x20, 0])  // cut short
    rig.adapter.serialState(1)
    XCTAssertTrue(try rig.run { !rig.client.signals.isEmpty })
    XCTAssertEqual(rig.client.signals, [[.carrierDetect]])
    XCTAssertEqual(rig.driver.state, .running)
  }

  // MARK: Power

  func testSuspendTakesTransfersOffTheBusAndResumePutsThemBack() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.client.send([1, 2, 3])
    XCTAssertTrue(try rig.run { rig.adapter.sent.count == 3 })
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    // Nothing of the function is on the bus: the device can be suspended.
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    rig.client.send([4, 5])
    rig.client.request(.setControlLines(.dataTerminalReady, tag: 1))
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.adapter.sent, [1, 2, 3])
    XCTAssertNil(rig.client.replies[1])
    XCTAssertEqual(rig.session.outstanding, 0)
    rig.collect(rig.driver.resume())
    rig.adapter.receive([7, 7, 7])
    XCTAssertTrue(
      try rig.run { rig.client.replies[1] != nil && rig.client.received == [7, 7, 7] })
    XCTAssertEqual(rig.adapter.sent, [1, 2, 3, 4, 5])
    XCTAssertEqual(rig.client.replies[1], .done)
    XCTAssertEqual(rig.driver.counters.bytesLost, 0)
    rig.assertClean()
  }

  func testBytesOnTheBusAtSuspendGoAfterResume() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    let outgoing = pattern(12_000, seed: 11)
    var next = 0
    for _ in 0..<100 {
      next += rig.client.send(Array(outgoing[next...]))
      try rig.turn()
    }
    rig.collect(rig.driver.suspend())
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    rig.adapter.holdsOutput = false
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.adapter.sent, [])
    rig.collect(rig.driver.resume())
    XCTAssertTrue(
      try rig.run(turns: 10_000) {
        next += rig.client.send(Array(outgoing[next...]))
        return rig.adapter.sent.count == outgoing.count
      })
    XCTAssertEqual(rig.adapter.sent, outgoing)
    XCTAssertEqual(rig.driver.counters.bytesLost, 0)
    rig.assertClean()
  }

  func testRemoteWakePutsTheLineBackOnTheBus() throws {
    var options = SimulatedSerialAdapter.Options()
    options.remoteWake = true
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    // The idle transfers are on the bus before the function is suspended.
    XCTAssertTrue(try rig.run { rig.session.outstanding > 0 })
    rig.collect(rig.driver.suspend())
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    // Every cancellation the suspend caused is accounted for.
    XCTAssertTrue(try rig.run(turns: 20) { rig.session.outstanding == 0 })
    XCTAssertTrue(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: true).get())
    XCTAssertTrue(rig.adapter.suspended && rig.adapter.remoteWakeArmed)

    // Bytes and the line request behind them wait while the adapter
    // sleeps. Bytes arriving on the line wake it: its own resume, not a
    // later host resume, puts the endpoints back and carries them.
    rig.client.send([4, 5, 6])
    XCTAssertTrue(rig.client.request(.setControlLines(.dataTerminalReady, tag: 7)))
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.adapter.sent, [])
    XCTAssertNil(rig.client.replies[7])
    rig.adapter.receive([9])
    XCTAssertTrue(
      try rig.run {
        rig.events.contains(.wokeUp) && rig.driver.state == .running
          && rig.adapter.sent == [4, 5, 6] && rig.client.replies[7] != nil
      })
    XCTAssertFalse(rig.adapter.remoteWakeArmed)
    XCTAssertEqual(rig.client.replies[7], .done)
    XCTAssertTrue(try rig.run { rig.client.received == [9] })
    XCTAssertEqual(rig.driver.counters.bytesLost, 0)
    rig.assertClean()
  }

  func testAnUnarmedAdapterDoesNotWakeTheBus() throws {
    var options = SimulatedSerialAdapter.Options()
    options.remoteWake = true
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(try rig.run { rig.session.outstanding > 0 })
    rig.collect(rig.driver.suspend())
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    // Suspended without arming, line noise stays the device's own.
    XCTAssertFalse(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: false).get())
    XCTAssertTrue(rig.adapter.suspended && !rig.adapter.remoteWakeArmed)
    rig.adapter.receive([9])
    for _ in 0..<20 { try rig.turn() }
    XCTAssertFalse(rig.events.contains(.wokeUp))
    XCTAssertEqual(rig.driver.state, .suspended)
  }

  // MARK: Trouble

  func testAHaltedEndpointIsRecovered() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    // Receive: nothing is lost, the device still has the bytes.
    rig.adapter.stallNext = [0x82]
    let incoming = pattern(5000, seed: 12)
    rig.adapter.receive(incoming)
    XCTAssertTrue(try rig.run { rig.client.received.count == incoming.count })
    XCTAssertEqual(rig.client.received, incoming)
    XCTAssertEqual(rig.driver.counters.receiveErrors, 1)
    // Transmit: the transfer the device refused is lost and counted, and
    // what follows goes through.
    rig.adapter.stallNext = [0x02]
    rig.client.send(pattern(40, seed: 13))
    XCTAssertTrue(try rig.run { rig.driver.counters.bytesLost == 40 })
    let after = pattern(3000, seed: 14)
    rig.client.send(after)
    XCTAssertTrue(try rig.run { rig.adapter.sent.count == after.count })
    XCTAssertEqual(rig.adapter.sent, after)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testAnEndpointThatKeepsFailingEndsTheFunction() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.client.request(.drain(tag: 1))
    XCTAssertTrue(try rig.run { rig.client.replies[1] != nil })
    XCTAssertTrue(
      try rig.run(turns: 5000) {
        rig.adapter.stallNext.insert(0x82)
        rig.adapter.receive([1])
        return rig.driver.state == .failed
      })
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertTrue(rig.events.contains { if case .failed = $0 { return true } else { return false } })
    // And then does nothing more.
    let journal = rig.adapter.journal
    rig.client.request(.setControlLines(.dataTerminalReady, tag: 2))
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.adapter.journal, journal)
  }

  func testUnpluggingEndsTheFunctionAndAnswersWhatWaited() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    rig.client.send(pattern(500, seed: 15))
    rig.client.request(.setLineCoding(fast, tag: 1))
    for _ in 0..<50 { try rig.turn() }
    XCTAssertNil(rig.client.replies[1])
    rig.model.detach(port: 1)
    XCTAssertTrue(try rig.run { rig.driver.state == .removed })
    XCTAssertEqual(rig.events.last, .removed)
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.client.replies[1], .failed)
    XCTAssertEqual(rig.driver.counters.bytesLost, 500)
    XCTAssertEqual(rig.adapter.sent, [])
  }

  func testMemoryThatIsNotWhatTheDriverNeedsIsRefused() throws {
    let rig = try Rig()
    let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { small.deallocate() }
    let other = RingMemory()
    let stream = RingMemory()
    XCTAssertNil(
      UsbSerialDriver(
        function: rig.function, client: UsbDeviceRingClient(ring: other.view)!,
        region: UsbTransferRegion(small), stream: stream.view))
    var none = UsbSerialConfiguration()
    none.receiveLanes = 0
    let region = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UsbSerialConfiguration().regionBytes, alignment: 4096)
    defer { region.deallocate() }
    let another = RingMemory()
    XCTAssertNil(
      UsbSerialDriver(
        function: rig.function, configuration: none,
        client: UsbDeviceRingClient(ring: another.view)!, region: UsbTransferRegion(region),
        stream: stream.view))
  }
}
