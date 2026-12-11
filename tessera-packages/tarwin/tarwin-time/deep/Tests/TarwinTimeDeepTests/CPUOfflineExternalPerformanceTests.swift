import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type lane ownership for XCTest's measuring closure while the
/// caller-pinned arrays below remain alive for every measured iteration.
private final class CPUOfflineExternalLaneBox {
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

final class DeepCPUOfflineExternalPerformanceTests: XCTestCase {
  /// External owner evacuation is a bulk machine operation. Each measured
  /// round moves full 1,024-timer ThreadCpu and Monotonic owner queues in
  /// one direction. Registration replacement is included because evacuation
  /// withdraws the source registration and the reverse migration needs a
  /// fresh destination registration; that center work must stay independent
  /// of queue occupancy.
  func testCPUOfflineExternalQueueBenchmark() throws {
    var sourceLaneMonotonic = Array(repeating: TimerSlot(), count: 1)
    var sourceLaneBoot = Array(repeating: TimerSlot(), count: 1)
    var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var destinationLaneMonotonic = Array(repeating: TimerSlot(), count: 1)
    var destinationLaneBoot = Array(repeating: TimerSlot(), count: 1)
    var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
    var threadSourceSlots = Array(repeating: TimerSlot(), count: 1_024)
    var threadDestinationSlots = Array(repeating: TimerSlot(), count: 1_024)
    var systemSourceSlots = Array(repeating: TimerSlot(), count: 1_024)
    var systemDestinationSlots = Array(repeating: TimerSlot(), count: 1_024)

    try sourceLaneMonotonic.withUnsafeMutableBufferPointer { sourceLaneMonotonicStorage in
      try sourceLaneBoot.withUnsafeMutableBufferPointer { sourceLaneBootStorage in
        try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
          try destinationLaneMonotonic.withUnsafeMutableBufferPointer { destinationLaneMonotonicStorage in
            try destinationLaneBoot.withUnsafeMutableBufferPointer { destinationLaneBootStorage in
              try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                try threadSourceSlots.withUnsafeMutableBufferPointer { threadSourceStorage in
                  try threadDestinationSlots.withUnsafeMutableBufferPointer { threadDestinationStorage in
                    try systemSourceSlots.withUnsafeMutableBufferPointer { systemSourceStorage in
                      try systemDestinationSlots.withUnsafeMutableBufferPointer { systemDestinationStorage in
                        let sourceIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                          monotonicQueue: 111, bootQueue: 122, center: 133))
                        let destinationIdentities = try XCTUnwrap(DeepTimerLaneIdentities(
                          monotonicQueue: 144, bootQueue: 155, center: 166))
                        let sourceLaneBox = try XCTUnwrap(CPUOfflineExternalLaneBox(
                          monotonicStorage: sourceLaneMonotonicStorage,
                          bootStorage: sourceLaneBootStorage,
                          centerStorage: sourceCenterStorage,
                          identities: sourceIdentities))
                        let destinationLaneBox = try XCTUnwrap(CPUOfflineExternalLaneBox(
                          monotonicStorage: destinationLaneMonotonicStorage,
                          bootStorage: destinationLaneBootStorage,
                          centerStorage: destinationCenterStorage,
                          identities: destinationIdentities))
                        let threadSourceBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
                          storage: threadSourceStorage, identity: 201, thread: 501))
                        let threadDestinationBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
                          storage: threadDestinationStorage, identity: 202, thread: 501))
                        let systemSourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
                          storage: systemSourceStorage, identity: 301, domain: .monotonic))
                        let systemDestinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
                          storage: systemDestinationStorage, identity: 302, domain: .monotonic))
                        let clocks = try XCTUnwrap(SystemClocks(frequency: 1_000_000_000, counter: 0))
                        let now = try XCTUnwrap(clocks.read(counter: 0))
                        for index in 0..<1_024 {
                          XCTAssertNotNil(threadSourceBox.queue.arm(
                            deadline: 10_000 + UInt64(index) * 3,
                            consumedCPUTime: 0, at: now, tolerance: .strict,
                            cookie: UInt64(index + 1)))
                          XCTAssertNotNil(systemSourceBox.queue.arm(
                            deadline: 10_000 + UInt64(index) * 5,
                            at: now, tolerance: .strict,
                            cookie: UInt64(index + 1)))
                        }

                        var threadSourceKey = try XCTUnwrap(sourceLaneBox.lane.registerDeadlineSource(
                          token: 201, domain: .monotonic))
                        var threadDestinationKey = try XCTUnwrap(destinationLaneBox.lane.registerDeadlineSource(
                          token: 202, domain: .monotonic))
                        var systemSourceKey = try XCTUnwrap(sourceLaneBox.lane.registerDeadlineSource(
                          token: 301, domain: .monotonic))
                        var systemDestinationKey = try XCTUnwrap(destinationLaneBox.lane.registerDeadlineSource(
                          token: 302, domain: .monotonic))
                        let cpuEntries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(
                          capacity: 1_024)
                        defer { cpuEntries.deallocate() }
                        let systemEntries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(
                          capacity: 1_024)
                        defer { systemEntries.deallocate() }
                        var forward = true

                        measure {
                          if forward {
                            guard let threadPlan = DeepThreadCPUOfflineEvacuationPlan(
                              sourceKey: threadSourceKey, destinationKey: threadDestinationKey,
                              sourceQueueIdentity: 201, destinationQueueIdentity: 202)
                            else {
                              XCTFail("forward ThreadCpu plan construction failed")
                              return
                            }
                            let threadOutcome = unsafe threadPlan.evacuate(
                              sourceQueue: &threadSourceBox.queue,
                              destinationQueue: &threadDestinationBox.queue,
                              sourceLane: &sourceLaneBox.lane,
                              destinationLane: &destinationLaneBox.lane,
                              clock: clocks, counter: 0,
                              consumedCPUTime: 100, output: cpuEntries)
                            guard case .complete(let threadBatch) = threadOutcome else {
                              XCTFail("forward ThreadCpu evacuation failed: \(threadOutcome)")
                              return
                            }
                            XCTAssertEqual(threadBatch.moved, 1_024)

                            guard let systemPlan = DeepSystemClockOfflineEvacuationPlan(
                              domain: .monotonic,
                              sourceKey: systemSourceKey, destinationKey: systemDestinationKey,
                              sourceQueueIdentity: 301, destinationQueueIdentity: 302)
                            else {
                              XCTFail("forward system-clock plan construction failed")
                              return
                            }
                            let systemOutcome = unsafe systemPlan.evacuate(
                              sourceQueue: &systemSourceBox.queue,
                              destinationQueue: &systemDestinationBox.queue,
                              sourceLane: &sourceLaneBox.lane,
                              destinationLane: &destinationLaneBox.lane,
                              clock: clocks, counter: 0, output: systemEntries)
                            guard case .complete(let systemBatch) = systemOutcome else {
                              XCTFail("forward system-clock evacuation failed: \(systemOutcome)")
                              return
                            }
                            XCTAssertEqual(systemBatch.moved, 1_024)

                            guard let nextThreadKey = sourceLaneBox.lane.registerDeadlineSource(
                              token: 201, domain: .monotonic)
                            else {
                              XCTFail("thread source replacement registration failed")
                              return
                            }
                            threadSourceKey = nextThreadKey
                            guard let nextSystemKey = sourceLaneBox.lane.registerDeadlineSource(
                              token: 301, domain: .monotonic)
                            else {
                              XCTFail("system source replacement registration failed")
                              return
                            }
                            systemSourceKey = nextSystemKey
                          } else {
                            guard let threadPlan = DeepThreadCPUOfflineEvacuationPlan(
                              sourceKey: threadDestinationKey, destinationKey: threadSourceKey,
                              sourceQueueIdentity: 202, destinationQueueIdentity: 201)
                            else {
                              XCTFail("backward ThreadCpu plan construction failed")
                              return
                            }
                            let threadOutcome = unsafe threadPlan.evacuate(
                              sourceQueue: &threadDestinationBox.queue,
                              destinationQueue: &threadSourceBox.queue,
                              sourceLane: &destinationLaneBox.lane,
                              destinationLane: &sourceLaneBox.lane,
                              clock: clocks, counter: 0,
                              consumedCPUTime: 100, output: cpuEntries)
                            guard case .complete(let threadBatch) = threadOutcome else {
                              XCTFail("backward ThreadCpu evacuation failed: \(threadOutcome)")
                              return
                            }
                            XCTAssertEqual(threadBatch.moved, 1_024)

                            guard let systemPlan = DeepSystemClockOfflineEvacuationPlan(
                              domain: .monotonic,
                              sourceKey: systemDestinationKey, destinationKey: systemSourceKey,
                              sourceQueueIdentity: 302, destinationQueueIdentity: 301)
                            else {
                              XCTFail("backward system-clock plan construction failed")
                              return
                            }
                            let systemOutcome = unsafe systemPlan.evacuate(
                              sourceQueue: &systemDestinationBox.queue,
                              destinationQueue: &systemSourceBox.queue,
                              sourceLane: &destinationLaneBox.lane,
                              destinationLane: &sourceLaneBox.lane,
                              clock: clocks, counter: 0, output: systemEntries)
                            guard case .complete(let systemBatch) = systemOutcome else {
                              XCTFail("backward system-clock evacuation failed: \(systemOutcome)")
                              return
                            }
                            XCTAssertEqual(systemBatch.moved, 1_024)

                            guard let nextThreadKey = destinationLaneBox.lane.registerDeadlineSource(
                              token: 202, domain: .monotonic)
                            else {
                              XCTFail("thread destination replacement registration failed")
                              return
                            }
                            threadDestinationKey = nextThreadKey
                            guard let nextSystemKey = destinationLaneBox.lane.registerDeadlineSource(
                              token: 302, domain: .monotonic)
                            else {
                              XCTFail("system destination replacement registration failed")
                              return
                            }
                            systemDestinationKey = nextSystemKey
                          }
                          forward.toggle()
                        }
                        XCTAssertEqual(
                          threadSourceBox.queue.count + threadDestinationBox.queue.count, 1_024)
                        XCTAssertEqual(
                          systemSourceBox.queue.count + systemDestinationBox.queue.count, 1_024)
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}
