@testable import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// Device-response fuzzing (DeviceKit.md section 20.4): the fuzz input
/// drives the family's clients, the controller's events and time, and makes
/// the controller lie.
final class FuzzTests: XCTestCase {
  /// The driver's core with the kernel's delivery of its line. The driver's
  /// own entry points are asynchronous and the campaign is not, so the
  /// campaign drives what they forward to.
  private struct Rig {
    let model: SimulatedEmbeddedController
    let environment: Environment
    let core: ECCore
    let source: InterruptSource
    var seenEdges = 0

    init?(latency: UInt64) {
      model = SimulatedEmbeddedController(latencyMicroseconds: latency)
      environment = Environment(model: model)
      source = InterruptSource(interrupt: InterruptHandle(rawValue: 7)!, backend: environment.line!)
      guard let controller = try? EmbeddedControllerPorts(ports: model, delay: model),
        case .success = source.bind(port: 5, key: 77)
      else { return nil }
      core = ECCore(
        environment: environment, log: Silent(), slot: DeviceSlotHandle(rawValue: 3)!,
        shared: false, interrupt: source, pollMilliseconds: 20, controller: controller)
      core.begin()
    }

    @discardableResult
    mutating func deliver() -> Bool {
      guard let line = environment.line, !line.masked, model.edges > seenEdges else { return false }
      seenEdges = model.edges
      line.masked = true
      if source.noteDelivery() == .pending { core.service() }
      return true
    }
  }

  /// One execution. A controller that told the truth throughout owes every
  /// byte and every event, once and in order, and the model must have
  /// nothing to object to. A lying one must never hold the driver beyond
  /// its bounds and must not be touched once the driver has stopped.
  private func run(_ input: [UInt8], budget: inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome {
    var bytes = input.makeIterator()
    var coverage = Set<UInt64>()
    guard var bench = Rig(latency: UInt64(input.first ?? 0) % 64) else {
      return .violation(.invariant(1))
    }
    let endpoint: any EmbeddedControllerEndpoint = bench.core
    var truthful = true
    var shadow = [UInt8](repeating: 0, count: 256)
    var raised = [UInt8]()
    var taken = [UInt8]()
    var suspended = false
    var stopped = false
    while let operation = bytes.next() {
      guard budget.consume() else { return .incomplete }
      let argument = bytes.next() ?? 0
      let began = bench.model.now
      switch operation % 12 {
      case 0:
        let count = Int(bytes.next() ?? 1) % 9
        let result = endpoint.read(offset: argument, count: count)
        coverage.insert(10 + (result.failure == nil ? 0 : 1))
        if truthful, !suspended, !stopped, Int(argument) + count <= 256 {
          guard case .success(let read) = result,
            read == Array(shadow[Int(argument)..<Int(argument) + count])
          else { return .violation(.dataLost(sequence: UInt64(argument))) }
        }
      case 1:
        let count = Int(bytes.next() ?? 1) % 5
        let data = (0..<count).map { _ in bytes.next() ?? 0 }
        let result = endpoint.write(offset: argument, bytes: data)
        coverage.insert(20 + (result.failure == nil ? 0 : 1))
        if truthful, !suspended, !stopped, Int(argument) + count <= 256 {
          guard case .success = result else { return .violation(.invariant(2)) }
          shadow.replaceSubrange(Int(argument)..<Int(argument) + count, with: data)
        }
      case 2:
        let number = argument == 0 ? 1 : argument
        bench.model.raise(number)
        raised.append(number)
        coverage.insert(30)
      case 3:
        if bench.deliver() { coverage.insert(31) }
      case 4:
        if case .success(let batch) = endpoint.takeQueries() {
          taken += batch
          coverage.insert(32)
        }
      case 5:
        guard !stopped else { break }
        if suspended {
          if case .failure = bench.core.resume() {
            // Only a controller found gone refuses.
            if truthful { return .violation(.invariant(3)) }
            break
          }
        } else if case .failure = bench.core.suspend() {
          if truthful { return .violation(.invariant(4)) }
          break
        }
        suspended.toggle()
        coverage.insert(suspended ? 40 : 41)
      case 6:
        // The controller starts or stops lying.
        let tampers: [SimulatedEmbeddedController.Tamper?] = [
          nil, .inputStuck, .mute, .noBurst, .phantomEvent, .removed, nil, nil,
        ]
        let tamper = tampers[Int(argument) % tampers.count]
        bench.model.tamper(tamper)
        if tamper != nil, tamper != .noBurst { truthful = false }
        coverage.insert(50 + UInt64(Int(argument) % tampers.count))
      case 7:
        bench.model.answerGarbage(seed: argument == 0 ? nil : UInt64(argument))
        if argument != 0 { truthful = false }
        coverage.insert(60)
      case 8:
        bench.model.setLatency(microseconds: UInt64(argument) * 8)
        coverage.insert(61)
      case 9:
        bench.model.raiseAndWithdraw()
        coverage.insert(62)
      case 10:
        guard !stopped, argument % 8 == 0 else { break }
        _ = argument % 16 == 0
          ? bench.core.close(to: .stopped, quiesce: true)
          : bench.core.close(to: .removed, quiesce: false)
        stopped = true
        coverage.insert(70)
      default:
        bench.model.wait(microseconds: UInt64(argument))
      }
      // No single operation may wait on the controller without bound: the
      // longest is a run of bytes, each of which may time out a few times.
      if bench.model.now - began > 64 * ECLimits.transactionMicroseconds {
        return .violation(.hang)
      }
      if stopped {
        let before = bench.model.accesses
        if endpoint.read(offset: 0, count: 1).failure != .deviceRemoved {
          return .violation(.invariant(5))
        }
        if bench.model.accesses != before { return .violation(.invariant(6)) }
      }
    }
    if truthful {
      if !bench.model.findings.isEmpty { return .violation(.invariant(7)) }
      // Every event is owed, once and in order.
      if !stopped {
        if suspended {
          guard case .success = bench.core.resume() else { return .violation(.invariant(8)) }
        }
        var rounds = 0
        while taken.count < raised.count, rounds < raised.count + 4 {
          rounds += 1
          bench.deliver()
          guard case .success(let batch) = endpoint.takeQueries() else {
            return .violation(.invariant(9))
          }
          taken += batch
        }
        if taken.count < raised.count {
          return .violation(.dataLost(sequence: UInt64(taken.count)))
        }
      }
      if taken != Array(raised.prefix(taken.count)) {
        return .violation(.duplicatedDelivery(sequence: UInt64(taken.count)))
      }
      coverage.insert(80)
    } else {
      coverage.insert(81)
    }
    if bench.environment.held { return .violation(.invariant(10)) }
    return .completed(coverage: coverage.sorted())
  }

  func testDeviceResponseFuzzingNeverBreaksTheDriver() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x6563_3039, iterations: 1500, maximumInputBytes: 160,
      maximumCorpusEntries: 128, operationBudget: 4096)!
    let seeds: [[UInt8]] = [
      // A truthful controller at work.
      [5, 1, 0x10, 3, 0xaa, 0xbb, 0xcc, 0, 0x10, 3, 2, 0x10, 3, 0, 4, 0, 0, 0xfc, 8],
      [20, 2, 1, 2, 2, 2, 3, 3, 0, 4, 0, 5, 0, 2, 9, 3, 0, 5, 0, 4, 0],
      [0, 8, 30, 1, 0, 4, 1, 2, 3, 4, 0, 0, 4, 9, 0, 3, 0, 4, 0, 10, 0],
      // Liars.
      [3, 6, 1, 1, 0, 1, 9, 0, 0, 1, 6, 0, 0, 0, 1],
      [0, 6, 2, 0, 5, 4, 2, 7, 3, 0, 6, 0, 2, 8, 3, 0, 4, 0],
      [0, 6, 4, 9, 0, 3, 0, 0, 9, 1, 4, 0, 6, 5, 0, 0, 1, 10, 8],
      [9, 7, 5, 0, 0, 8, 2, 3, 3, 0, 4, 0, 7, 0, 0, 0, 2],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) {
      input, budget in run(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, 1500)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 20)
  }
}
