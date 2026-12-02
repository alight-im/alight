import TarwinPower
import TarwinTime
import XCTest

// §34.1 power-suite mechanism stress: deterministic randomized suspend/resume
// cycles with fault injection at every refusal point. The physical 10,000-cycle
// lab run remains target evidence; this host stress pins the state-machine
// invariants that run must never violate: exact reverse-order restoration with
// no double or missed resume, wake-path classification under races, monotone
// cycle tokens per controller, recovery convergence and topological dependency
// order.

private struct StressRandom {
  private var state: UInt64
  init(seed: UInt64) { state = seed | 1 }
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  mutating func below(_ bound: Int) -> Int {
    precondition(bound > 0)
    return Int(next() % UInt64(bound))
  }
  mutating func chance(_ denominator: Int) -> Bool { below(denominator) == 0 }
}

private final class StressGate: @unchecked Sendable {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  init() { gate.initialize(to: WakeGate()) }
  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
}

private func withStressSleep<Result>(
  nodes: Int, dependencies: [PowerEdge], gate: UnsafeMutablePointer<WakeGate>,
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
            gate: gate),
            var alarmRegistry = WakeAlarms(slots: alarmBuffer)
          else { fatalError("stress power plane must validate") }
          return try body(&controller, &alarmRegistry)
        }
      }
    }
  }
}

private func withStressLocks<Result>(
  _ capacity: Int, _ body: (inout WakeLocks) throws -> Result
) rethrows -> Result {
  var slots = [WakeLockSlot](repeating: WakeLockSlot(), count: capacity)
  var bucketCount = 1
  while bucketCount < max(capacity, 1) { bucketCount <<= 1 }
  var buckets = [Int](repeating: -1, count: bucketCount)
  return try slots.withUnsafeMutableBufferPointer { slotBuffer in
    try buckets.withUnsafeMutableBufferPointer { bucketBuffer in
      guard var locks = WakeLocks(slots: slotBuffer, deviceBuckets: bucketBuffer)
      else { fatalError("stress lock table must validate") }
      return try body(&locks)
    }
  }
}

final class SuspendStressTests: XCTestCase {
  func testRandomizedFaultInjectionNeverViolatesSuspendInvariants() {
    var random = StressRandom(seed: 0x5eed_cafe_2026)
    var cycles = 0
    var wakeCycles = 0
    var recoveringCycles = 0
    var refusalCycles = 0

    for _ in 0..<1_000 {
      let nodes = 1 + random.below(5)
      // Acyclic by construction: the dependent always has a lower index than
      // its provider. Edges are random so the topological order varies.
      var edges: [PowerEdge] = []
      if nodes > 1 {
        for dependent in 0..<(nodes - 1) {
          for provider in (dependent + 1)..<nodes where random.chance(3) {
            edges.append(.init(dependent: dependent, provider: provider))
          }
        }
      }

      let p = StressGate()
      withStressLocks(0) { locks in
        withStressSleep(nodes: nodes, dependencies: edges, gate: p.gate) { controller, alarms in
          // Each controller runs several cycles so token monotonicity and
          // gate retirement are exercised across reused pinned state.
          var lastToken: UInt64 = 0
          for _ in 0..<(1 + random.below(3)) {
            let refuseSleepAt = random.chance(4) ? random.below(nodes) : -1
            let failArm = random.chance(6)
            // 0 none, 1 before arm, 2 in arm, 3 in a device sleep, 4 in park.
            let wakeStage = random.below(5)
            let wakeDevice = random.below(nodes)
            let cause: WakeCause = [.interrupt, .timer, .networkPattern][random.below(3)]
            var resumeFailures: [Int: Int] = [:]
            if random.chance(3) { resumeFailures[random.below(nodes)] = 1 + random.below(2) }
            var disarmFailuresLeft = random.chance(3) ? 1 + random.below(2) : 0

            guard case .admitted(let token) = controller.admit(
              .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
              timerSleepAdmission: .admissible, now: 0,
              expired: { _ in XCTFail("no lock may expire in an empty table") })
            else {
              XCTFail("empty machine must admit suspend after recovery")
              return
            }
            XCTAssertGreaterThan(
              token, lastToken, "cycle tokens must be strictly increasing per controller")
            lastToken = token
            cycles += 1

            var wakeSignaled = false
            var slept: [Int] = []
            var resumed: [Int] = []
            var disarms = 0
            var parkEntered = false
            func signal(_ token: UInt64) {
              if p.gate.pointee.signal(token, cause: cause, kick: {}) { wakeSignaled = true }
            }
            let resumeOnce: (Int) -> Bool = { node in
              if let failures = resumeFailures[node], failures > 0 {
                resumeFailures[node] = failures - 1
                return false
              }
              resumed.append(node)
              return true
            }
            let disarm: (UInt64) -> Bool = { drainedToken in
              XCTAssertEqual(drainedToken, token)
              disarms += 1
              if disarmFailuresLeft > 0 {
                disarmFailuresLeft -= 1
                return false
              }
              return true
            }

            if wakeStage == 1 { signal(token) }

            let result = controller.suspend(
              token,
              arm: { _, armedToken in
                XCTAssertEqual(armedToken, token)
                if wakeStage == 2 { signal(token) }
                return !failArm
              },
              sleep: { node in
                if wakeStage == 3, node == wakeDevice { signal(token) }
                if node == refuseSleepAt { return false }
                slept.append(node)
                return true
              },
              park: { _, parkToken, _ in
                XCTAssertEqual(parkToken, token)
                parkEntered = true
                if wakeStage == 4 { signal(token) }
              },
              resume: resumeOnce,
              disarmAndDrain: disarm)

            var final = result
            var recoveryRounds = 0
            var sawRecovering = false
            while case .recovering = final {
              sawRecovering = true
              recoveryRounds += 1
              XCTAssertLessThan(recoveryRounds, 64, "recovery must converge in bounded retries")
              final = controller.recover(resume: resumeOnce, disarmAndDrain: disarm)
            }
            if sawRecovering { recoveringCycles += 1 }

            guard case .finished(let exit) = final else {
              XCTFail("a cycle must end in finished, not busy")
              return
            }

            // Invariant: every device successfully suspended is resumed exactly
            // once, in exact reverse order of suspension, and nothing else.
            XCTAssertEqual(
              resumed.count, slept.count,
              "every suspended device must be resumed exactly once before finish")
            XCTAssertEqual(resumed, slept.reversed(), "resume order is exact reverse of sleep")

            // Invariant: suspension respects the power plane's dependency order.
            let sleepPosition = Dictionary(uniqueKeysWithValues: slept.enumerated().map { ($1, $0) })
            for edge in edges {
              if let dependentAt = sleepPosition[edge.dependent],
                let providerAt = sleepPosition[edge.provider]
              {
                XCTAssertLessThan(
                  dependentAt, providerAt,
                  "dependent \(edge.dependent) must suspend before provider \(edge.provider)")
              }
            }

            // Invariant: a validated wake cause always takes the wake path.
            if wakeSignaled {
              wakeCycles += 1
              XCTAssertEqual(
                exit, .wake(cause),
                "signaled wake must classify as wake regardless of racing failures")
            } else if failArm {
              XCTAssertEqual(exit, .armingFailed)
              XCTAssertTrue(slept.isEmpty, "no device may suspend when arming fails")
              XCTAssertFalse(parkEntered)
              refusalCycles += 1
            } else if refuseSleepAt >= 0 {
              XCTAssertEqual(exit, .deviceRefused)
              XCTAssertFalse(slept.contains(refuseSleepAt))
              XCTAssertFalse(parkEntered)
              refusalCycles += 1
            } else {
              XCTAssertEqual(exit, .platformReturned)
              XCTAssertEqual(slept.count, nodes, "a clean cycle suspends every device")
              XCTAssertTrue(parkEntered)
            }

            // Invariant: disarm/drain ran at least once for every cycle and the
            // machine fully drained before the token retired.
            XCTAssertGreaterThan(disarms, 0)
          }
        }
      }
    }

    // The stress mix must actually exercise every injected path, not only
    // clean cycles; a seed that stops covering one is itself a failure.
    XCTAssertGreaterThan(cycles, 1_500)
    XCTAssertGreaterThan(wakeCycles, 200)
    XCTAssertGreaterThan(refusalCycles, 200)
    XCTAssertGreaterThan(recoveringCycles, 100)
  }
}
