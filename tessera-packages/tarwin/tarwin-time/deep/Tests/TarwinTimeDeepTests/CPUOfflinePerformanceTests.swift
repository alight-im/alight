import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type boxes keep noncopyable machine objects alive for XCTest's
/// measuring closure while their backing remains pinned by the surrounding
/// buffer scopes.
private final class CPUOfflineAdmissionBox {
  var table: DeepMachineClockAdmission

  init?(storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>) {
    guard let bound = unsafe DeepMachineClockAdmission(
      storage: storage, frequency: 1_000_000_000, bootCPU: 0)
    else { return nil }
    table = consume bound
  }
}

private final class CPUOfflineLaneBox {
  var lane: DeepTimerLane

  init?(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>,
    identities: DeepTimerLaneIdentities
  ) {
    guard let bound = unsafe DeepTimerLane(
      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
      centerStorage: centerStorage, identities: identities, wakesSystem: true)
    else { return nil }
    lane = consume bound
  }
}

private final class CPUOfflineClockBox {
  var clock: DeepTimePageClock

  init?(page: UnsafeMutableRawBufferPointer) {
    guard let start = DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: 0),
      let bound = DeepTimePageClock(
        freshPage: page, start: start, clockResource: 7, powerResource: 9,
        verificationCounter: { 0 })
    else { return nil }
    clock = consume bound
  }
}

private final class CPUOfflineHardwareBox {
  var hardware = OfflineHardware()
}

final class DeepCPUOfflinePerformanceTests: XCTestCase {
  /// CPU-offline evacuation is a bulk machine operation. Its cost must be
  /// the heap movement of the timers actually owned by the lane plus fixed
  /// epoch/participation evidence, never a scan of unrelated CPUs or timer
  /// capacity. Each measured round evacuates a full 1,024-timer lane in both
  /// directions, including the exact readmission needed before a previously
  /// withheld CPU can become the destination again.
  func testFullLaneOfflineEvacuationBenchmark() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { page.deallocate() }
    var admissionSlots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    var sourceMonotonic = Array(repeating: TimerSlot(), count: 1_024)
    var sourceBoot = Array(repeating: TimerSlot(), count: 1_024)
    var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationMonotonic = Array(repeating: TimerSlot(), count: 1_024)
    var destinationBoot = Array(repeating: TimerSlot(), count: 1_024)
    var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)

    try admissionSlots.withUnsafeMutableBufferPointer { admissionStorage in
      try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
        try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
          try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
            try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
              try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
                try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                  let admissionBox = try XCTUnwrap(CPUOfflineAdmissionBox(storage: admissionStorage))
                  guard let proof = offlineScriptedProof(cpu: 1) else {
                    return XCTFail("scripted admission must succeed")
                  }
                  XCTAssertNil(admissionBox.table.record(cpu: 1, outcome: .admitted(proof)))
                  let sourceIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                    monotonicQueue: 11, bootQueue: 22, center: 33))
                  let destinationIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                    monotonicQueue: 44, bootQueue: 55, center: 66))
                  let sourceBox = try XCTUnwrap(CPUOfflineLaneBox(
                    monotonicStorage: sourceMonotonicStorage,
                    bootStorage: sourceBootStorage,
                    centerStorage: sourceCenterStorage,
                    identities: sourceIdentities))
                  let destinationBox = try XCTUnwrap(CPUOfflineLaneBox(
                    monotonicStorage: destinationMonotonicStorage,
                    bootStorage: destinationBootStorage,
                    centerStorage: destinationCenterStorage,
                    identities: destinationIdentities))
                  let clockBox = try XCTUnwrap(CPUOfflineClockBox(page: page))
                  let sourceHardwareBox = CPUOfflineHardwareBox()
                  let destinationHardwareBox = CPUOfflineHardwareBox()
                  let clocks = try XCTUnwrap(clockBox.clock.withKernelClocks(counter: 0) { clocks, _ in clocks })
                  for index in 0..<1_024 {
                    let domain: DeepDeadlineDomain = index % 2 == 0 ? .monotonic : .boot
                    XCTAssertNotNil(sourceBox.lane.arm(
                      on: domain, deadline: 10_000 + UInt64(index) * 17,
                      clock: clocks, counter: 0, tolerance: .strict,
                      cookie: UInt64(index + 1), wakeSource: index % 17 == 0))
                  }

                  let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(
                    capacity: 1_024)
                  defer { entries.deallocate() }
                  measure {
                    let firstQuiesce = deepQuiesceTimerLaneForCPUOffline(
                      cpu: 0, admission: admissionBox.table,
                      lane: &sourceBox.lane,
                      hardware: &sourceHardwareBox.hardware)
                    guard case .quiesced(let firstProof) = firstQuiesce else {
                      XCTFail("first quiesce failed: \(firstQuiesce)")
                      return
                    }
                    let forward = unsafe deepEvacuateOfflineTimerLane(
                      proof: firstProof,
                      source: &sourceBox.lane,
                      destination: &destinationBox.lane,
                      admission: admissionBox.table, destinationCPU: 1,
                      clock: clockBox.clock,
                      destinationHardware: &destinationHardwareBox.hardware,
                      output: entries)
                    guard case .complete(let forwardEvidence) = forward else {
                      XCTFail("forward evacuation failed: \(forward)")
                      return
                    }
                    XCTAssertEqual(forwardEvidence.moved, 1_024)

                    let readmitSource = deepAdmitRefreshedClockCPU(
                      cpu: 0, into: admissionBox.table, clock: clockBox.clock,
                      lane: &sourceBox.lane,
                      hardware: &sourceHardwareBox.hardware)
                    guard case .admitted = readmitSource else {
                      XCTFail("source readmission failed: \(readmitSource)")
                      return
                    }

                    let secondQuiesce = deepQuiesceTimerLaneForCPUOffline(
                      cpu: 1, admission: admissionBox.table,
                      lane: &destinationBox.lane,
                      hardware: &destinationHardwareBox.hardware)
                    guard case .quiesced(let secondProof) = secondQuiesce else {
                      XCTFail("second quiesce failed: \(secondQuiesce)")
                      return
                    }
                    let backward = unsafe deepEvacuateOfflineTimerLane(
                      proof: secondProof,
                      source: &destinationBox.lane,
                      destination: &sourceBox.lane,
                      admission: admissionBox.table, destinationCPU: 0,
                      clock: clockBox.clock,
                      destinationHardware: &sourceHardwareBox.hardware,
                      output: entries)
                    guard case .complete(let backwardEvidence) = backward else {
                      XCTFail("backward evacuation failed: \(backward)")
                      return
                    }
                    XCTAssertEqual(backwardEvidence.moved, 1_024)

                    let readmitDestination = deepAdmitRefreshedClockCPU(
                      cpu: 1, into: admissionBox.table, clock: clockBox.clock,
                      lane: &destinationBox.lane,
                      hardware: &destinationHardwareBox.hardware)
                    guard case .admitted = readmitDestination else {
                      XCTFail("destination readmission failed: \(readmitDestination)")
                      return
                    }
                  }
                  XCTAssertEqual(sourceBox.lane.timerCount, 1_024)
                  XCTAssertEqual(destinationBox.lane.timerCount, 0)
                  XCTAssertEqual(
                    admissionBox.table.refreshParticipation(forCPU: 0), .participating)
                  XCTAssertEqual(
                    admissionBox.table.refreshParticipation(forCPU: 1), .participating)
                }
              }
            }
          }
        }
      }
    }
  }
}
