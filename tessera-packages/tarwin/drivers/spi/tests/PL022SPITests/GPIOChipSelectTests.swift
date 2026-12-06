import GPIOBus
import SPIBus
import SPIGPIO
import TarwinDeviceKit
import XCTest

/// GPIO chip-select composition tests. They observe the ordering visible to
/// the board: validation before line writes, assertion around the whole
/// upstream transfer, exact target rewriting and terminal ownership after a
/// deselection failure.
final class GPIOChipSelectTests: XCTestCase {
  private final class Line: GPIOLineEndpoint, @unchecked Sendable {
    enum Event: Equatable { case configure(Bool?), write(Bool) }
    var events: [Event] = []
    var failWrites = false
    var failConfigures = false
    var writesBeforeFailure: Int?

    func configure(_ direction: GPIODirection) -> Result<Void, DriverError> {
      if failConfigures { return .failure(.hardware(1, "line cannot configure")) }
      switch direction {
      case .input: events.append(.configure(nil))
      case .output(let high): events.append(.configure(high))
      }
      return .success(())
    }
    func read() -> Result<Bool, DriverError> { .success(false) }
    func write(high: Bool) -> Result<Void, DriverError> {
      let writes = events.reduce(0) { count, event in
        if case .write = event { return count + 1 }
        return count
      }
      if failWrites || writesBeforeFailure.map({ writes >= $0 }) == true {
        return .failure(.hardware(2, "line cannot drive"))
      }
      events.append(.write(high))
      return .success(())
    }
    func interrupt(trigger: GPIOTrigger) -> Result<any InterruptSourceBackend, DriverError> {
      .failure(.unsupported("test line has no interrupt"))
    }
    func releaseInterrupt() -> Result<Void, DriverError> { .success(()) }
  }

  private final class Upstream: SPIPreflightController, @unchecked Sendable {
    var targets: [SPITarget] = []
    var frames: [[UInt16]] = []
    var reads: [Int] = []
    var refusedHertz: UInt32?
    var result: Result<[UInt16], DriverError>?

    func validateTarget(_ target: SPITarget) -> Result<Void, DriverError> {
      guard target.chipSelect == 0, target.chipSelectPolarity == .activeLow else {
        return .failure(.unsupported("wrong upstream physical select"))
      }
      if target.hertz == refusedHertz {
        return .failure(.unsupported("clock cannot be made"))
      }
      return .success(())
    }

    func transfer(
      to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
    ) -> Result<[UInt16], DriverError> {
      targets.append(target)
      frames.append(outgoing)
      reads.append(additionalReadFrames)
      if let result { return result }
      return .success(Array(repeating: 0x5a, count: outgoing.count + additionalReadFrames))
    }
  }

  private func logical(
    chipSelect: UInt16 = 1, frameBits: UInt8 = 8, mode: SPIMode = .mode2,
    hertz: UInt32 = 1_000_000, polarity: SPIChipSelectPolarity = .activeLow
  ) -> SPITarget {
    SPITarget(
      chipSelect: chipSelect, frameBits: frameBits, mode: mode, hertz: hertz,
      chipSelectPolarity: polarity)!
  }

  func testSelectLineIsAssertedAroundExactlyOneRewrittenTransfer() throws {
    let first = Line()
    let second = Line()
    let upstream = Upstream()
    let controller = try SPIGPIOChipSelectController(
      upstream: upstream,
      selectLines: [
        SPIGPIOSelectLine(chipSelect: 0, activeLow: true, line: first),
        SPIGPIOSelectLine(chipSelect: 1, activeLow: true, line: second),
      ])
    XCTAssertEqual(first.events, [.configure(true)])
    XCTAssertEqual(second.events, [.configure(true)])

    let answer = try controller.transfer(
      to: logical(), outgoing: [0x81, 0x02], additionalReadFrames: 2
    ).get()
    XCTAssertEqual(answer, [0x5a, 0x5a, 0x5a, 0x5a])
    XCTAssertEqual(second.events, [.configure(true), .write(false), .write(true)])
    XCTAssertEqual(first.events, [.configure(true)])
    XCTAssertEqual(upstream.targets.count, 1)
    XCTAssertEqual(upstream.targets[0].chipSelect, 0)
    XCTAssertEqual(upstream.targets[0].chipSelectPolarity, .activeLow)
    XCTAssertEqual(upstream.targets[0].frameBits, 8)
    XCTAssertEqual(upstream.targets[0].mode, .mode2)
    XCTAssertEqual(upstream.targets[0].hertz, 1_000_000)
    XCTAssertEqual(upstream.frames, [[0x81, 0x02]])
    XCTAssertEqual(upstream.reads, [2])
  }

  func testActiveHighEvidenceDrivesTheOppositePhysicalLevels() throws {
    let line = Line()
    let upstream = Upstream()
    let controller = try SPIGPIOChipSelectController(
      upstream: upstream,
      selectLines: [SPIGPIOSelectLine(chipSelect: 3, activeLow: false, line: line)])
    XCTAssertEqual(line.events, [.configure(false)])
    guard case .success = controller.transfer(
      to: logical(chipSelect: 3, polarity: .activeHigh), outgoing: [1], additionalReadFrames: 0)
    else { return XCTFail("active-high transfer failed") }
    XCTAssertEqual(line.events, [.configure(false), .write(true), .write(false)])
  }

  func testValidationHappensBeforeAnySelectLineWrite() throws {
    let line = Line()
    let upstream = Upstream()
    upstream.refusedHertz = 9
    let controller = try SPIGPIOChipSelectController(
      upstream: upstream,
      selectLines: [SPIGPIOSelectLine(chipSelect: 1, activeLow: true, line: line)])
    let initialEvents = line.events.count

    XCTAssertEqual(
      controller.transfer(to: logical(chipSelect: 2), outgoing: [0], additionalReadFrames: 0),
      .failure(.unsupported("firmware assigns no GPIO line to this SPI chip select")))
    XCTAssertEqual(
      controller.transfer(to: logical(polarity: .activeHigh), outgoing: [0], additionalReadFrames: 0),
      .failure(.firmwareRejected("SPI chip-select polarity contradicts its GPIO evidence")))
    XCTAssertEqual(
      controller.transfer(to: logical(), outgoing: [0x100], additionalReadFrames: 0),
      .failure(.invalidRequest("outgoing frame does not fit the target width")))
    XCTAssertEqual(
      controller.transfer(to: logical(hertz: 9), outgoing: [0], additionalReadFrames: 0),
      .failure(.unsupported("clock cannot be made")))
    XCTAssertEqual(line.events.count, initialEvents)
    XCTAssertTrue(upstream.targets.isEmpty)
  }

  func testUpstreamFailureStillDeselectsAndDeselectFailureIsTerminal() throws {
    let line = Line()
    let upstream = Upstream()
    upstream.result = .failure(.deviceNotResponding)
    let controller = try SPIGPIOChipSelectController(
      upstream: upstream,
      selectLines: [SPIGPIOSelectLine(chipSelect: 1, activeLow: true, line: line)])
    XCTAssertEqual(
      controller.transfer(to: logical(), outgoing: [0], additionalReadFrames: 0),
      .failure(.deviceNotResponding))
    XCTAssertEqual(line.events, [.configure(true), .write(false), .write(true)])

    line.failWrites = true
    upstream.result = nil
    // Assertion failure is pre-publication and touches no upstream transfer.
    XCTAssertEqual(
      controller.transfer(to: logical(), outgoing: [0], additionalReadFrames: 0),
      .failure(.hardware(2, "line cannot drive")))
    XCTAssertEqual(upstream.targets.count, 1)

    // A transfer whose deselect cannot be proved remains an exact transfer,
    // but later admissions fail closed instead of reusing uncertain select ownership.
    line.failWrites = false
    upstream.result = .success([0x66])
    let answer = try controller.transfer(to: logical(), outgoing: [0], additionalReadFrames: 0).get()
    XCTAssertEqual(answer, [0x66])
    line.events = [.configure(true)]
    line.writesBeforeFailure = 1
    upstream.result = .success([0x77])
    let second = try controller.transfer(to: logical(), outgoing: [0], additionalReadFrames: 0).get()
    XCTAssertEqual(second, [0x77])
    XCTAssertTrue(controller.selectOwnershipLost)
    XCTAssertEqual(
      controller.transfer(to: logical(), outgoing: [0], additionalReadFrames: 0),
      .failure(.deviceRemoved))
  }

  func testDuplicateSelectEvidenceIsRefusedBeforeParkingLines() {
    let line = Line()
    do {
      _ = try SPIGPIOChipSelectController(
        upstream: Upstream(),
        selectLines: [
          SPIGPIOSelectLine(chipSelect: 1, activeLow: true, line: line),
          SPIGPIOSelectLine(chipSelect: 1, activeLow: true, line: Line()),
        ])
      XCTFail("duplicate chip-select evidence admitted")
    } catch {
      XCTAssertEqual(error, .firmwareRejected("two GPIO lines claim the same SPI chip select"))
    }
    XCTAssertTrue(line.events.isEmpty)
  }

  func testTransferLineCostDoesNotGrowWithSelectCountOrHistory() throws {
    let upstream = Upstream()
    var lines: [SPIGPIOSelectLine] = []
    var recording: [Line] = []
    for index in 0..<128 {
      let line = Line()
      recording.append(line)
      lines.append(SPIGPIOSelectLine(chipSelect: UInt16(index), activeLow: true, line: line))
    }
    let controller = try SPIGPIOChipSelectController(upstream: upstream, selectLines: lines)
    func one(_ chipSelect: UInt16) throws {
      guard case .success = controller.transfer(
        to: logical(chipSelect: chipSelect), outgoing: [0], additionalReadFrames: 0)
      else { return XCTFail("transfer on select \(chipSelect) failed") }
    }
    try one(127)
    let before = recording[127].events.count
    for _ in 0..<64 { try one(127) }
    XCTAssertEqual(recording[127].events.count - before, 128)
    XCTAssertEqual(upstream.targets.count, 65)
    XCTAssertEqual(recording[0].events.count, 1, "unselected lines are not scanned per transfer")
  }
}
