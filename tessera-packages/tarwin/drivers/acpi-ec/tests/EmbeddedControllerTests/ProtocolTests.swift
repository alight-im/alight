import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// The port protocol against the model, which objects to anything a real
/// controller would not have understood.
final class ProtocolTests: XCTestCase {
  private func ports(_ model: SimulatedEmbeddedController) throws -> EmbeddedControllerPorts {
    try EmbeddedControllerPorts(ports: model, delay: model)
  }

  func testBytesAreReadFromAndWrittenToTheAddressSpace() throws {
    let model = SimulatedEmbeddedController(latencyMicroseconds: 40)
    for offset in 0...255 { model[UInt8(offset)] = UInt8(truncatingIfNeeded: offset &* 7 &+ 3) }
    var ec = try ports(model)
    XCTAssertEqual(try ec.read(offset: 0x10, count: 1), [0x10 &* 7 &+ 3])
    XCTAssertEqual(
      try ec.read(offset: 0xfc, count: 4), (0xfc...0xff).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
    try ec.write(offset: 0x20, bytes: [0xaa])
    try ec.write(offset: 0x30, bytes: [1, 2, 3])
    XCTAssertEqual(model[0x20], 0xaa)
    XCTAssertEqual([model[0x30], model[0x31], model[0x32]], [1, 2, 3])
    XCTAssertEqual(try ec.read(offset: 0x30, count: 3), [1, 2, 3])
    XCTAssertEqual(try ec.read(offset: 0, count: 0), [])
    XCTAssertEqual(model.findings, [])
    XCTAssertFalse(model.inBurst)
  }

  func testTheWholeAddressSpaceCanBeMovedAtOnce() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    let image = (0..<256).map { UInt8(truncatingIfNeeded: $0 ^ 0x5a) }
    try ec.write(offset: 0, bytes: image)
    XCTAssertEqual(try ec.read(offset: 0, count: 256), image)
    XCTAssertEqual(model.findings, [])
  }

  func testARangeOutsideTheAddressSpaceIsRefusedBeforeThePorts() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    let before = model.accesses
    XCTAssertThrowsError(try ec.read(offset: 0xff, count: 2))
    XCTAssertThrowsError(try ec.write(offset: 0x80, bytes: [UInt8](repeating: 0, count: 129)))
    XCTAssertThrowsError(try ec.read(offset: 0, count: -1))
    XCTAssertEqual(model.accesses, before)
  }

  func testARunOfBytesIsMovedInBurstModeAndBurstModeIsLeft() throws {
    let model = SimulatedEmbeddedController(latencyMicroseconds: 20)
    var ec = try ports(model)
    model[5] = 9
    model[6] = 8
    XCTAssertEqual(try ec.read(offset: 5, count: 2), [9, 8])
    XCTAssertFalse(model.inBurst)
    XCTAssertEqual(model.findings, [])
  }

  func testAControllerWithoutBurstModeStillMovesRuns() throws {
    let model = SimulatedEmbeddedController()
    model.tamper(.noBurst)
    var ec = try ports(model)
    model[5] = 9
    model[6] = 8
    XCTAssertEqual(try ec.read(offset: 5, count: 2), [9, 8])
    let afterFirst = model.now
    // It is not kept waiting for an acknowledgement a second time.
    try ec.write(offset: 7, bytes: [1, 2])
    XCTAssertEqual(model.now, afterFirst)
    XCTAssertEqual([model[7], model[8]], [1, 2])
    XCTAssertEqual(model.findings, [])
  }

  func testWhatAnEarlierOwnerLeftIsCleared() throws {
    let model = SimulatedEmbeddedController()
    model.leave(burst: true, unread: 0x77)
    model[1] = 0x42
    var ec = try ports(model)
    XCTAssertFalse(model.inBurst)
    // The stale byte is not taken for the answer.
    XCTAssertEqual(try ec.read(offset: 1, count: 1), [0x42])
    XCTAssertEqual(ec.counters.strayBytes, 1)
    XCTAssertEqual(model.findings, [])
  }

  func testPortsWithNoControllerBehindThemAreRefused() {
    let model = SimulatedEmbeddedController()
    model.tamper(.absent)
    XCTAssertThrowsError(try ports(model)) { XCTAssertEqual($0 as? DriverError, .deviceNotResponding) }
  }

  func testAControllerThatNeverTakesAByteIsGivenUpInBoundedTime() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    model.tamper(.inputStuck)
    let began = model.now
    XCTAssertThrowsError(try ec.write(offset: 0, bytes: [1])) {
      XCTAssertEqual($0 as? DriverError, .deviceNotResponding)
    }
    // One wait ran out; the driver did not go on writing into a full buffer.
    XCTAssertLessThan(model.now - began, 2 * ECLimits.transactionMicroseconds)
    XCTAssertEqual(model.findings, [])
    XCTAssertEqual(model.writes.count, 0)
    // It works again once the controller does.
    model.tamper(nil)
    try ec.write(offset: 0, bytes: [1])
    XCTAssertEqual(model[0], 1)
  }

  func testAControllerThatNeverAnswersIsGivenUpInBoundedTime() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    model.tamper(.mute)
    let began = model.now
    XCTAssertThrowsError(try ec.read(offset: 0, count: 3)) {
      XCTAssertEqual($0 as? DriverError, .deviceNotResponding)
    }
    XCTAssertLessThan(model.now - began, 4 * ECLimits.transactionMicroseconds)
    XCTAssertEqual(ec.counters.bytesRead, 0)
  }

  func testEventsAreNamedOldestFirst() throws {
    let model = SimulatedEmbeddedController(latencyMicroseconds: 10)
    var ec = try ports(model)
    XCTAssertEqual(try ec.service(), .idle)
    XCTAssertEqual(ec.takeQueries(), [])
    for number: UInt8 in [0x10, 0x20, 0x10, 0xff] { model.raise(number) }
    XCTAssertEqual(try ec.service(), .idle)
    XCTAssertEqual(ec.takeQueries(), [0x10, 0x20, 0x10, 0xff])
    XCTAssertEqual(ec.takeQueries(), [])
    XCTAssertFalse(model.lineAsserted)
    XCTAssertEqual(model.findings, [])
  }

  func testEventsBeyondWhatIsHeldStayWithTheController() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    let raised = (0..<150).map { UInt8(1 + $0 % 255) }
    for number in raised { model.raise(number) }
    var taken = [UInt8]()
    var rounds = 0
    while true {
      rounds += 1
      let state = try ec.service()
      let batch = ec.takeQueries()
      XCTAssertLessThanOrEqual(batch.count, ECLimits.queuedQueries)
      taken += batch
      if state == .idle { break }
      XCTAssertEqual(state, .full)
      XCTAssertFalse(model.pendingEvents.isEmpty)
    }
    XCTAssertEqual(taken, raised)
    XCTAssertGreaterThan(rounds, 1)
  }

  func testAnEventThatIsClaimedAndNeverNamedIsNotAskedForForEver() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    model.tamper(.phantomEvent)
    let before = model.accesses
    XCTAssertEqual(try ec.service(), .stuck)
    XCTAssertEqual(ec.takeQueries(), [])
    XCTAssertLessThan(model.accesses - before, 100)
    // A real event still gets through next to the phantom.
    model.raise(0x33)
    _ = try ec.service()
    XCTAssertEqual(ec.takeQueries(), [0x33])
  }

  func testASingleEmptyEventIsNotHeldAgainstTheController() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    for _ in 0..<(3 * ECLimits.emptyEvents) {
      // Claimed when looked at, gone when asked.
      model.raiseAndWithdraw()
      XCTAssertEqual(try ec.service(), .idle)
    }
    model.raise(4)
    XCTAssertEqual(try ec.service(), .idle)
    XCTAssertEqual(ec.takeQueries(), [4])
  }

  func testARevokedSlotIsReportedAsRemoval() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    model.tamper(.removed)
    XCTAssertThrowsError(try ec.read(offset: 0, count: 2)) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
    XCTAssertThrowsError(try ec.service()) { XCTAssertEqual($0 as? DriverError, .deviceRemoved) }
  }

  /// Benchmark: a byte costs the same port accesses whatever was done
  /// before and wherever it lies.
  func testByteCostStaysFlat() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    func cost(_ body: (inout EmbeddedControllerPorts) throws -> Void) rethrows -> Int {
      let before = model.accesses
      try body(&ec)
      return model.accesses - before
    }
    let firstRead = try cost { _ = try $0.read(offset: 0, count: 1) }
    let firstWrite = try cost { try $0.write(offset: 0, bytes: [1]) }
    let firstRun = try cost { _ = try $0.read(offset: 0, count: 16) }
    for round in 0..<20_000 {
      _ = try ec.read(offset: UInt8(truncatingIfNeeded: round), count: 1)
      if round % 64 == 0 { try ec.write(offset: UInt8(truncatingIfNeeded: round), bytes: [3, 4]) }
    }
    XCTAssertEqual(try cost { _ = try $0.read(offset: 0xff, count: 1) }, firstRead)
    XCTAssertEqual(try cost { try $0.write(offset: 0xff, bytes: [1]) }, firstWrite)
    XCTAssertEqual(try cost { _ = try $0.read(offset: 0xf0, count: 16) }, firstRun)
    // A run costs per byte what a single byte does, plus entering and
    // leaving burst mode once.
    XCTAssertLessThanOrEqual(firstRun, 16 * firstRead + 12)
    XCTAssertEqual(model.findings, [])
  }

  /// Benchmark: an event costs the same however many came before.
  func testEventCostStaysFlat() throws {
    let model = SimulatedEmbeddedController()
    var ec = try ports(model)
    func cost() throws -> Int {
      model.raise(9)
      let before = model.accesses
      _ = try ec.service()
      XCTAssertEqual(ec.takeQueries(), [9])
      return model.accesses - before
    }
    let first = try cost()
    for _ in 0..<50_000 { _ = try cost() }
    XCTAssertEqual(try cost(), first)
  }
}
