import HIDInput
import I2CBus
import I2CHID
import I2CHIDSimulation
import Synchronization
import TarwinDeviceKit
import XCTest

/// DeviceKit.md section 20.4, the device's side: the bytes of an input
/// decide what the device answers, when it interrupts, resets, falls
/// silent and goes away. Whatever it does, only reports the descriptor
/// declares reach the input service, a truthful device loses nothing, and
/// a device given up is left alone.
final class FuzzTests: XCTestCase {
  private final class Feed: Sendable {
    private let state: Mutex<(bytes: [UInt8], at: Int)>
    init(_ bytes: [UInt8]) { state = Mutex((bytes, 0)) }
    var empty: Bool { state.withLock { $0.at >= $0.bytes.count } }
    func next() -> UInt8 {
      state.withLock { state in
        guard state.at < state.bytes.count else { return 0 }
        defer { state.at += 1 }
        return state.bytes[state.at]
      }
    }
    func take(_ count: Int) -> [UInt8] { (0..<count).map { _ in next() } }
  }

  /// Answers the device will lie in: how many, and with which bytes.
  private final class Lies: Sendable {
    let pending = Mutex<[[UInt8]]>([])
    func arm(_ answers: [[UInt8]]) { pending.withLock { $0 += answers } }
    func next() -> [UInt8]? { pending.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
  }

  private func run(_ input: [UInt8], budget: inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome {
    let feed = Feed(input)
    let shape = feed.next()
    let configuration: SimulatedI2CHIDConfiguration
    switch shape & 3 {
    case 0: configuration = Fixtures.keyboardDevice(outputRegister: shape & 8 != 0)
    case 1: configuration = Fixtures.touchpadDevice()
    default: configuration = Fixtures.vendorDevice()
    }
    /// A truthful device is one whose answers the input never changes.
    let truthful = shape & 4 != 0
    let model = SimulatedI2CHIDDevice(configuration)
    let lies = Lies()
    if !truthful {
      model.tamper { _, answer in lies.next() ?? answer }
      // Half the liars lie from the first transaction on.
      if shape & 16 != 0 {
        lies.arm((0..<Int(feed.next() & 7)).map { _ in feed.take(Int(feed.next() & 31)) })
      }
    }
    var coverage = Set<UInt64>()
    let listener = Listener()
    guard budget.consume() else { return .incomplete }
    var device: I2CHIDDevice
    do throws(DriverError) {
      device = try I2CHIDDevice(
        bus: model, descriptorRegister: 1, bringUp: Wire(model: model),
        writer: listener.memory.writer())
    } catch {
      if truthful { return .violation(.invariant(1)) }
      coverage.insert(1)
      return .completed(coverage: coverage.sorted())
    }
    coverage.insert(2)
    guard let layout = try? HIDReportDescriptor(bytes: device.device.descriptorBytes) else {
      return .violation(.invariant(2))
    }

    func valid(_ selector: UInt8) -> [UInt8] {
      switch shape & 3 {
      case 0: return [selector & 7, 0, 4 + selector % 90, 0, 0, 0, 0, 0]
      case 1:
        return selector & 1 == 0
          ? Fixtures.touch(x: UInt16(selector) * 4, y: UInt16(selector), scan: UInt16(selector))
          : [1, selector & 3, selector, selector ^ 0x55]
      default: return [0x20, selector, ~selector]
      }
    }

    /// Reports a truthful device handed over that have not been read yet.
    var pending: [[UInt8]] = []
    var expected: [[UInt8]] = []
    var received: [[UInt8]] = []
    var honest = truthful
    var asleep = false
    var deadTransactions: Int?

    func drain() -> DeviceKitFuzzViolation? {
      for event in listener.events() {
        guard (try? HIDReport(event.report, kind: .input, descriptor: layout)) != nil else {
          return .invariant(3)
        }
        received.append(event.report)
      }
      return nil
    }

    while !feed.empty {
      guard budget.consume() else { return .incomplete }
      let operation = feed.next() % 11
      switch operation {
      case 0:
        let report = valid(feed.next())
        model.input(report)
        pending.append(report)
      case 1:
        guard !truthful else { break }
        let garbage = feed.take(Int(feed.next() & 15))
        model.input(garbage)
        honest = false
      case 2:
        guard !asleep, device.phase == .running else { break }
        var served = 0
        while model.interruptAsserted {
          guard budget.consume() else { return .incomplete }
          served += 1
          // The line falls once the device has been read as often as it
          // had something; a driver still at it has stopped listening.
          if served > pending.count + 300 { return .violation(.invariant(4)) }
          switch device.interrupt(timestampNanoseconds: UInt64(served)) {
          case .success(.delivered): coverage.insert(10)
          case .success(.nothing): coverage.insert(11)
          case .success(.reset): coverage.insert(12)
          case .failure(.deviceRemoved): coverage.insert(13)
          case .failure(.hardware): coverage.insert(14)
          case .failure: return .violation(.invariant(5))
          }
          if device.phase != .running { break }
        }
        expected += pending
        pending = []
      case 3:
        model.resetItself()
        pending = []
        coverage.insert(20)
      case 4:
        if asleep {
          if case .success = device.wake() {
            asleep = false
            coverage.insert(21)
          }
        } else if case .success = device.sleep() {
          asleep = true
          coverage.insert(22)
        }
      case 5:
        let reportID = feed.next()
        switch device.read(feed.next() & 1 == 0 ? .feature : .input, reportID: reportID) {
        case .success(let report):
          guard report.count <= HIDLimits.reportBytes else { return .violation(.invariant(6)) }
          coverage.insert(30)
        case .failure(.invalidRequest): coverage.insert(31)
        case .failure(.hardware): coverage.insert(32)
        case .failure: coverage.insert(33)
        }
      case 6:
        let kind: HIDReportKind = feed.next() & 1 == 0 ? .output : .feature
        let bytes = feed.take(Int(feed.next() & 7))
        let before = model.written.count
        switch device.send(bytes, kind: kind) {
        case .success:
          // What was sent is what the device took, when it is honest.
          if honest, model.written.count != before + 1 || model.written.last?.bytes != bytes {
            return .violation(.invariant(7))
          }
          coverage.insert(34)
        case .failure: coverage.insert(35)
        }
      case 7:
        model.advance(milliseconds: UInt64(feed.next()))
      case 8:
        guard !truthful else { break }
        model.silence(feed.next() & 1 == 1)
        honest = false
        coverage.insert(40)
      case 9:
        guard !truthful, feed.next() == 0xa5 else { break }
        model.remove()
        honest = false
        coverage.insert(41)
      default:
        guard !truthful else { break }
        lies.arm((0..<Int(feed.next() & 3) + 1).map { _ in feed.take(Int(feed.next() & 31)) })
        honest = false
        coverage.insert(42)
      }
      if let violation = drain() { return .violation(violation) }
      if device.phase == .failed {
        // Given up or gone: nothing more is asked of the device.
        if let before = deadTransactions, model.transactions != before {
          return .violation(.invariant(8))
        }
        deadTransactions = model.transactions
        coverage.insert(50)
      }
    }

    if truthful {
      // Everything the device had for the driver arrives, once, in order.
      if asleep, case .failure = device.wake() { return .violation(.invariant(9)) }
      while model.interruptAsserted {
        guard budget.consume() else { return .incomplete }
        guard case .success = device.interrupt(timestampNanoseconds: 1) else {
          return .violation(.invariant(10))
        }
      }
      expected += pending
      if let violation = drain() { return .violation(violation) }
      if received.count < expected.count {
        return .violation(.dataLost(sequence: UInt64(received.count)))
      }
      if received.count > expected.count {
        return .violation(.duplicatedDelivery(sequence: UInt64(expected.count)))
      }
      if received != expected { return .violation(.invariant(11)) }
      if device.counters.dropped != 0 || device.counters.malformed != 0 {
        return .violation(.invariant(12))
      }
      if !model.findings.isEmpty { return .violation(.invariant(13)) }
      coverage.insert(60)
    }
    return .completed(coverage: coverage.sorted())
  }

  func testDeviceResponseFuzzingNeverBreaksTheDriver() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x6932_6368, iterations: 1500, maximumInputBytes: 192,
      maximumCorpusEntries: 128, operationBudget: 8192)!
    let seeds: [[UInt8]] = [
      // Truthful keyboard, touchpad and vendor device at work.
      [4, 0, 1, 0, 2, 2, 6, 0, 1, 3, 4, 0, 9, 4, 2, 0, 7, 2],
      [5, 0, 2, 0, 4, 0, 3, 2, 3, 2, 5, 5, 0, 0, 8, 2, 4, 0, 1, 4, 2],
      [6, 0, 1, 5, 0x21, 0, 6, 1, 4, 0x21, 9, 9, 9, 6, 0, 3, 0x22, 1, 2, 5, 0x20, 1, 2],
      // Liars: a wrong HID descriptor, wrong input lengths, garbage reports.
      [16, 1, 30, 30, 0, 0, 1],
      [1, 10, 2, 4, 0xff, 0x7f, 0, 0, 2, 0, 0, 0, 2, 0, 1, 2],
      [0, 1, 5, 9, 9, 9, 9, 9, 2, 1, 0, 2, 10, 0, 2, 0, 0, 0, 5, 2],
      [2, 8, 1, 0, 1, 2, 8, 0, 2, 9, 0xa5, 0, 1, 2, 5, 0x21, 0],
      [9, 0, 1, 10, 3, 3, 1, 0, 9, 3, 1, 0, 9, 3, 1, 0, 9, 2] + [UInt8](repeating: 0, count: 40)
        + [2, 2],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) {
      input, budget in run(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, 1500)
    // Ordinary operation and misbehaviour were both reached.
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 16)
  }

  /// A device that answers every read with noise never gets a report
  /// through that its own descriptor does not declare.
  func testNoiseOnEveryInputReadIsNeverPassedOn() throws {
    var random = Lehmer(state: 0x1234_5678)
    for round in 0..<200 {
      let model = SimulatedI2CHIDDevice(Fixtures.touchpadDevice())
      let listener = Listener()
      var device = try I2CHIDDevice(
        bus: model, descriptorRegister: 1, bringUp: Wire(model: model),
        writer: listener.memory.writer())
      let layout = try HIDReportDescriptor(bytes: Fixtures.touchpad)
      let noise = Mutex(random)
      model.tamper { write, answer in
        guard write.isEmpty else { return answer }
        return noise.withLock { random in
          var bytes = answer.map { _ in UInt8.random(in: 0...255, using: &random) }
          // Often a length that could be true.
          if bytes[1] & 1 == 0 { bytes[0] = UInt8.random(in: 0...17, using: &random); bytes[1] = 0 }
          return bytes
        }
      }
      for _ in 0..<40 where device.phase == .running {
        model.input(Fixtures.touch(x: 1, y: 2, scan: 3))
        _ = device.interrupt(timestampNanoseconds: 1)
        model.advance(milliseconds: 30)
      }
      for event in listener.events() {
        XCTAssertNoThrow(
          try HIDReport(event.report, kind: .input, descriptor: layout), "round \(round)")
      }
      random = noise.withLock { $0 }
    }
  }
}
