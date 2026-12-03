import GPIOBus
import PL061GPIO
import PL061Simulation
import TarwinDeviceKit
import XCTest

/// The driver on QEMU's PL061, and the Swift model held to the emulator's:
/// the same driver doing the same things on both has to see the same.
final class QEMUTests: XCTestCase {
  /// A controller with its pins, whichever implements it.
  private struct Board {
    let registers: any MmioRegisterBackend
    let drive: (Int, Bool) throws -> Void
    let asserted: () throws -> Bool
    /// The levels the controller drove a line to, changes only.
    let history: (Int) -> [Bool]

    static func emulator() throws -> Board {
      let board = try QEMUBoard()
      return Board(
        registers: board, drive: { try board.drive(line: $0, high: $1) },
        asserted: { try board.interruptAsserted }, history: { board.driven[$0] ?? [] })
    }
    static func model() -> Board {
      let model = SimulatedPL061(latchesLevels: true)
      return Board(
        registers: model, drive: { model.drive(line: $0, high: $1) },
        asserted: { model.interruptAsserted }, history: { model.history(line: $0) })
    }
  }

  private struct Bench {
    let board: Board
    let environment: PL061Tests.Environment
    let manager = PL061Tests.Manager(properties: ["dt.compatible": .string("arm,pl061")])
    let driver: PL061Driver

    init(_ board: Board) async throws {
      self.board = board
      environment = PL061Tests.Environment(model: board.registers)
      driver = PL061Driver(environment: environment, port: 70, key: 71)
      try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    }
    func line(_ number: Int) throws -> GPIOScopedLine {
      GPIOScopedLine(controller: try XCTUnwrap(manager.registered?.bus), line: number)
    }
    @discardableResult func deliver() throws -> Int {
      var count = 0
      while try board.asserted(), count < 16 {
        let before = environment.line.completions
        driver.interruptDelivered()
        count += 1
        if environment.line.completions == before { break }
      }
      return count
    }
  }

  func testDriverRunsTheEmulatedController() async throws {
    let bench = try await Bench(.emulator())
    // An output drives its pin.
    let output = try bench.line(0)
    try output.configure(.output(high: true)).get()
    XCTAssertEqual(bench.board.history(0).last, true)
    XCTAssertTrue(try output.read().get())
    try output.write(high: false).get()
    XCTAssertEqual(bench.board.history(0).last, false)
    // An input reads its pin.
    let input = try bench.line(3)
    XCTAssertFalse(try input.read().get())
    try bench.board.drive(3, true)
    XCTAssertTrue(try input.read().get())
    try bench.board.drive(3, false)
    // A falling edge: the key on the machine's line 3 being pressed.
    let edge = InterruptSource(
      interrupt: InterruptHandle(rawValue: 9)!,
      backend: try input.interrupt(trigger: .fallingEdge).get())
    try edge.bind(port: 90, key: 3).get()
    try bench.board.drive(3, true)
    XCTAssertEqual(try bench.deliver(), 0)
    try bench.board.drive(3, false)
    XCTAssertEqual(try bench.deliver(), 1)
    XCTAssertEqual(bench.environment.notified.map(\.key), [3])
    XCTAssertFalse(try bench.board.asserted())
    XCTAssertEqual(edge.noteDelivery(), .pending)
    try edge.complete().get()
    XCTAssertEqual(try bench.deliver(), 0)
    // A level: again and again until it goes away.
    let level = InterruptSource(
      interrupt: InterruptHandle(rawValue: 10)!,
      backend: try bench.line(6).interrupt(trigger: .levelHigh).get())
    try level.bind(port: 91, key: 6).get()
    try bench.board.drive(6, true)
    for _ in 0..<3 {
      XCTAssertEqual(try bench.deliver(), 1)
      XCTAssertEqual(level.noteDelivery(), .pending)
      try level.complete().get()
    }
    try bench.deliver()
    try bench.board.drive(6, false)
    XCTAssertEqual(level.noteDelivery(), .pending)
    try level.complete().get()
    XCTAssertEqual(try bench.deliver(), 0)
    XCTAssertEqual(bench.environment.notified.map(\.key), [3, 6, 6, 6, 6])
    // Suspended, nothing interrupts; resumed, it does again.
    try await bench.driver.suspend(target: .off).get()
    try bench.board.drive(6, true)
    XCTAssertFalse(try bench.board.asserted())
    try await bench.driver.resume().get()
    XCTAssertEqual(try bench.deliver(), 1)
    try await bench.driver.stop(reason: .shutdown).get()
    XCTAssertFalse(try bench.board.asserted())
  }

  /// What one board showed over a run.
  private struct Trace: Equatable {
    var steps: [String] = []
  }

  private func run(_ board: Board, seed: UInt64, steps: Int) async throws -> Trace {
    let bench = try await Bench(board)
    var random = Lehmer(state: seed)
    var trace = Trace()
    var sources = [InterruptSource?](repeating: nil, count: 8)
    var outputs = [Bool?](repeating: nil, count: 8)
    var outside = [Bool](repeating: false, count: 8)
    func note(_ text: String) { trace.steps.append(text) }
    func outcome<Value>(_ result: Result<Value, DriverError>) -> String {
      switch result {
      case .success(let value): return value is Void ? "ok" : "\(value)"
      case .failure(.invalidRequest): return "invalid"
      case .failure(let error): return "\(error)"
      }
    }
    for _ in 0..<steps {
      let number = Int.random(in: 0..<8, using: &random)
      let line = try bench.line(number)
      switch Int.random(in: 0..<8, using: &random) {
      case 0:
        // Never against what the outside drives.
        let high = outside[number]
        let result = line.configure(.output(high: high))
        if case .success = result { outputs[number] = high }
        note("output \(number) \(high) \(outcome(result))")
      case 1:
        note("input \(number) \(outcome(line.configure(.input)))")
        outputs[number] = nil
      case 2:
        let high = outside[number]
        note("write \(number) \(high) \(outcome(line.write(high: high)))")
      case 3, 4:
        let high = Bool.random(using: &random)
        if outputs[number] == nil {
          try board.drive(number, high)
          outside[number] = high
          note("drive \(number) \(high)")
        }
      case 5:
        let trigger = GPIOTrigger.allCases.randomElement(using: &random)!
        let result = line.interrupt(trigger: trigger)
        if case .success(let backend) = result {
          let source = InterruptSource(
            interrupt: InterruptHandle(rawValue: UInt64(number) + 100)!, backend: backend)
          try source.bind(port: 90, key: UInt64(number)).get()
          sources[number] = source
        }
        note("watch \(number) \(trigger) \(outcome(result.map { _ in }))")
      case 6:
        note("release \(number) \(outcome(line.releaseInterrupt()))")
        sources[number] = nil
      default:
        if let source = sources[number], source.noteDelivery() != .unbound {
          note("complete \(number) \(outcome(source.complete()))")
        }
      }
      let before = bench.environment.notified.count
      let deliveries = try bench.deliver()
      let keys = bench.environment.notified[before...].map(\.key)
      var levels = ""
      for check in 0..<8 { levels += try bench.line(check).read().get() ? "1" : "0" }
      note("  \(deliveries) deliveries \(keys) levels \(levels) asserted \(try board.asserted())")
    }
    return trace
  }

  func testModelAndEmulatorShowTheSameDriverTheSameThings() async throws {
    for seed: UInt64 in [1, 0x9e37_79b9, 0xfeed_f00d] {
      let emulated = try await run(.emulator(), seed: seed, steps: 600)
      let modelled = try await run(.model(), seed: seed, steps: 600)
      XCTAssertEqual(emulated.steps.count, modelled.steps.count)
      for (index, pair) in zip(emulated.steps, modelled.steps).enumerated()
      where pair.0 != pair.1 {
        return XCTFail(
          "seed \(seed) step \(index): emulator \"\(pair.0)\", model \"\(pair.1)\"; after "
            + emulated.steps[max(0, index - 4)..<index].joined(separator: " | "))
      }
    }
  }
}
