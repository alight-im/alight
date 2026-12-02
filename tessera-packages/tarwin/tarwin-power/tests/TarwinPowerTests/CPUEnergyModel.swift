import XCTest

@testable import TarwinPower

final class CPUEnergyModelTests: XCTestCase {
  private func point(_ frequency: UInt64, _ power: UInt32) -> CPUEnergyPoint {
    guard let point = CPUEnergyPoint(frequencyHz: frequency, powerMicrowatts: power) else {
      preconditionFailure("test energy point must be valid")
    }
    return point
  }

  func testBootSortAndExactPerCPULookup() {
    var points = [
      point(400, 20), point(100, 4), point(200, 8),
      point(100, 5), point(50, 2),
    ]
    points.withUnsafeMutableBufferPointer { buffer in
      sortCPUEnergyPoints(UnsafeMutableBufferPointer(start: buffer.baseAddress, count: 3))
      sortCPUEnergyPoints(UnsafeMutableBufferPointer(start: buffer.baseAddress?.advanced(by: 3), count: 2))
    }
    XCTAssertEqual(points.map(\.frequencyHz), [100, 200, 400, 50, 100])

    let ranges = [
      CPUEnergyRange(start: 0, count: 3)!, // first CPU cluster
      CPUEnergyRange(start: 0, count: 3)!, // shared identical cluster table
      CPUEnergyRange(start: 3, count: 2)!, // heterogeneous CPU
      CPUEnergyRange(start: 5, count: 0)!, // no certified model
    ]
    points.withUnsafeBufferPointer { pointBuffer in
      ranges.withUnsafeBufferPointer { rangeBuffer in
        guard let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer) else {
          XCTFail("valid energy model was rejected")
          return
        }
        XCTAssertEqual(models.cpuCount, 4)
        XCTAssertEqual(models.powerMicrowatts(cpu: 0, frequencyHz: 200), 8)
        XCTAssertEqual(models.powerMicrowatts(cpu: 1, frequencyHz: 400), 20)
        XCTAssertEqual(models.powerMicrowatts(cpu: 2, frequencyHz: 50), 2)
        XCTAssertEqual(models.powerMicrowatts(cpu: 2, frequencyHz: 100), 5)
        XCTAssertNil(models.powerMicrowatts(cpu: 0, frequencyHz: 300))
        XCTAssertNil(models.powerMicrowatts(cpu: 0, frequencyHz: 0))
        XCTAssertNil(models.powerMicrowatts(cpu: 3, frequencyHz: 100))
        XCTAssertNil(models.powerMicrowatts(cpu: 4, frequencyHz: 100))
      }
    }
  }

  func testMalformedModelRangesAndFrequenciesAreRejected() {
    func rejected(points: [CPUEnergyPoint], ranges: [CPUEnergyRange], file: StaticString = #filePath, line: UInt = #line) {
      points.withUnsafeBufferPointer { pointBuffer in
        ranges.withUnsafeBufferPointer { rangeBuffer in
          var accepted = false
          if let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer) {
            _ = models.cpuCount
            accepted = true
          }
          XCTAssertFalse(accepted, file: file, line: line)
        }
      }
    }
    let low = point(100, 4)
    let high = point(200, 8)
    rejected(points: [high, low], ranges: [CPUEnergyRange(start: 0, count: 2)!])
    rejected(points: [low, low], ranges: [CPUEnergyRange(start: 0, count: 2)!])
    rejected(points: [low], ranges: [CPUEnergyRange(start: 1, count: 1)!])
    rejected(points: [low], ranges: [CPUEnergyRange(start: 0, count: 2)!])
    rejected(points: [low], ranges: [])

    // The boot-time normalizer makes an unordered firmware slice valid input.
    var unordered = [high, low]
    unordered.withUnsafeMutableBufferPointer { sortCPUEnergyPoints($0) }
    unordered.withUnsafeBufferPointer { pointBuffer in
      [CPUEnergyRange(start: 0, count: 2)!].withUnsafeBufferPointer { rangeBuffer in
        var accepted = false
        if let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer) {
          accepted = models.powerMicrowatts(cpu: 0, frequencyHz: 100) == 4
        }
        XCTAssertTrue(accepted)
      }
    }

    // Sorting groups equal frequencies deterministically, but validation still
    // rejects them: one frequency cannot have two certified power values.
    var duplicates = [point(100, 5), low]
    duplicates.withUnsafeMutableBufferPointer { sortCPUEnergyPoints($0) }
    duplicates.withUnsafeBufferPointer { pointBuffer in
      [CPUEnergyRange(start: 0, count: 2)!].withUnsafeBufferPointer { rangeBuffer in
        var accepted = false
        if let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer) {
          _ = models.cpuCount
          accepted = true
        }
        XCTAssertFalse(accepted)
      }
    }
  }

  func testLedgerConsumesCertifiedModelAndLeavesUnknownFrequencyUnmodelled() throws {
    let points = [point(100, 4), point(200, 8)]
    let ranges = [CPUEnergyRange(start: 0, count: 2)!]
    try points.withUnsafeBufferPointer { pointBuffer in
      try ranges.withUnsafeBufferPointer { rangeBuffer in
        let models = CPUEnergyModelSet(points: pointBuffer, ranges: rangeBuffer)!
        var accountSlots = [EnergyAccountSlot](repeating: .init(), count: 1)
        var cpuSlots = [EnergyCPUSlot](repeating: .init(), count: 1)
        var counterSlots = [EnergyCounterSlot](repeating: .init(), count: 0)
        try accountSlots.withUnsafeMutableBufferPointer { accounts in
          try cpuSlots.withUnsafeMutableBufferPointer { cpus in
            try counterSlots.withUnsafeMutableBufferPointer { counters in
              var ledger = EnergyLedger(id: 31, accounts: accounts, cpus: cpus, counters: counters)!
              let process = try XCTUnwrap(ledger.openProcess(at: 0))
              XCTAssertTrue(
                ledger.switchCPU(
                  0, at: 0, to: process, frequencyHz: 200, energyModels: models))
              XCTAssertTrue(
                ledger.switchCPU(
                  0, at: 1_000_000_000, to: process, frequencyHz: 300,
                  energyModels: models))
              XCTAssertTrue(
                ledger.switchCPU(
                  0, at: 2_000_000_000, to: nil, frequencyHz: 0, energyModels: models))
              let usage = try XCTUnwrap(ledger.close(process))
              XCTAssertEqual(usage.runtimeNs, 2_000_000_000)
              XCTAssertEqual(usage.cpu.microjoules, 8)
              XCTAssertEqual(usage.unmodelledNs, 1_000_000_000)
            }
          }
        }
      }
    }
  }
}
