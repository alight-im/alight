import TarwinSchedEnergy
import TarwinSchedHosted
import XCTest

/// The hosted composition edge that pins the scheduler's exact firmware-energy
/// model for dispatch-time process-energy accounting.
final class HostedEnergyModelCopyTests: XCTestCase {
  func testCopyPreservesExactPerCPUFrequencyPowerEvidence() {
    let sourcePoints = [
      SchedulerCPUEnergyPoint(frequencyHz: 600_000_000, powerMicrowatts: 80)!,
      SchedulerCPUEnergyPoint(frequencyHz: 1_200_000_000, powerMicrowatts: 220)!,
    ]
    let sourceRanges = [
      SchedulerCPUEnergyRange(offset: 0, count: 2),
      SchedulerCPUEnergyRange(offset: 2, count: 0),
    ]
    sourcePoints.withUnsafeBufferPointer { inPoints in
      sourceRanges.withUnsafeBufferPointer { inRanges in
        guard let source = unsafe SchedulerCPUEnergyAccountingModel(
          points: inPoints, ranges: inRanges)
        else { return XCTFail("valid source model refused") }
        let outputPoint = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!
        let outputRange = SchedulerCPUEnergyRange(offset: 0, count: 0)
        var copiedPoints = [SchedulerCPUEnergyPoint](repeating: outputPoint, count: 2)
        var copiedRanges = [SchedulerCPUEnergyRange](repeating: outputRange, count: 2)
        copiedPoints.withUnsafeMutableBufferPointer { points in
          copiedRanges.withUnsafeMutableBufferPointer { ranges in
            guard let model = unsafe copySchedulerCPUEnergyAccountingModel(
              source, points: points, ranges: ranges)
            else { return XCTFail("exact copy refused") }
            XCTAssertEqual(model.cpuCount, 2)
            XCTAssertEqual(model.powerMicrowatts(cpu: 0, frequencyHz: 600_000_000), 80)
            XCTAssertEqual(model.powerMicrowatts(cpu: 0, frequencyHz: 1_200_000_000), 220)
            XCTAssertNil(model.powerMicrowatts(cpu: 0, frequencyHz: 900_000_000))
            XCTAssertNil(model.powerMicrowatts(cpu: 1, frequencyHz: 600_000_000))
            XCTAssertNil(model.powerMicrowatts(cpu: 2, frequencyHz: 600_000_000))
          }
        }
      }
    }
  }

  func testUndersizedOutputRefusesTheWholeCopy() {
    let sourcePoints = [
      SchedulerCPUEnergyPoint(frequencyHz: 600_000_000, powerMicrowatts: 80)!,
      SchedulerCPUEnergyPoint(frequencyHz: 1_200_000_000, powerMicrowatts: 220)!,
    ]
    let sourceRanges = [SchedulerCPUEnergyRange(offset: 0, count: 2)]
    sourcePoints.withUnsafeBufferPointer { inPoints in
      sourceRanges.withUnsafeBufferPointer { inRanges in
        guard let source = unsafe SchedulerCPUEnergyAccountingModel(
          points: inPoints, ranges: inRanges)
        else { return XCTFail("valid source model refused") }
        let outputPoint = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!
        let outputRange = SchedulerCPUEnergyRange(offset: 0, count: 0)
        var copiedPoints = [SchedulerCPUEnergyPoint](repeating: outputPoint, count: 1)
        var copiedRanges = [SchedulerCPUEnergyRange](repeating: outputRange, count: 1)
        copiedPoints.withUnsafeMutableBufferPointer { points in
          copiedRanges.withUnsafeMutableBufferPointer { ranges in
            var accepted = false
            if let model = unsafe copySchedulerCPUEnergyAccountingModel(
              source, points: points, ranges: ranges)
            {
              _ = model.cpuCount
              accepted = true
            }
            XCTAssertFalse(accepted)
          }
        }
      }
    }
  }

  /// Empty CPUs do not consume flattened output points: later certified
  /// tables are compacted exactly and remain associated with their own CPU.
  func testCopyCompactsAroundExplicitlyEmptyCPUEvidence() {
    let sourcePoints = [
      SchedulerCPUEnergyPoint(frequencyHz: 500_000_000, powerMicrowatts: 50)!,
      SchedulerCPUEnergyPoint(frequencyHz: 900_000_000, powerMicrowatts: 140)!,
    ]
    let sourceRanges = [
      SchedulerCPUEnergyRange(offset: 0, count: 1),
      SchedulerCPUEnergyRange(offset: 1, count: 0),
      SchedulerCPUEnergyRange(offset: 1, count: 1),
    ]
    sourcePoints.withUnsafeBufferPointer { inPoints in
      sourceRanges.withUnsafeBufferPointer { inRanges in
        guard let source = unsafe SchedulerCPUEnergyAccountingModel(
          points: inPoints, ranges: inRanges)
        else { return XCTFail("valid source model refused") }
        let outputPoint = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!
        let outputRange = SchedulerCPUEnergyRange(offset: 0, count: 0)
        var copiedPoints = [SchedulerCPUEnergyPoint](repeating: outputPoint, count: 2)
        var copiedRanges = [SchedulerCPUEnergyRange](repeating: outputRange, count: 3)
        copiedPoints.withUnsafeMutableBufferPointer { points in
          copiedRanges.withUnsafeMutableBufferPointer { ranges in
            guard let model = unsafe copySchedulerCPUEnergyAccountingModel(
              source, points: points, ranges: ranges)
            else { return XCTFail("compacted copy refused") }
            XCTAssertEqual(model.powerMicrowatts(cpu: 0, frequencyHz: 500_000_000), 50)
            XCTAssertNil(model.powerMicrowatts(cpu: 1, frequencyHz: 500_000_000))
            XCTAssertNil(model.powerMicrowatts(cpu: 1, frequencyHz: 900_000_000))
            XCTAssertEqual(model.powerMicrowatts(cpu: 2, frequencyHz: 900_000_000), 140)
          }
        }
      }
    }
  }

  /// The pinned hosted copy is the object a scheduler owner can install:
  /// exact points survive, empty firmware evidence remains unmodelled, and
  /// later mutation of the source backing cannot rewrite the already
  /// published certified copy.
  func testPinnedCopyIsExactAndIndependentOfSourceBacking() {
    let mutablePoints = UnsafeMutableBufferPointer<SchedulerCPUEnergyPoint>.allocate(capacity: 2)
    mutablePoints.initialize(repeating: SchedulerCPUEnergyPoint(
      frequencyHz: 600_000_000, powerMicrowatts: 80)!)
    mutablePoints[1] = SchedulerCPUEnergyPoint(frequencyHz: 1_200_000_000, powerMicrowatts: 220)!
    let ranges = [SchedulerCPUEnergyRange(offset: 0, count: 2), SchedulerCPUEnergyRange(offset: 2, count: 0)]
    defer {
      mutablePoints.deinitialize()
      mutablePoints.deallocate()
    }

    ranges.withUnsafeBufferPointer { rangeBuffer in
      guard let source = unsafe SchedulerCPUEnergyAccountingModel(
        points: UnsafeBufferPointer(mutablePoints), ranges: rangeBuffer)
      else { return XCTFail("valid source model refused") }
      guard let pinned = HostedKernelCPUEnergyModelCopy.pinCopy(of: source)
      else { return XCTFail("pinned copy refused") }
      mutablePoints[0] = SchedulerCPUEnergyPoint(frequencyHz: 600_000_000, powerMicrowatts: 999)!
      XCTAssertEqual(pinned.cpuCount, 2)
      XCTAssertEqual(pinned.pointCount, 2)
      XCTAssertEqual(
        pinned.model.powerMicrowatts(cpu: 0, frequencyHz: 600_000_000), 80)
      XCTAssertEqual(
        pinned.model.powerMicrowatts(cpu: 0, frequencyHz: 1_200_000_000), 220)
      XCTAssertNil(
        pinned.model.powerMicrowatts(cpu: 0, frequencyHz: 900_000_000))
      XCTAssertNil(
        pinned.model.powerMicrowatts(cpu: 1, frequencyHz: 600_000_000))
    }
  }

  /// A machine whose CPUs have no certified operating points is still a
  /// valid pinned model: every frequency is unmodelled rather than charged at
  /// an invented neighboring rate.
  func testPinnedCopyPreservesExplicitlyEmptyFirmwareEvidence() {
    let ranges = [SchedulerCPUEnergyRange(offset: 0, count: 0)]
    let points = UnsafeBufferPointer<SchedulerCPUEnergyPoint>(start: nil, count: 0)
    ranges.withUnsafeBufferPointer { rangeBuffer in
      guard let source = unsafe SchedulerCPUEnergyAccountingModel(
        points: points, ranges: rangeBuffer)
      else { return XCTFail("empty source model refused") }
      guard let pinned = HostedKernelCPUEnergyModelCopy.pinCopy(of: source)
      else { return XCTFail("empty pinned copy refused") }
      XCTAssertEqual(pinned.cpuCount, 1)
      XCTAssertEqual(pinned.pointCount, 0)
      XCTAssertNil(pinned.model.powerMicrowatts(cpu: 0, frequencyHz: 1_000_000_000))
    }
  }

  /// Copying is boot-time work linear in certified operating points. This
  /// benchmark keeps machine width visible without introducing per-dispatch
  /// copying or scanning.
  func testCopyBenchmarkScalesWithCertifiedPoints() {
    measureOperations {
      for cpuCount in [128, 512] {
        var sourcePoints = [SchedulerCPUEnergyPoint]()
        var sourceRanges = [SchedulerCPUEnergyRange]()
        sourcePoints.reserveCapacity(cpuCount)
        sourceRanges.reserveCapacity(cpuCount)
        for cpu in 0..<cpuCount {
          sourcePoints.append(SchedulerCPUEnergyPoint(
            frequencyHz: UInt64(400_000_000 + cpu), powerMicrowatts: 100)!)
          sourceRanges.append(SchedulerCPUEnergyRange(offset: cpu, count: 1))
        }
        sourcePoints.withUnsafeBufferPointer { inPoints in
          sourceRanges.withUnsafeBufferPointer { inRanges in
            guard let source = unsafe SchedulerCPUEnergyAccountingModel(
              points: inPoints, ranges: inRanges)
            else { return XCTFail("scale source refused") }
            let outputPoint = SchedulerCPUEnergyPoint(frequencyHz: 1, powerMicrowatts: 1)!
            let outputRange = SchedulerCPUEnergyRange(offset: 0, count: 0)
            var copiedPoints = [SchedulerCPUEnergyPoint](repeating: outputPoint, count: cpuCount)
            var copiedRanges = [SchedulerCPUEnergyRange](repeating: outputRange, count: cpuCount)
            copiedPoints.withUnsafeMutableBufferPointer { points in
              copiedRanges.withUnsafeMutableBufferPointer { ranges in
                guard let model = unsafe copySchedulerCPUEnergyAccountingModel(
                  source, points: points, ranges: ranges)
                else { return XCTFail("scale copy refused") }
                XCTAssertEqual(model.cpuCount, cpuCount)
                XCTAssertNotNil(model.powerMicrowatts(
                  cpu: cpuCount - 1, frequencyHz: UInt64(400_000_000 + cpuCount - 1)))
              }
            }
          }
        }
      }
    }
  }
}
