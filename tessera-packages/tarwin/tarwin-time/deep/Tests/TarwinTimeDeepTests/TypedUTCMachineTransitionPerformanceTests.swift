import TarwinTime
import TarwinTimeDeep
import XCTest

/// Reference-type box around the noncopyable admission table so XCTest's
/// measuring closure captures only the box.
private final class TypedUTCAdmissionBox {
  var table: DeepMachineClockAdmission

  init?(storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>, bootCPU: Int) {
    guard let bound = unsafe DeepMachineClockAdmission(
      storage: storage, frequency: 1_000_000_000, bootCPU: bootCPU)
    else { return nil }
    table = consume bound
  }
}

/// Reference-type box around the noncopyable rendezvous for the same reason:
/// the measured operation must use one persistent machine generation object,
/// not reconstruct one in every iteration.
private final class TypedUTCRefreshBox {
  var rendezvous: DeepClockRefreshRendezvous

  init?(
    cpus: UnsafeBufferPointer<DeepClockRefreshCpuReference>,
    targetScratch: UnsafeMutableBufferPointer<Int>
  ) {
    guard let bound = DeepClockRefreshRendezvous(cpus: cpus, targetScratch: targetScratch)
    else { return nil }
    rendezvous = consume bound
  }
}

/// Reference-type box around the noncopyable UTC lane composition used by
/// the sleep-fold benchmark. The box is a lifetime owner only; the measured
/// operation still reads the real queue and lane.
private final class TypedUTCSleepCompositionBox {
  var lane: DeepTimerLane
  var queue: DeepUTCTimerQueue
  let key: DeepDeadlineKey

  init?(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>,
    queueStorage: UnsafeMutableBufferPointer<TimerSlot>,
    laneIdentities: DeepTimerLaneIdentities,
    queueIdentity: UInt64
  ) {
    guard var boundLane = unsafe DeepTimerLane(
      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
      centerStorage: centerStorage, identities: laneIdentities, wakesSystem: true),
      let key = boundLane.registerDeadlineSource(token: queueIdentity, domain: .boot),
      let boundQueue = unsafe DeepUTCTimerQueue(
        storage: queueStorage, identity: queueIdentity, wakesSystem: true)
    else { return nil }
    lane = consume boundLane
    queue = consume boundQueue
    self.key = key
  }
}

final class TypedUTCMachineTransitionPerformanceTests: XCTestCase {
  /// A typed machine UTC transition republishes one coalesced UTC projection
  /// and repairs one comparator after the machine publication. At 1,024 live
  /// UTC timers the measured transition must not scan the queue; arming is
  /// outside the measured block and every iteration performs the complete
  /// publication, admission-owned target capture and local repair.
  func testTypedUTCMachineEpochTransitionBenchmarkAtTimerScale() throws {
    var admissionSlots = Array(repeating: DeepClockAdmissionSlot(), count: 1)
    try admissionSlots.withUnsafeMutableBufferPointer { admissionStorage in
      let admissionBox = try XCTUnwrap(TypedUTCAdmissionBox(
        storage: admissionStorage, bootCPU: 0))

      let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(capacity: 1)
      states.initializeElement(at: 0, to: DeepClockRefreshCpuState())
      defer {
        states.deinitialize()
        states.deallocate()
      }
      let reference = DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress!))
      var scratch = Array(repeating: 0, count: 1)
      try [reference].withUnsafeBufferPointer { cpuBuffer in
        try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
          let refreshBox = try XCTUnwrap(TypedUTCRefreshBox(
            cpus: cpuBuffer, targetScratch: scratchBuffer))

          let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
          defer { bytes.deallocate() }
          let start = DeepClockStart(
            calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
            reference: nil, originCounter: 0)
          guard let start,
            var clock = DeepTimePageClock(
              freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
              verificationCounter: { 0 })
          else { return XCTFail("time page clock refused valid storage") }
          XCTAssertTrue(clock.update(.stepUTC(20_000), counter: 0, authorizedBy: 7))

          var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
          var bootSlots = Array(repeating: TimerSlot(), count: 8)
          var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
          var utcSlots = Array(repeating: TimerSlot(), count: 1_024)
          try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
            try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
              try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
                try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
                  guard let identities = DeepTimerLaneIdentities(
                    monotonicQueue: 111, bootQueue: 222, center: 333),
                    var lane = DeepTimerLane(
                      monotonicStorage: monotonicStorage, bootStorage: bootStorage,
                      centerStorage: centerStorage, identities: identities, wakesSystem: true),
                    var queue = DeepUTCTimerQueue(
                      storage: utcStorage, identity: 444, wakesSystem: true),
                    let key = lane.registerDeadlineSource(token: 444, domain: .boot)
                  else { return XCTFail("typed UTC machine composition refused fixed storage") }

                  let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
                  let clocks = try XCTUnwrap(snapshot)
                  for index in 0..<1_024 {
                    XCTAssertNotNil(
                      queue.arm(
                        deadlineUTC: 30_000 + UInt64(index) * 17,
                        clock: clocks, counter: 0, tolerance: .strict,
                        cookie: UInt64(index + 1)))
                  }
                  XCTAssertTrue(queue.publish(into: &lane, key: key, clock: clocks, counter: 0))

                  var hardware = TypedUTCMachineBenchmarkHardware()
                  var phase = UInt64(0)
                  withUnsafeMutablePointer(to: &clock) { clockPointer in
                    withUnsafeMutablePointer(to: &lane) { lanePointer in
                      withUnsafeMutablePointer(to: &queue) { queuePointer in
                        withUnsafeMutablePointer(to: &hardware) { hardwarePointer in
                          measure {
                            for _ in 0..<16 {
                              phase &+= 1
                              let result = queuePointer.pointee.stepUTCAndRefreshMachineEpoch(
                                to: 20_000 + (phase & 1),
                                clock: &clockPointer.pointee,
                                into: &lanePointer.pointee, key: key,
                                hardware: &hardwarePointer.pointee,
                                authorizedBy: 7,
                                admission: admissionBox.table,
                                rendezvous: refreshBox.rendezvous,
                                initiatingCpu: 0,
                                kick: { _, _ in true })
                              guard case .complete = result else {
                                XCTFail("boot-only typed machine transition did not complete")
                                return
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                  XCTAssertNotNil(hardware.programmed)
                }
              }
            }
          }
        }
      }
    }
  }

  /// A typed UTC sleep fold reads the wake heap root and the wake count,
  /// never timer storage. At 1,023 ordinary UTC timers beside one wake
  /// source, the measured operation still selects exactly the marked
  /// timer's UTC-to-Boot window; arming is outside the measured block.
  func testTypedUTCSleepFoldBenchmarkAtTimerScale() throws {
    var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
    var bootSlots = Array(repeating: TimerSlot(), count: 8)
    var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
    var utcSlots = Array(repeating: TimerSlot(), count: 1_024)
    try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
      try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
        try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
          try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
            guard let identities = DeepTimerLaneIdentities(
              monotonicQueue: 111, bootQueue: 222, center: 333)
            else { return XCTFail("lane identities refused valid values") }
            let box = try XCTUnwrap(TypedUTCSleepCompositionBox(
              monotonicStorage: monotonicStorage, bootStorage: bootStorage,
              centerStorage: centerStorage, queueStorage: utcStorage,
              laneIdentities: identities, queueIdentity: 444))
            let clock = try XCTUnwrap(SystemClocks(
              frequency: 1_000_000_000, counter: 0, utc: 10_000))

            for index in 0..<1_023 {
              XCTAssertNotNil(
                box.queue.arm(
                  deadlineUTC: 40_000 + UInt64(index) * 17,
                  clock: clock, counter: 0, tolerance: .strict,
                  cookie: UInt64(index + 1), wakeSource: false))
            }
            XCTAssertNotNil(
              box.queue.arm(
                deadlineUTC: 20_000, clock: clock, counter: 0,
                tolerance: .strict, cookie: 2_000, wakeSource: true))
            XCTAssertEqual(
              box.queue.nextWakeForSystemSleep(
                registeredIn: box.lane, key: box.key, clock: clock, counter: 0),
              .atBoot(10_000))

            measure {
              for _ in 0..<16 {
                var folded = SystemSleepTimers()
                if !box.queue.includeSleepTimers(
                  in: &folded, registeredIn: box.lane, key: box.key,
                  clock: clock, counter: 0)
                {
                  XCTFail("typed UTC sleep fold rejected its exact owner")
                  return
                }
                if folded.wake != .atBoot(10_000) {
                  XCTFail("typed UTC sleep fold lost the exact wake root")
                  return
                }
              }
            }
          }
        }
      }
    }
  }
}

private struct TypedUTCMachineBenchmarkHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    programmed = nil
  }
}
