import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitLowSpeedTransferFuzzingTests: XCTestCase {
  private typealias Target = ([UInt8], inout DeviceKitFuzzBudget) -> DeviceKitFuzzOutcome

  private func run(
    _ input: [UInt8], target: Target, operations: UInt64 = 512
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return target(input, &budget)
  }

  private func validI2cRecord(mode: UInt8 = 0) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 17)
    record[0] = mode
    record[1] = 0
    record[2] = 0x2a
    record[4] = 4
    for descriptor in 0..<4 {
      let base = 5 + descriptor * 3
      record[base] = 0
      record[base + 1] = 0x2a
    }
    return record
  }

  private func validI3cRecord(byteCountLow: UInt8 = 0x2a) -> [UInt8] {
    [0, 0x20, byteCountLow, 0, 0, 0]
  }

  private func validSpiRecord(chipSelect: UInt8 = 0) -> [UInt8] {
    [chipSelect, 0, 10, 138, 132, 30, 0, 42, 0, 0, 0]
  }

  private func validUartRecord(dataBitsSelector: UInt8 = 6, stops: UInt8 = 0) -> [UInt8] {
    [234, 147, 4, 0, dataBitsSelector, 0, stops]
  }

  private func validSdioRecord(form: UInt8 = 0, function: UInt8 = 1) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 12)
    record[0] = form
    record[1] = function
    record[2] = 10
    record[6] = 42
    record[8] = 42
    record[10] = 2
    record[11] = 0x5a
    return record
  }

  func testValidTransferScriptsCompleteInEveryFamily() {
    let cases: [(Target, [UInt8])] = [
      (executeDeviceKitI2cFuzzInput, validI2cRecord()),
      (executeDeviceKitI3cFuzzInput, validI3cRecord()),
      (executeDeviceKitSpiFuzzInput, validSpiRecord()),
      (executeDeviceKitUartFuzzInput, validUartRecord()),
      (executeDeviceKitSdioFuzzInput, validSdioRecord(form: 1)),
      (executeDeviceKitSdioFuzzInput, validSdioRecord(form: 2)),
    ]
    for (target, input) in cases {
      guard case .completed(let coverage) = run(input, target: target) else {
        XCTFail("a valid low-speed transfer script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testAdmissionRefusalsAreOrdinaryFuzzBehavior() {
    let cases: [(Target, [UInt8])] = [
      (executeDeviceKitI2cFuzzInput, validI2cRecord() + validI2cRecord(mode: 3)),
      (executeDeviceKitI3cFuzzInput, validI3cRecord() + validI3cRecord(byteCountLow: 0)),
      (executeDeviceKitSpiFuzzInput, validSpiRecord() + validSpiRecord(chipSelect: 2)),
      (executeDeviceKitUartFuzzInput, validUartRecord() + validUartRecord(dataBitsSelector: 3, stops: 1)),
      (executeDeviceKitSdioFuzzInput, validSdioRecord() + validSdioRecord(function: 0)),
    ]
    for (target, input) in cases {
      guard case .completed(let coverage) = run(input, target: target) else {
        XCTFail("an expected low-speed admission refusal became a target failure")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testTargetExecutionIsDeterministic() {
    let inputs: [(Target, [UInt8])] = [
      (executeDeviceKitI2cFuzzInput, validI2cRecord() + validI2cRecord(mode: 3)),
      (executeDeviceKitI3cFuzzInput, validI3cRecord()),
      (executeDeviceKitSpiFuzzInput, validSpiRecord(chipSelect: 2)),
      (executeDeviceKitUartFuzzInput, validUartRecord(dataBitsSelector: 3, stops: 1)),
      (executeDeviceKitSdioFuzzInput, validSdioRecord(form: 2)),
    ]
    for (target, input) in inputs {
      XCTAssertEqual(run(input, target: target), run(input, target: target))
    }
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = validI2cRecord() + validI2cRecord()
    XCTAssertEqual(run(input, target: executeDeviceKitI2cFuzzInput, operations: 1), .incomplete)
    XCTAssertEqual(
      run(validSpiRecord() + validSpiRecord(), target: executeDeviceKitSpiFuzzInput, operations: 1),
      .incomplete)
  }

  func testCampaignsExecuteEveryLowSpeedTransferAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x6c73, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 1_024)!
    let targets: [Target] = [
      executeDeviceKitI2cFuzzInput,
      executeDeviceKitI3cFuzzInput,
      executeDeviceKitSpiFuzzInput,
      executeDeviceKitUartFuzzInput,
      executeDeviceKitSdioFuzzInput,
    ]
    let seeds: [[UInt8]] = [
      validI2cRecord(), validI3cRecord(), validSpiRecord(), validUartRecord(), validSdioRecord(),
    ]
    for target in targets {
      let result = runDeviceKitFuzzCampaign(
        configuration: configuration, seeds: seeds, execute: target)
      XCTAssertNil(result.failure)
      XCTAssertEqual(result.executions, 96)
      XCTAssertGreaterThan(result.coverageEdges, 0)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func repeated(_ record: [UInt8], records: Int) -> [UInt8] {
    var input: [UInt8] = []
    for _ in 0..<records { input.append(contentsOf: record) }
    return input
  }

  private func measure(record: [UInt8], records: Int, target: Target) -> UInt64 {
    let input = repeated(record, records: records)
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, target: target) else {
        XCTFail("transfer fuzz benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Each adapter's fixture is fixed-size, so cost must scale with the number
  /// of scripted records and decoded I2C segments rather than with campaign
  /// history. Eight times the records must stay close to linear execution.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let cases: [(String, Target, [UInt8])] = [
      ("I2C", executeDeviceKitI2cFuzzInput, validI2cRecord()),
      ("I3C", executeDeviceKitI3cFuzzInput, validI3cRecord()),
      ("SPI", executeDeviceKitSpiFuzzInput, validSpiRecord()),
      ("UART", executeDeviceKitUartFuzzInput, validUartRecord()),
      ("SDIO", executeDeviceKitSdioFuzzInput, validSdioRecord(form: 2)),
    ]
    for (name, target, record) in cases {
      let small = measure(record: record, records: 8, target: target)
      let large = measure(record: record, records: 64, target: target)
      print("\(name) fuzz oracle benchmark: \(small) ns small, \(large) ns large")
      XCTAssertLessThanOrEqual(
        large, small * 12 + 5_000_000,
        "\(name) fuzz oracle cost grew faster than linear script execution")
    }
  }
}
