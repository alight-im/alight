import Dispatch
import TarwinPower
import TarwinTime
import XCTest

private final class PinnedGate: @unchecked Sendable {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  init() { gate.initialize(to: WakeGate()) }
  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
}

/// Keep the dependency, scratch and validated-order storage pinned for the
/// whole controller use, exactly as the kernel composition must. The arrays
/// are test backing; the implementation under test performs no allocation.
private func withSystemSleep<Result>(
  nodes: Int, dependencies: [PowerEdge], gate: UnsafeMutablePointer<WakeGate>,
  connectedStandbySupported: Bool = false,
  _ body: (inout SystemSleep, inout WakeAlarms) throws -> Result
) rethrows -> Result {
  let edgeCopy = dependencies
  var scratch = [Int](
    repeating: 0, count: suspendScratchCount(nodes: nodes, edges: dependencies.count)!)
  var order = [Int](repeating: 0, count: nodes)
  var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 2)
  return try edgeCopy.withUnsafeBufferPointer { edgeBuffer in
    try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
      try order.withUnsafeMutableBufferPointer { orderBuffer in
        try alarmSlots.withUnsafeMutableBufferPointer { alarmBuffer in
          guard var controller = SystemSleep(
            nodes: nodes, dependencies: edgeBuffer, scratch: scratchBuffer, order: orderBuffer,
            gate: gate, connectedStandbySupported: connectedStandbySupported),
            var alarmRegistry = WakeAlarms(slots: alarmBuffer)
          else { fatalError("test power plane must validate") }
          return try body(&controller, &alarmRegistry)
        }
      }
    }
  }
}

final class SystemSleepTests: XCTestCase {
  func testDependencyOrderAndKickBetweenLastCheckAndPark() {
    let p = PinnedGate()
    withWakeLocks(2) { locks in
      withSystemSleep(
        nodes: 3,
        dependencies: [
          .init(dependent: 0, provider: 1),
          .init(dependent: 1, provider: 2),
        ], gate: p.gate, connectedStandbySupported: true
      ) { c, alarms in
        let maintenance = alarms.schedulePeriodic(
          process: 1, port: 2, key: 3, deadline: 100, tolerance: 0, period: 100)
        XCTAssertNotEqual(maintenance, 0)
        guard case .admitted(let token) = c.admit(
          .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 0,
          expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        let sticky = DispatchSemaphore(value: 0)
        let drained = DispatchGroup()
        var trace: [String] = []
        let result = c.suspend(
          token,
          arm: { mode, t in
            trace.append("arm")
            return mode == .connectedStandby && t == token
          },
          sleep: {
            trace.append("down" + String($0))
            return true
          },
          park: { _, t, wakePlan in
            XCTAssertEqual(wakePlan, .atBoot(100))
            XCTAssertTrue(p.gate.pointee.armed(t))
            drained.enter()
            DispatchQueue.global().async {
              XCTAssertTrue(p.gate.pointee.signal(t, cause: .timer) { sticky.signal() })
              XCTAssertFalse(p.gate.pointee.signal(t, cause: .interrupt) { XCTFail() })
              drained.leave()
            }
            // The source has finished even before the idle primitive waits.
            XCTAssertEqual(drained.wait(timeout: .now() + 2), .success)
            XCTAssertEqual(sticky.wait(timeout: .now() + 2), .success)
            trace.append("wake")
          },
          resume: {
            trace.append("up" + String($0))
            return true
          },
          disarmAndDrain: { _ in
            trace.append("off")
            return true
          })
        XCTAssertEqual(result, .finished(.wake(.timer)))
        XCTAssertEqual(
          trace, ["arm", "down0", "down1", "down2", "wake", "up2", "up1", "up0", "off"])
        XCTAssertFalse(p.gate.pointee.signal(token, cause: .timer) { XCTFail() })
      }
    }
  }

  func testRollbackCannotSkipAProviderOrStartAgainBeforeDrain() {
    let p = PinnedGate()
    withWakeLocks(1) { locks in
      withSystemSleep(
        nodes: 3,
        dependencies: [.init(dependent: 0, provider: 1), .init(dependent: 1, provider: 2)],
        gate: p.gate
      ) { c, alarms in
        let lock = locks.acquire(77, .system, true, kind: .cpu, deadline: 1_000)
        XCTAssertEqual(
          c.admit(.suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0, expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertTrue(locks.release(lock))
        guard case .admitted(let token) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0, expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        var attempts: [Int] = []
        XCTAssertEqual(
          c.suspend(
            token, arm: { _, _ in true },
            sleep: { id in
              if id == 1 { p.gate.pointee.signal(token, cause: .networkPattern) {} }
              return true
            }, park: { _, _, _ in XCTFail() },
            resume: {
              attempts.append($0)
              return false
            },
            disarmAndDrain: { _ in
              XCTFail()
              return true
            }), .recovering)
        XCTAssertEqual(attempts, [1])
        XCTAssertEqual(
          c.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
            expired: { _ in XCTFail() }),
          .busy)
        XCTAssertEqual(
          c.recover(
            resume: {
              attempts.append($0)
              return true
            }, disarmAndDrain: { _ in false }), .recovering)
        XCTAssertEqual(attempts, [1, 1, 0])
        XCTAssertEqual(
          c.recover(
            resume: { _ in
              XCTFail()
              return false
            }, disarmAndDrain: { $0 == token }), .finished(.wake(.networkPattern)))
        guard case .admitted(let newer) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0, expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        XCTAssertFalse(p.gate.pointee.signal(token, cause: .timer) { XCTFail() })
        XCTAssertTrue(p.gate.pointee.signal(newer, cause: .policyChange) {})
        XCTAssertEqual(
          c.suspend(
            newer, arm: { _, _ in true },
            sleep: { _ in
              XCTFail()
              return false
            },
            park: { _, _, _ in XCTFail() },
            resume: { _ in
              XCTFail()
              return false
            }, disarmAndDrain: { _ in true }), .finished(.wake(.policyChange)))
      }
    }
  }

  func testWakeRacingArmingFailureIsStillReportedAsWake() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        guard case .admitted(let token) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0, expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        var drained = false
        XCTAssertEqual(
          c.suspend(
            token,
            arm: { _, _ in
              XCTAssertTrue(p.gate.pointee.signal(token, cause: .interrupt) {})
              return false
            },
            sleep: { _ in
              XCTFail()
              return false
            },
            park: { _, _, _ in XCTFail() },
            resume: { _ in
              XCTFail()
              return false
            },
            disarmAndDrain: {
              XCTAssertEqual($0, token)
              drained = true
              return true
            }),
          .finished(.wake(.interrupt)))
        XCTAssertTrue(drained)
      }
    }
  }

  func testOverdueWakeAlarmBlocksAdmissionUntilDrained() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        let due = alarms.schedule(process: 9, port: 8, key: 7, deadline: 10, tolerance: 4)
        XCTAssertNotEqual(due, 0)
        guard case .admitted(let slackToken) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 12,
          expired: { _ in XCTFail() })
        else {
          XCTFail("a wake alarm still inside its tolerance window blocks suspend admission")
          return
        }
        XCTAssertEqual(
          c.suspend(
            slackToken,
            arm: { _, _ in false },
            sleep: { _ in false },
            park: { _, _, _ in XCTFail() },
            resume: { _ in false },
            disarmAndDrain: { _ in true }),
          .finished(.armingFailed))
        XCTAssertEqual(
          c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 14,
            expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertEqual(alarms.takeDue(now: 14)?.id, due)
        guard case .admitted = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 14,
          expired: { _ in XCTFail() })
        else {
          XCTFail("a drained wake alarm still blocks suspend admission")
          return
        }
      }
    }

    let mobileGate = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(
        nodes: 0, dependencies: [], gate: mobileGate.gate, connectedStandbySupported: true
      ) { c, alarms in
        let due = alarms.schedule(process: 9, port: 8, key: 7, deadline: 10, tolerance: 0)
        let maintenance = alarms.schedulePeriodic(
          process: 1, port: 2, key: 3, deadline: 20, tolerance: 0, period: 10)
        XCTAssertNotEqual(due, 0)
        XCTAssertNotEqual(maintenance, 0)
        XCTAssertEqual(
          c.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible,
            maintenanceWake: maintenance, now: 10, expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertEqual(alarms.takeDue(now: 10)?.id, due)
        guard case .admitted = c.admit(
          .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible,
          maintenanceWake: maintenance, now: 10, expired: { _ in XCTFail() })
        else {
          XCTFail("a drained non-maintenance wake alarm still blocks connected standby")
          return
        }
      }
    }
  }

  func testSleepWakePlanUsesNearestOrdinaryTimerOrPowerAlarm() {
    let p = PinnedGate()
    withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { _, alarms in
      XCTAssertNotEqual(
        alarms.schedule(process: 9, port: 8, key: 7, deadline: 20, tolerance: 5), 0)
      XCTAssertEqual(alarms.sleepWakePlan(including: .none), .atBoot(25))
      XCTAssertEqual(alarms.sleepWakePlan(including: .atBoot(24)), .atBoot(24))
      XCTAssertEqual(alarms.sleepWakePlan(including: .atBoot(30)), .atBoot(25))
      XCTAssertEqual(alarms.sleepWakePlan(including: .unavailable), .unavailable)
    }
  }

  func testOrdinaryWakeTimerPlanBlocksDueOrUnavailableSuspendAdmission() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        XCTAssertEqual(
          c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .unavailable, timerSleepAdmission: .admissible,
            now: 10, expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertEqual(
          c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .atBoot(10), timerSleepAdmission: .admissible,
            now: 10, expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertEqual(
          c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .atBoot(9), timerSleepAdmission: .admissible,
            now: 10, expired: { _ in XCTFail() }),
          .blocked)
        guard case .admitted(let token) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .atBoot(11), timerSleepAdmission: .admissible,
          now: 10, expired: { _ in XCTFail() })
        else {
          XCTFail("a future ordinary wake timer blocked suspend admission")
          return
        }
        var programmed: TimerWakePlan?
        XCTAssertEqual(
          c.suspend(
            token,
            arm: { _, _ in true },
            sleep: { _ in false },
            park: { _, _, wakePlan in programmed = wakePlan },
            resume: { _ in true },
            disarmAndDrain: { _ in true }),
          .finished(.platformReturned))
        XCTAssertEqual(programmed, .atBoot(11))
      }
    }
  }

  func testMonotonicWakeTimerSleepRefusalBlocksAdmission() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        XCTAssertEqual(
          c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
            timerSleepAdmission: .refuseMonotonicWakeSource,
            now: 10, expired: { _ in XCTFail() }),
          .blocked)
      }
    }
  }

  func testConnectedStandbyIsOnlyAdmittedOnSupportingMobileHardware() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        XCTAssertEqual(
          c.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
            expired: { _ in XCTFail() }),
          .unsupported)
      }
      let mobileGate = PinnedGate()
      withSystemSleep(
        nodes: 0, dependencies: [], gate: mobileGate.gate, connectedStandbySupported: true
      ) { mobile, alarms in
        XCTAssertEqual(
          mobile.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
            expired: { _ in XCTFail() }),
          .unsupported)
        let oneShot = alarms.schedule(process: 1, port: 2, key: 3, deadline: 10, tolerance: 0)
        XCTAssertNotEqual(oneShot, 0)
        XCTAssertEqual(
          mobile.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: oneShot, now: 0,
            expired: { _ in XCTFail() }),
          .unsupported)
        XCTAssertTrue(alarms.cancel(oneShot))
        var maintenance = alarms.schedulePeriodic(
          process: 1, port: 2, key: 4, deadline: 10, tolerance: 0, period: 10)
        XCTAssertNotEqual(maintenance, 0)
        XCTAssertEqual(
          mobile.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 10,
            expired: { _ in XCTFail() }),
          .blocked)
        XCTAssertTrue(alarms.cancel(maintenance))
        XCTAssertEqual(
          mobile.admit(
            .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 10,
            expired: { _ in XCTFail() }),
          .unsupported)
        maintenance = alarms.schedulePeriodic(
          process: 1, port: 2, key: 4, deadline: 20, tolerance: 0, period: 10)
        XCTAssertNotEqual(maintenance, 0)
        guard case .admitted(let token) = mobile.admit(
          .connectedStandby, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, maintenanceWake: maintenance, now: 10,
          expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        XCTAssertEqual(
          mobile.suspend(
            token,
            arm: { _, _ in false },
            sleep: { _ in false },
            park: { _, _, _ in XCTFail() },
            resume: { _ in false },
            disarmAndDrain: { _ in true }),
          .finished(.armingFailed))
      }
    }
  }

  func testExpiredSystemLockDoesNotBlockAdmission() {
    let p = PinnedGate()
    withWakeLocks(1) { locks in
      withSystemSleep(nodes: 0, dependencies: [], gate: p.gate) { c, alarms in
        let lock = locks.acquire(88, .system, true, kind: .cpu, deadline: 5)
        XCTAssertNotEqual(lock, 0)
        var expired: [WakeHolder] = []
        guard
          case .admitted(let token) = c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 5, expired: { expired.append($0) })
        else {
          XCTFail()
          return
        }
        XCTAssertEqual(
          expired,
          [WakeHolder(process: 88, id: lock, scope: .system, kind: .cpu, deadline: 5)])
        XCTAssertEqual(locks.state(id: lock), .expired)
        XCTAssertEqual(locks.count, 1)
        XCTAssertTrue(locks.release(lock))
        XCTAssertEqual(locks.count, 0)
        XCTAssertEqual(
          c.suspend(
            token,
            arm: { _, _ in false },
            sleep: { _ in false },
            park: { _, _, _ in XCTFail() },
            resume: { _ in false },
            disarmAndDrain: { _ in true }),
          .finished(.armingFailed))
      }
    }
  }

  func testOversizedPinnedOrderBackingDoesNotSuspendSpareWords() {
    let p = PinnedGate()
    let dependencies = [PowerEdge]()
    var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: 1, edges: 0)!)
    var order = [0, 99, 100]
    var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 1)
    dependencies.withUnsafeBufferPointer { dependencyBuffer in
      scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        order.withUnsafeMutableBufferPointer { orderBuffer in
          alarmSlots.withUnsafeMutableBufferPointer { alarmBuffer in
            guard var controller = SystemSleep(
              nodes: 1, dependencies: dependencyBuffer, scratch: scratchBuffer,
              order: orderBuffer, gate: UnsafePointer(p.gate)),
              let alarms = WakeAlarms(slots: alarmBuffer)
            else {
              XCTFail()
              return
            }
            withWakeLocks(0) { locks in
              guard case .admitted(let token) = controller.admit(
                .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
                expired: { _ in XCTFail() })
              else {
                XCTFail()
                return
              }
              var slept: [Int] = []
              var resumed: [Int] = []
              XCTAssertEqual(
                controller.suspend(
                  token,
                  arm: { _, _ in true },
                  sleep: {
                    slept.append($0)
                    return true
                  },
                  park: { _, _, _ in },
                  resume: {
                    resumed.append($0)
                    return true
                  },
                  disarmAndDrain: { _ in true }),
                .finished(.platformReturned))
              XCTAssertEqual(slept, [0])
              XCTAssertEqual(resumed, [0])
            }
          }
        }
      }
    }
  }

  func testPlatformSuspendSequencesSecondaryMemoryAndBootCPU() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(
        nodes: 2, dependencies: [.init(dependent: 0, provider: 1)], gate: p.gate
      ) { c, alarms in
        guard case .admitted(let token) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
          expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        var trace: [String] = []
        let result = c.suspendWithPlatform(
          token,
          arm: { _, _ in
            trace.append("arm")
            return true
          },
          sleep: {
            trace.append("down\($0)")
            return true
          },
          resume: {
            trace.append("up\($0)")
            return true
          },
          disarmAndDrain: { _ in
            trace.append("drain")
            return true
          },
          parkSecondaryCPUs: { mode, armedToken in
            XCTAssertEqual(mode, .suspendToIdle)
            XCTAssertEqual(armedToken, token)
            trace.append("secondary-down")
            return true
          },
          prepareMemorySelfRefresh: {
            trace.append("memory-prepare")
            return true
          },
          parkBootCPU: { _, armedToken, wakePlan in
            trace.append("boot-idle")
            XCTAssertEqual(wakePlan, .none)
            XCTAssertTrue(p.gate.pointee.signal(armedToken, cause: .timer) {})
          },
          finishMemorySelfRefresh: { trace.append("memory-finish") },
          resumeSecondaryCPUs: { trace.append("secondary-up") })
        XCTAssertEqual(result, .finished(.wake(.timer)))
        XCTAssertEqual(
          trace,
          [
            "arm", "down0", "down1", "secondary-down", "memory-prepare", "boot-idle",
            "memory-finish", "secondary-up", "up1", "up0", "drain",
          ])
      }
    }
  }

  func testPlatformSuspendRefusalsDoNotParkOrSkipRecovery() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(
        nodes: 2, dependencies: [.init(dependent: 0, provider: 1)], gate: p.gate
      ) { c, alarms in
        func admitCycle() -> UInt64? {
          guard case .admitted(let token) = c.admit(
            .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
            expired: { _ in XCTFail() })
          else { return nil }
          return token
        }

        // Secondary-park refusal is before any platform effect: memory is not
        // entered, the boot CPU is not idled and devices resume in reverse order.
        guard let secondaryToken = admitCycle() else {
          XCTFail()
          return
        }
        var trace: [String] = []
        var result = c.suspendWithPlatform(
          secondaryToken,
          arm: { _, _ in true },
          sleep: {
            trace.append("down\($0)")
            return true
          },
          resume: {
            trace.append("up\($0)")
            return true
          },
          disarmAndDrain: { _ in true },
          parkSecondaryCPUs: { _, _ in
            trace.append("secondary-refused")
            return false
          },
          prepareMemorySelfRefresh: {
            trace.append("memory-prepare")
            return true
          },
          parkBootCPU: { _, _, _ in trace.append("boot-idle") },
          finishMemorySelfRefresh: { trace.append("memory-finish") },
          resumeSecondaryCPUs: { trace.append("secondary-up") })
        XCTAssertEqual(result, .finished(.platformRefused))
        XCTAssertEqual(trace, ["down0", "down1", "secondary-refused", "up1", "up0"])

        // Memory-preparation refusal happens after secondaries are parked, so they
        // are restored before device rollback; the boot CPU still never idles.
        guard let memoryToken = admitCycle() else {
          XCTFail()
          return
        }
        trace.removeAll()
        result = c.suspendWithPlatform(
          memoryToken,
          arm: { _, _ in true },
          sleep: {
            trace.append("down\($0)")
            return true
          },
          resume: {
            trace.append("up\($0)")
            return true
          },
          disarmAndDrain: { _ in true },
          parkSecondaryCPUs: { _, _ in
            trace.append("secondary-down")
            return true
          },
          prepareMemorySelfRefresh: {
            trace.append("memory-prepare-refused")
            return false
          },
          parkBootCPU: { _, _, _ in trace.append("boot-idle") },
          finishMemorySelfRefresh: { trace.append("memory-finish") },
          resumeSecondaryCPUs: { trace.append("secondary-up") })
        XCTAssertEqual(result, .finished(.platformRefused))
        XCTAssertEqual(
          trace,
          ["down0", "down1", "secondary-down", "memory-prepare-refused", "secondary-up", "up1", "up0"])
      }
    }
  }

  func testWakeRacingSecondaryParkTakesWakePathBeforeMemory() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(
        nodes: 1, dependencies: [], gate: p.gate
      ) { c, alarms in
        guard case .admitted(let token) = c.admit(
          .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0,
          expired: { _ in XCTFail() })
        else {
          XCTFail()
          return
        }
        var trace: [String] = []
        let result = c.suspendWithPlatform(
          token,
          arm: { _, _ in true },
          sleep: {
            trace.append("down\($0)")
            return true
          },
          resume: {
            trace.append("up\($0)")
            return true
          },
          disarmAndDrain: { _ in true },
          parkSecondaryCPUs: { _, armedToken in
            trace.append("secondary-refused")
            XCTAssertTrue(p.gate.pointee.signal(armedToken, cause: .interrupt) {})
            return false
          },
          prepareMemorySelfRefresh: {
            trace.append("memory-prepare")
            return true
          },
          parkBootCPU: { _, _, _ in trace.append("boot-idle") },
          finishMemorySelfRefresh: { trace.append("memory-finish") },
          resumeSecondaryCPUs: { trace.append("secondary-up") })
        XCTAssertEqual(result, .finished(.wake(.interrupt)))
        XCTAssertEqual(trace, ["down0", "secondary-refused", "up0"])
      }
    }
  }

  func testFiniteHostSuspendCyclesAndPartialArmingFailures() {
    let p = PinnedGate()
    withWakeLocks(0) { locks in
      withSystemSleep(nodes: 1, dependencies: [], gate: p.gate) { c, alarms in
        var last: UInt64 = 0
        var parks = 0
        var drains = 0
        var restored = 0
        for i in 0..<10_000 {
          guard
            case .admitted(let t) = c.admit(
              .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none, timerSleepAdmission: .admissible, now: 0, expired: { _ in XCTFail() }),
              t > last
          else {
            XCTFail()
            return
          }
          last = t
          let result = c.suspend(
            t, arm: { _, _ in i % 4 != 0 }, sleep: { _ in i % 4 != 1 },
            park: { _, _, _ in
              parks += 1
              if i % 4 == 2 { p.gate.pointee.signal(t, cause: .interrupt) {} }
            },
            resume: { _ in
              restored += 1
              return true
            },
            disarmAndDrain: { _ in
              drains += 1
              return true
            })
          let outcomes: [SleepExit] = [
            .armingFailed, .deviceRefused, .wake(.interrupt), .platformReturned,
          ]
          XCTAssertEqual(result, .finished(outcomes[i % 4]))
        }
        XCTAssertEqual(parks, 5000)
        XCTAssertEqual(restored, parks)
        XCTAssertEqual(drains, 10000)
      }
    }
  }
}
