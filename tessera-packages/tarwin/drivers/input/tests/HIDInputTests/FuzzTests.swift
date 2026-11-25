import HIDInput
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// Two-sided fuzzing of the bus-independent input driver (DeviceKit.md
/// section 20.4). The family side may send only reports the descriptor
/// declares; the device side may put only such reports on the input ring.
final class InputFuzzTests: XCTestCase {
  private struct Feed {
    let bytes: [UInt8]
    var at = 0
    var empty: Bool { at >= bytes.count }
    mutating func next() -> UInt8 {
      guard at < bytes.count else { return 0 }
      defer { at += 1 }
      return bytes[at]
    }
    mutating func take(_ count: Int) -> [UInt8] { (0..<count).map { _ in next() } }
  }

  private func runFamily(_ input: [UInt8], budget: inout DeviceKitFuzzBudget)
    -> DeviceKitFuzzOutcome
  {
    guard budget.consume() else { return .incomplete }
    var feed = Feed(bytes: input)
    let memory = RingMemory(stride: 64)
    var device: HIDInputDevice<ScriptedDevice>
    do throws(DriverError) {
      var transport = ScriptedDevice(descriptor: Fixtures.keyboard)
      // A one-byte stand-in lets the fuzzed reads exercise successful output
      // reports as well as hardware and malformed-length failures.
      transport.feature = [0]
      device = try HIDInputDevice(transport: transport, writer: memory.writer())
    } catch { return .violation(.invariant(1)) }
    let descriptor = device.descriptor
    var coverage: Set<UInt64> = [1]

    while !feed.empty {
      guard budget.consume() else { return .incomplete }
      let operation = feed.next() % 4
      switch operation {
      case 0, 1:
        let kind: HIDReportKind = operation == 0 ? .output : .feature
        let bytes = feed.take(Int(feed.next() & 7))
        let before = device.transport.sent.count
        switch device.send(bytes, kind: kind) {
        case .success:
          coverage.insert(operation == 0 ? 10 : 11)
          // The keyboard declares exactly one output report, one byte long,
          // and no feature report. A success anywhere else would let client
          // bytes reach the device that the device never described.
          guard kind == .output, bytes.count == 1 else { return .violation(.invariant(2)) }
          guard device.transport.sent.count == before + 1,
            device.transport.sent.last == bytes
          else { return .violation(.invariant(3)) }
        case .failure:
          coverage.insert(operation == 0 ? 12 : 13)
          guard device.transport.sent.count == before else { return .violation(.invariant(4)) }
        }
      case 2:
        let kind = [HIDReportKind.input, .output, .feature][Int(feed.next() % 3)]
        let reportID = feed.next()
        switch device.read(kind, reportID: reportID) {
        case .success(let bytes):
          coverage.insert(20)
          // Independently of the parser: this keyboard has one output report,
          // ID zero because it uses no report IDs, and the scripted transport
          // answers exactly one zero byte for it.
          guard kind == .output, reportID == 0, bytes == [0]
          else { return .violation(.invariant(5)) }
        case .failure: coverage.insert(21)
        }
      default:
        // Re-running native-mode selection is the only other control-path
        // operation a bus binding can make. It must never produce traffic
        // beyond feature reports the descriptor declares.
        let before = device.transport.sent.count
        switch device.selectNativeMode() {
        case .success: coverage.insert(30)
        case .failure: coverage.insert(31)
        }
        for report in device.transport.sent.dropFirst(before) {
          guard (try? HIDReport(report, kind: .feature, descriptor: descriptor)) != nil
          else { return .violation(.invariant(6)) }
        }
      }
    }
    for report in device.transport.sent {
      guard report.count == 1 else { return .violation(.invariant(7)) }
    }
    withExtendedLifetime(memory) {}
    return .completed(coverage: coverage.sorted())
  }

  func testFamilyProtocolFuzzingNeverSendsUndeclaredReports() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x1a9c_0001, iterations: 1200,
      maximumInputBytes: 256, maximumCorpusEntries: 128, operationBudget: 4096)!
    let seeds: [[UInt8]] = [
      [0, 1, 0x2a, 0, 0, 0, 1, 3, 0, 2, 0, 0],
      [1, 1, 0, 0, 4, 1, 2, 3, 4, 5, 2, 2, 1, 3],
      [3, 0, 1, 7, 0, 1, 2, 2, 0, 0],
      [0],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) {
      input, budget in runFamily(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, configuration.iterations)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 5)
  }

  private func drain(
    _ consumer: inout RingEndpoint, _ reader: inout InputReportReader
  ) -> [InputEvent] {
    var events: [InputEvent] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let event = reader.accept(record) { events.append(event) }
    }
    return events
  }

  /// The pen fixture's input shapes, written independently of the parser so a
  /// parser regression is a fuzz failure rather than part of the oracle.
  /// Trailing bytes are sound endpoint padding.
  private func soundPenInput(_ report: [UInt8]) -> Bool {
    switch report.first {
    case 1: return report.count >= 8
    case 2: return report.count >= 3
    default: return false
    }
  }

  private func runDevice(_ input: [UInt8], budget: inout DeviceKitFuzzBudget)
    -> DeviceKitFuzzOutcome
  {
    guard budget.consume() else { return .incomplete }
    var feed = Feed(bytes: input)
    let memory = RingMemory(stride: 64)
    var device: HIDInputDevice<ScriptedDevice>
    do throws(DriverError) {
      device = try HIDInputDevice(
        transport: ScriptedDevice(descriptor: Fixtures.pen), writer: memory.writer())
    } catch { return .violation(.invariant(20)) }
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    var coverage: Set<UInt64> = [1]
    var delivered: UInt64 = 0

    while !feed.empty {
      guard budget.consume() else { return .incomplete }
      let form = feed.next() % 5
      let report: [UInt8]
      switch form {
      case 0:
        // Structurally sound pen input report 1: eight bytes including its ID.
        report = [1] + feed.take(7)
      case 1:
        // Structurally sound consumer-control input report 2.
        report = [2] + feed.take(2)
      default:
        report = feed.take(Int(feed.next() % 13))
      }
      let sound = soundPenInput(report)
      let outcome = device.received(report, timestampNanoseconds: UInt64(report.count))
      let events = drain(&consumer, &reader)
      if sound {
        guard case .success = outcome else { return .violation(.dataLost(sequence: delivered)) }
        guard events.count == 1 else {
          return events.isEmpty
            ? .violation(.dataLost(sequence: delivered))
            : .violation(.duplicatedDelivery(sequence: delivered))
        }
        guard events[0].report == report else { return .violation(.invariant(21)) }
        guard (try? HIDReport(events[0].report, kind: .input, descriptor: device.descriptor)) != nil
        else { return .violation(.invariant(22)) }
        delivered &+= 1
        coverage.insert(form == 0 ? 40 : form == 1 ? 41 : 42)
      } else {
        guard case .failure(.malformed) = outcome, events.isEmpty else {
          return .violation(.invariant(23))
        }
        coverage.insert(43)
      }
    }
    withExtendedLifetime(memory) {}
    return .completed(coverage: coverage.sorted())
  }

  func testDeviceResponseFuzzingNeverDeliversMalformedReports() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .deviceResponses, seed: 0x1a9c_0002, iterations: 1200,
      maximumInputBytes: 256, maximumCorpusEntries: 128, operationBudget: 4096)!
    let seeds: [[UInt8]] = [
      [0, 1, 2, 3, 4, 5, 6, 7, 1, 8, 9, 2, 0, 3, 1, 2],
      [1, 0, 0, 0, 9, 1, 2, 3, 2, 0, 0, 1, 3],
      [2, 12, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12],
      [4],
    ]
    let result = runDeviceKitFuzzCampaign(configuration: configuration, seeds: seeds) {
      input, budget in runDevice(input, budget: &budget)
    }
    if let failure = result.failure {
      XCTFail("iteration \(failure.iteration): \(failure.violation), input \(failure.input)")
    }
    XCTAssertEqual(result.executions, configuration.iterations)
    XCTAssertGreaterThanOrEqual(result.coverageEdges, 4)
  }
}
