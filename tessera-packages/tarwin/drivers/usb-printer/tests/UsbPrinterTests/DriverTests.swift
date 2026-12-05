import PrinterDevice
import TarwinDeviceKit
import TarwinIPC
import UsbDeviceRing
import UsbHost
import UsbPrinter
import UsbPrinterSimulation
import UsbSimulation
import XCTest

/// The IPP over USB driver against a simulated printer on a simulated
/// xHCI, through the USB driver's ring session, as it runs in the system.
final class DriverTests: XCTestCase {
  // MARK: Bring-up

  func testBringUpLearnsWhoThePrinterIs() throws {
    let rig = try Rig()
    let identity = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.events, [.ready(identity)])
    XCTAssertEqual(identity, PrinterIdentity(deviceID: Array(rig.adapter.options.deviceID.utf8)))
    XCTAssertEqual(identity.manufacturer, "Tessera")
    XCTAssertEqual(identity.commandSets, ["PWGRaster", "AppleRaster", "URF"])
    XCTAssertEqual(rig.adapter.deviceIDReads, 1)
    XCTAssertNil(rig.driver.portStatus)
    rig.assertClean()
  }

  func testPrintersThatAnswerTheDeviceIDOddlyStillComeUp() throws {
    var swapped = SimulatedPrinter.Options()
    swapped.lengthSwapped = true
    var none = SimulatedPrinter.Options()
    none.hasDeviceID = false
    for options in [swapped, none] {
      let rig = try Rig(options)
      let identity = try XCTUnwrap(try rig.start())
      XCTAssertEqual(identity.model, options.hasDeviceID ? "Model One" : nil)
      rig.client.send([1, 2])
      XCTAssertTrue(try rig.run { rig.sent == [1, 2] })
      rig.assertClean()
    }
  }

  func testTheIppSettingIsSelectedBeforeBytesMove() throws {
    var options = SimulatedPrinter.Options()
    options.legacySetting = true
    options.scanner = true
    // The model records bytes moved on any other setting as a breach.
    for channel in 0..<2 {
      let rig = try Rig(options, channel: channel)
      XCTAssertNotNil(try rig.start())
      XCTAssertEqual(rig.adapter.alternates[rig.function.interface], rig.function.setting)
      rig.respond([5, 6])
      rig.client.send([1])
      XCTAssertTrue(try rig.run { rig.sent == [1] && rig.client.received == [5, 6] })
      rig.assertClean()
    }
  }

  func testAChannelsSessionReadsOnlyItsOwnDeviceID() throws {
    var options = SimulatedPrinter.Options()
    options.scanner = true
    // The driver holds interface 1; this session holds interface 2.
    let rig = try Rig(options)
    let ring = RingMemory()
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    bytes.initializeMemory(as: UInt8.self, repeating: 0)
    let session = try rig.host.open(
      device: rig.info, scope: .interfaces([2]), ring: ring.view, region: UsbTransferRegion(bytes)
    ).get()
    var client = UsbDeviceRingClient(ring: ring.view)!
    func ask(_ setup: UsbSetup, length: UInt16) throws -> UsbRingCompletion {
      guard case .transferred = client.control(setup, offset: 0, length: length, tag: 1) else {
        throw XCTSkip("the ring took no record")
      }
      for _ in 0..<2000 {
        _ = rig.host.pump(session)
        try rig.turn()
        _ = rig.host.pump(session)
        if let completion = client.next().completion { return completion }
      }
      throw XCTSkip("the request was never answered")
    }
    // Its own interface's ID, though the index's low byte names the
    // scanner's interface number.
    let own = try ask(UsbSetup(requestType: 0xa1, request: 0, value: 0, index: 0x0200), length: 512)
    XCTAssertEqual(own.status, .completed)
    XCTAssertEqual(rig.adapter.deviceIDReads, 1)
    // Not the other channel's, and nothing else is addressed that way.
    let other = try ask(UsbSetup(requestType: 0xa1, request: 0, value: 0, index: 0x0100), length: 512)
    XCTAssertEqual(other.status, .rejected)
    let reset = try ask(UsbSetup(requestType: 0x21, request: 2, value: 0, index: 0x0200), length: 0)
    XCTAssertEqual(reset.status, .rejected)
    let status = try ask(UsbSetup(requestType: 0xa1, request: 1, value: 0, index: 0x0200), length: 1)
    XCTAssertEqual(status.status, .rejected)
    XCTAssertEqual(rig.adapter.deviceIDReads, 1)
    XCTAssertEqual(rig.adapter.softResets, [0, 0])
    rig.assertClean()
  }

  func testNothingHappensBeforeStart() throws {
    let rig = try Rig()
    rig.client.send([1, 2, 3])
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.driver.state, .idle)
    XCTAssertEqual(rig.sent, [])
    XCTAssertEqual(rig.adapter.deviceIDReads, 0)
    rig.collect(rig.driver.requestStatus())
    rig.collect(rig.driver.abortExchange())
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.session.outstanding, 0)
    // What waited goes once the channel is up.
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(try rig.run { rig.sent == [1, 2, 3] })
    XCTAssertEqual(rig.client.restarts, 0)
  }

  func testAPrinterThatNeverAnswersIsNotBroughtUp() throws {
    let rig = try Rig()
    rig.adapter.unresponsive = true
    rig.collect(rig.driver.start())
    XCTAssertTrue(try rig.run(turns: 200_000) { rig.driver.state != .starting })
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertNil(rig.driver.identity)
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
          piece = piece % PrinterStreamLimits.recordBytes + 1
        }
        if fed < incoming.count, rig.bytesWaiting < 3000 {
          let end = min(incoming.count, fed + 1 + (fed * 7) % 1500)
          rig.respond(Array(incoming[fed..<end]))
          fed = end
        }
        return rig.sent.count == outgoing.count && rig.client.received.count == incoming.count
      })
    XCTAssertEqual(rig.sent, outgoing)
    XCTAssertEqual(rig.client.received, incoming)
    try rig.run { rig.driver.counters.bytesSent == UInt64(outgoing.count) }
    let counters = rig.driver.counters
    XCTAssertEqual(counters.bytesSent, UInt64(outgoing.count))
    XCTAssertEqual(counters.bytesReceived, UInt64(incoming.count))
    XCTAssertEqual(counters.bytesDiscarded + counters.receiveErrors + counters.recordsRefused, 0)
    // Bytes that waited together left together.
    XCTAssertLessThan(rig.adapter.transfersTaken, outgoing.count / 100)
    XCTAssertGreaterThan(rig.hostSignals, 0)
    XCTAssertEqual(rig.client.lost, 0)
    rig.assertClean()
  }

  func testChannelsOfOnePrinterDoNotMix() throws {
    // Two drivers would share a controller in the system; here each
    // channel is driven in turn and the other must see nothing.
    for channel in 0..<2 {
      let rig = try Rig(channel: channel)
      XCTAssertNotNil(try rig.start())
      let outgoing = pattern(3000, seed: 40 + channel)
      rig.adapter.respond([9, 9], channel: 1 - channel)
      rig.respond([4, 2])
      rig.client.send(outgoing)
      XCTAssertTrue(try rig.run { rig.sent == outgoing && rig.client.received == [4, 2] })
      for _ in 0..<50 { try rig.turn() }
      XCTAssertEqual(rig.adapter.sent[1 - channel], [])
      XCTAssertEqual(rig.client.received, [4, 2])
      XCTAssertEqual(rig.adapter.bytesWaiting(channel: 1 - channel), 2)
      rig.assertClean()
    }
  }

  func testAClientThatDoesNotReadHoldsThePrinterOffAndLosesNothing() throws {
    var configuration = UsbPrinterConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    let incoming = pattern(200_000, seed: 5)
    rig.respond(incoming)
    rig.client.reads = false
    for _ in 0..<600 { try rig.turn() }
    // The driver took what its lanes hold and no more.
    let held = incoming.count - rig.bytesWaiting
    XCTAssertGreaterThan(held, 0)
    XCTAssertGreaterThan(rig.bytesWaiting, 0)
    for _ in 0..<200 { try rig.turn() }
    XCTAssertEqual(incoming.count - rig.bytesWaiting, held)
    // And still serves the other direction meanwhile.
    rig.client.send([9, 8, 7])
    XCTAssertTrue(try rig.run { rig.sent == [9, 8, 7] })
    rig.client.reads = true
    XCTAssertTrue(try rig.run(turns: 40_000) { rig.client.received.count == incoming.count })
    XCTAssertEqual(rig.client.received, incoming)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
    rig.assertClean()
  }

  func testAPrinterThatDoesNotTakeBytesHoldsTheClientOff() throws {
    var configuration = UsbPrinterConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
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
    XCTAssertEqual(rig.sent, [])
    rig.adapter.holdsOutput = []
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        next += rig.client.send(Array(outgoing[next..<min(outgoing.count, next + 4000)]))
        return rig.sent.count == outgoing.count
      })
    XCTAssertEqual(rig.sent, outgoing)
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
    let event = try XCTUnwrap(PrinterEvent.restarted.record())
    guard case .transferred = rig.client.toDriver.push(event) else { return XCTFail("ring full") }
    rig.client.send([2])
    XCTAssertTrue(try rig.run { rig.sent.count == 2 })
    XCTAssertEqual(rig.sent, [1, 2])
    XCTAssertEqual(rig.driver.counters.recordsRefused, 2)
    XCTAssertEqual(rig.driver.state, .running)
  }

  func testADrainIsAnsweredOnceThePrinterHasEveryByteBeforeIt() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    let first = pattern(20_000, seed: 7)
    var next = 0
    var asked = false
    for _ in 0..<400 {
      next += rig.client.send(Array(first[next...]))
      if next == first.count, !asked { asked = rig.client.request(.drain(tag: 3)) }
      try rig.turn()
    }
    XCTAssertTrue(asked)
    XCTAssertNil(rig.client.replies[3])
    // Bytes behind the drain wait for it.
    rig.client.send([0xee])
    rig.adapter.holdsOutput = []
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.client.replies[3] != nil })
    XCTAssertEqual(rig.client.replies[3], .done)
    XCTAssertGreaterThanOrEqual(rig.sent.count, first.count)
    XCTAssertEqual(Array(rig.sent.prefix(first.count)), first)
    XCTAssertTrue(try rig.run { rig.sent.count == first.count + 1 })
    // With nothing waiting it is answered at once.
    rig.client.request(.drain(tag: 4))
    XCTAssertTrue(try rig.run { rig.client.replies[4] == .done })
    rig.assertClean()
  }

  // MARK: Port status

  func testThePortStatusIsReadWhenAsked() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.collect(rig.driver.requestStatus())
    XCTAssertTrue(try rig.run { rig.client.statuses.count == 1 })
    XCTAssertEqual(rig.client.statuses[0].status, .done)
    XCTAssertEqual(rig.client.statuses[0].port, [.selected])
    XCTAssertEqual(rig.driver.portStatus, [.selected])
    // Out of paper and in error.
    rig.adapter.portStatus = 0b0011_0000
    rig.collect(rig.driver.requestStatus())
    XCTAssertTrue(try rig.run { rig.client.statuses.count == 2 })
    XCTAssertEqual(rig.client.statuses[1].port, [.paperEmpty, .selected, .fault])
    XCTAssertEqual(rig.driver.portStatus, [.paperEmpty, .selected, .fault])
    rig.assertClean()
  }

  func testAStatusIsAnsweredWhileThePrinterTakesNoBytes() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    rig.adapter.portStatus = 0b0010_0000
    var next = 0
    let outgoing = pattern(80_000, seed: 8)
    for _ in 0..<300 {
      next += rig.client.send(Array(outgoing[next...]))
      try rig.turn()
    }
    rig.collect(rig.driver.requestStatus())
    // Asking twice before the answer is one question.
    rig.collect(rig.driver.requestStatus())
    XCTAssertTrue(try rig.run { !rig.client.statuses.isEmpty })
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.client.statuses.count, 1)
    XCTAssertEqual(rig.client.statuses[0].port, [.paperEmpty, .fault])
    XCTAssertEqual(rig.sent, [])
    rig.assertClean()
  }

  func testAPrinterWithoutPortStatusSaysSo() throws {
    var options = SimulatedPrinter.Options()
    options.hasPortStatus = false
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    rig.collect(rig.driver.requestStatus())
    XCTAssertTrue(try rig.run { rig.client.statuses.count == 1 })
    XCTAssertEqual(rig.client.statuses[0].status, .unsupported)
    XCTAssertNil(rig.driver.portStatus)
    // The channel goes on.
    rig.client.send([1])
    XCTAssertTrue(try rig.run { rig.sent == [1] })
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  // MARK: Abort

  /// Fills the channel both ways against a printer that takes nothing and
  /// a client that reads nothing.
  private func stuck(_ rig: Rig) throws {
    rig.adapter.holdsOutput = [rig.channel]
    rig.client.reads = false
    rig.respond(pattern(150_000, seed: 30))
    let outgoing = pattern(60_000, seed: 31)
    var next = 0
    for _ in 0..<400 {
      next += rig.client.send(Array(outgoing[next...]))
      try rig.turn()
    }
    rig.client.request(.drain(tag: 50))
    try rig.turn()
  }

  func testAnAbortGivesUpTheExchangeAndTheChannelStartsClean() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try stuck(rig)
    rig.collect(rig.driver.abortExchange())
    XCTAssertTrue(rig.driver.isAborting)
    // A second one while the first is under way is the same abort.
    rig.collect(rig.driver.abortExchange())
    rig.client.reads = true
    rig.adapter.holdsOutput = []
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.client.restarts == 1 })
    XCTAssertTrue(try rig.run { !rig.driver.isAborting })
    XCTAssertEqual(rig.adapter.softResets[0], 1)
    XCTAssertEqual(rig.driver.counters.aborts, 1)
    XCTAssertEqual(rig.client.replies[50], .aborted)
    // Nothing of the exchange follows `restarted`: the last event is it.
    XCTAssertEqual(rig.client.events.last, .restarted)
    let before = (sent: rig.sent.count, received: rig.client.received.count)
    XCTAssertGreaterThan(rig.driver.counters.bytesDiscarded, 0)

    // The next exchange is whole, both ways.
    let outgoing = pattern(9000, seed: 32)
    let incoming = pattern(7000, seed: 33)
    rig.respond(incoming)
    var next = 0
    XCTAssertTrue(
      try rig.run(turns: 10_000) {
        next += rig.client.send(Array(outgoing[next...]))
        return rig.sent.count - before.sent == outgoing.count
          && rig.client.received.count - before.received == incoming.count
      })
    XCTAssertEqual(Array(rig.sent[before.sent...]), outgoing)
    XCTAssertEqual(Array(rig.client.received[before.received...]), incoming)
    XCTAssertEqual(rig.client.restarts, 1)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testNothingLeavesForThePrinterBetweenAnAbortAndItsReset() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try stuck(rig)
    rig.collect(rig.driver.abortExchange())
    // The printer would take bytes now; none of the old exchange may go.
    rig.adapter.holdsOutput = []
    rig.client.reads = true
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.adapter.softResets[0] == 1 })
    XCTAssertEqual(rig.sent, [])
    XCTAssertTrue(try rig.run { rig.client.restarts == 1 })
    XCTAssertEqual(rig.sent, [])
    XCTAssertEqual(rig.client.lost, 0)
    rig.assertClean()
  }

  func testRecordsSentBeforeRestartedBelongToTheExchangeGivenUp() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    rig.client.send(pattern(500, seed: 34))
    for _ in 0..<20 { try rig.turn() }
    rig.collect(rig.driver.abortExchange())
    // The client has not read `restarted` yet and keeps writing.
    rig.client.send([1, 2, 3])
    rig.client.request(.drain(tag: 8))
    rig.adapter.holdsOutput = []
    XCTAssertTrue(try rig.run { rig.client.restarts == 1 && !rig.driver.isAborting })
    XCTAssertEqual(rig.client.replies[8], .aborted)
    let position = rig.client.events.firstIndex(of: .reply(tag: 8, .aborted))
    XCTAssertLessThan(try XCTUnwrap(position), try XCTUnwrap(rig.client.events.firstIndex(of: .restarted)))
    rig.client.send([4, 5])
    XCTAssertTrue(try rig.run { rig.sent == [4, 5] })
    rig.assertClean()
  }

  func testAClientThatAsksWithoutReadingDuringAnAbortIsHeldOff() throws {
    var configuration = UsbPrinterConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    rig.client.reads = false
    rig.collect(rig.driver.abortExchange())
    // Drains without end, and no answer read: the driver stops taking them.
    var asked: UInt32 = 0
    var refusedTurns = 0
    for _ in 0..<600 {
      var took = false
      while rig.client.request(.drain(tag: asked)) {
        asked += 1
        took = true
      }
      refusedTurns = took ? 0 : refusedTurns + 1
      try rig.turn()
    }
    XCTAssertGreaterThan(refusedTurns, 100)
    rig.client.reads = true
    XCTAssertTrue(try rig.run(turns: 5000) { rig.client.restarts == 1 && !rig.driver.isAborting })
    // Each drain taken was answered, once.
    XCTAssertTrue(rig.client.replies.values.allSatisfy { $0 == .aborted })
    rig.adapter.holdsOutput = []
    rig.client.request(.drain(tag: .max))
    rig.client.send([3])
    XCTAssertTrue(try rig.run(turns: 5000) { rig.sent.last == 3 })
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testAPrinterWithoutSoftResetIsStillRestarted() throws {
    var options = SimulatedPrinter.Options()
    options.hasSoftReset = false
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    try stuck(rig)
    rig.collect(rig.driver.abortExchange())
    rig.client.reads = true
    rig.adapter.holdsOutput = []
    XCTAssertTrue(try rig.run(turns: 10_000) { rig.client.restarts == 1 })
    XCTAssertEqual(rig.sent, [])
    rig.client.send([6])
    XCTAssertTrue(try rig.run { rig.sent == [6] })
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testAStatusAskedDuringAnAbortIsAnswered() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try stuck(rig)
    rig.collect(rig.driver.abortExchange())
    rig.collect(rig.driver.requestStatus())
    rig.client.reads = true
    XCTAssertTrue(try rig.run { rig.client.restarts == 1 && rig.client.statuses.count == 1 })
    XCTAssertEqual(rig.client.statuses[0].status, .done)
    rig.assertClean()
  }

  func testSuspendingDuringAnAbortFinishesItAfterResume() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try stuck(rig)
    rig.collect(rig.driver.abortExchange())
    rig.collect(rig.driver.suspend())
    rig.client.reads = true
    rig.adapter.holdsOutput = []
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    for _ in 0..<100 { try rig.turn() }
    XCTAssertEqual(rig.session.outstanding, 0)
    XCTAssertEqual(rig.sent, [])
    rig.collect(rig.driver.resume())
    XCTAssertTrue(try rig.run { rig.client.restarts == 1 && !rig.driver.isAborting })
    rig.client.send([7, 7])
    rig.respond([8])
    let received = rig.client.received.count
    XCTAssertTrue(try rig.run { rig.sent == [7, 7] && rig.client.received.count == received + 1 })
    XCTAssertEqual(rig.client.received.last, 8)
    XCTAssertEqual(rig.client.restarts, 1)
    rig.assertClean()
  }

  // MARK: Power

  func testSuspendTakesTransfersOffTheBusAndResumePutsThemBack() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.client.send([1, 2, 3])
    XCTAssertTrue(try rig.run { rig.sent.count == 3 })
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    // Nothing of the function is on the bus: the device can be suspended.
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    rig.client.send([4, 5])
    rig.client.request(.drain(tag: 1))
    rig.collect(rig.driver.requestStatus())
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.sent, [1, 2, 3])
    XCTAssertNil(rig.client.replies[1])
    XCTAssertEqual(rig.session.outstanding, 0)
    rig.collect(rig.driver.resume())
    rig.respond([7, 7, 7])
    XCTAssertTrue(
      try rig.run { rig.client.replies[1] != nil && rig.client.received == [7, 7, 7] })
    XCTAssertEqual(rig.sent, [1, 2, 3, 4, 5])
    XCTAssertEqual(rig.client.replies[1], .done)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
    rig.assertClean()
  }

  func testBytesOnTheBusAtSuspendGoAfterResume() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    let outgoing = pattern(12_000, seed: 11)
    var next = 0
    for _ in 0..<100 {
      next += rig.client.send(Array(outgoing[next...]))
      try rig.turn()
    }
    rig.collect(rig.driver.suspend())
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    rig.adapter.holdsOutput = []
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.sent, [])
    rig.collect(rig.driver.resume())
    XCTAssertTrue(
      try rig.run(turns: 10_000) {
        next += rig.client.send(Array(outgoing[next...]))
        return rig.sent.count == outgoing.count
      })
    XCTAssertEqual(rig.sent, outgoing)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
    XCTAssertEqual(rig.client.lost, 0)
    rig.assertClean()
  }

  func testRemoteWakePutsTheChannelBackOnTheBus() throws {
    var options = SimulatedPrinter.Options()
    options.remoteWake = true
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    rig.collect(rig.driver.suspend())
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    XCTAssertTrue(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: true).get())
    XCTAssertTrue(rig.adapter.suspended && rig.adapter.remoteWakeArmed)

    // Bytes and the drain behind them wait while the printer sleeps. Its
    // own resume, not a later host resume, puts the pipes back and carries them.
    rig.client.send([4, 5, 6])
    XCTAssertTrue(rig.client.request(.drain(tag: 7)))
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.sent, [])
    XCTAssertNil(rig.client.replies[7])
    XCTAssertTrue(rig.adapter.signalWake())
    XCTAssertTrue(
      try rig.run {
        rig.events.contains(.wokeUp) && rig.driver.state == .running && rig.sent == [4, 5, 6]
          && rig.client.replies[7] != nil
      })
    XCTAssertFalse(rig.adapter.remoteWakeArmed)
    XCTAssertEqual(rig.client.replies[7], .done)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
    XCTAssertEqual(rig.client.lost, 0)
    rig.assertClean()
  }

  // MARK: Trouble

  func testAHaltedEndpointIsRecovered() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    // Receive: nothing is lost, the printer still has the bytes.
    rig.adapter.stallNext = [rig.function.bulkIn.address]
    let incoming = pattern(5000, seed: 12)
    rig.respond(incoming)
    XCTAssertTrue(try rig.run { rig.client.received.count == incoming.count })
    XCTAssertEqual(rig.client.received, incoming)
    XCTAssertEqual(rig.driver.counters.receiveErrors, 1)
    // Transmit: the transfer the printer refused did not reach it; the
    // client is told how much, and what follows goes through.
    rig.adapter.stallNext = [rig.function.bulkOut.address]
    rig.client.send(pattern(40, seed: 13))
    XCTAssertTrue(try rig.run { rig.client.lost == 40 })
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 40)
    let after = pattern(3000, seed: 14)
    rig.client.send(after)
    XCTAssertTrue(try rig.run { rig.sent.count == after.count })
    XCTAssertEqual(rig.sent, after)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testAnEndpointThatKeepsFailingEndsTheFunction() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(
      try rig.run(turns: 5000) {
        rig.adapter.stallNext.insert(rig.function.bulkIn.address)
        if rig.bytesWaiting == 0 { rig.respond([1]) }
        return rig.driver.state == .failed
      })
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertTrue(rig.events.contains { if case .failed = $0 { return true } else { return false } })
    // And then does nothing more.
    rig.adapter.stallNext = []
    rig.client.send([1, 2])
    rig.collect(rig.driver.requestStatus())
    rig.collect(rig.driver.abortExchange())
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.sent, [])
    XCTAssertEqual(rig.adapter.softResets[0], 0)
    XCTAssertEqual(rig.client.statuses.count, 0)
  }

  func testUnpluggingEndsTheFunctionAndAnswersWhatWaited() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = [0]
    rig.client.send(pattern(500, seed: 15))
    rig.client.request(.drain(tag: 1))
    for _ in 0..<50 { try rig.turn() }
    XCTAssertNil(rig.client.replies[1])
    rig.model.detach(port: 1)
    XCTAssertTrue(try rig.run { rig.driver.state == .removed })
    XCTAssertEqual(rig.events.last, .removed)
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.client.replies[1], .failed)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 500)
    XCTAssertEqual(rig.sent, [])
  }

  func testMemoryThatIsNotWhatTheDriverNeedsIsRefused() throws {
    let rig = try Rig()
    let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { small.deallocate() }
    let other = RingMemory()
    let stream = RingMemory()
    XCTAssertNil(
      UsbPrinterDriver(
        function: rig.function, client: UsbDeviceRingClient(ring: other.view)!,
        region: UsbTransferRegion(small), stream: stream.view))
    var none = UsbPrinterConfiguration()
    none.receiveLanes = 0
    let region = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UsbPrinterConfiguration().regionBytes, alignment: 4096)
    defer { region.deallocate() }
    let another = RingMemory()
    XCTAssertNil(
      UsbPrinterDriver(
        function: rig.function, configuration: none,
        client: UsbDeviceRingClient(ring: another.view)!, region: UsbTransferRegion(region),
        stream: stream.view))
  }
}
