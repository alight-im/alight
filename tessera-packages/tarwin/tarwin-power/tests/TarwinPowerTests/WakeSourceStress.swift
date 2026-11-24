import TarwinPower
import TarwinTime
import XCTest

// §34.1 power-suite mechanism stress for the wake-source arming lifecycle:
// randomized registrations, mid-suspend process teardowns, platform arm/disarm
// refusals and wake injection across repeated cycles on one pinned registry.
// The invariants the physical endurance run depends on are pinned here: no
// cycle may finish with platform wake hardware still armed, deferred teardown
// must complete exactly at disarm, rollback after an arming refusal is exact,
// and recycled slots never validate a stale registration.

private struct WakeStressRandom {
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

private final class WakeStressGate: @unchecked Sendable {
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  init() { gate.initialize(to: WakeGate()) }
  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
  }
}

final class WakeSourceStressTests: XCTestCase {
  func testRandomizedSuspendCyclesNeverLeaveHardwareArmedOrRegistrationsStuck() {
    var random = WakeStressRandom(seed: 0xaced_5eed_77)
    var cycles = 0
    var wakeCycles = 0
    var armingRefusalCycles = 0
    var dropCycles = 0

    for _ in 0..<400 {
      let p = WakeStressGate()
      var slots = [WakeSourceSlot](repeating: WakeSourceSlot(), count: 8)
      var buckets = [Int](repeating: -1, count: 8)
      let deviceBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 8)
      deviceBuckets.initialize(repeating: -1)
      defer { deviceBuckets.deallocate() }
      var lockSlots = [WakeLockSlot](repeating: WakeLockSlot(), count: 1)
      var lockBuckets = [Int](repeating: -1, count: 1)

      slots.withUnsafeMutableBufferPointer { slotBuffer in
        buckets.withUnsafeMutableBufferPointer { bucketBuffer in
          lockSlots.withUnsafeMutableBufferPointer { lockSlotBuffer in
            lockBuckets.withUnsafeMutableBufferPointer { lockBucketBuffer in
              guard var registry = WakeSourceRegistry(
                slots: slotBuffer, ownerBuckets: bucketBuffer, deviceBuckets: deviceBuckets),
                var locks = WakeLocks(slots: lockSlotBuffer, deviceBuckets: lockBucketBuffer)
              else { fatalError("stress registry must validate") }

              // A random initial population across three owners.
              var live: [UInt64: UInt64] = [:] // id -> owner
              for owner in UInt64(1)...UInt64(3) {
                for _ in 0..<(1 + random.below(2)) {
                  let id = registry.register(
                    owner: owner, device: owner * 10, kind: .interrupt, pattern: nil)
                  if id != 0 { live[id] = owner }
                }
              }

              var scratch = [Int](repeating: 0, count: suspendScratchCount(nodes: 1, edges: 0)!)
              var order = [Int](repeating: 0, count: 1)
              var alarmSlots = [WakeAlarmSlot](repeating: WakeAlarmSlot(), count: 1)
              let edges: [PowerEdge] = []

              edges.withUnsafeBufferPointer { edgeBuffer in
                scratch.withUnsafeMutableBufferPointer { scratchBuffer in
                  order.withUnsafeMutableBufferPointer { orderBuffer in
                    alarmSlots.withUnsafeMutableBufferPointer { alarmBuffer in
                      guard var controller = SystemSleep(
                        nodes: 1, dependencies: edgeBuffer, scratch: scratchBuffer,
                        order: orderBuffer, gate: p.gate),
                        var alarms = WakeAlarms(slots: alarmBuffer)
                      else { fatalError("stress plane must validate") }

                      var wakeScratch = [UInt64](repeating: 0, count: 8)
                      wakeScratch.withUnsafeMutableBufferPointer { scratchIDs in
                        for _ in 0..<(1 + random.below(3)) {
                          // Randomly disable one live registration and randomly
                          // register a replacement, exercising slot recycling.
                          let sortedIDs = live.keys.sorted()
                          if random.chance(2), !sortedIDs.isEmpty {
                            let victim = sortedIDs[random.below(sortedIDs.count)]
                            if let owner = live[victim] {
                              _ = registry.setEnabled(owner: owner, id: victim, enabled: false)
                            }
                          }
                          if random.chance(3) {
                            let owner = UInt64(1 + random.below(3))
                            let id = registry.register(
                              owner: owner, device: owner * 10, kind: .interrupt, pattern: nil)
                            if id != 0 { live[id] = owner }
                          }

                          guard
                            case .admitted(let token) = controller.admit(
                              .suspendToIdle, locks: &locks, alarms: alarms, timerWake: .none,
                              timerSleepAdmission: .admissible, now: 0,
                              expired: { _ in XCTFail("empty lock table cannot expire") })
                          else {
                            XCTFail("empty machine must admit")
                            return
                          }
                          cycles += 1

                          // Exactly the enabled live registrations may arm.
                          var expectedArmed = Set<UInt64>()
                          registry.forEachSource { source in
                            if source.enabled { expectedArmed.insert(source.id) }
                          }

                          let dropOwner = random.chance(2) ? UInt64(1 + random.below(3)) : 0
                          let armRefusalTarget = random.chance(3) ? expectedArmed.sorted().first : nil
                          var armRefusalConsumed = false
                          var disarmRefusalsLeft = random.chance(4) ? 1 : 0
                          let injectWake = random.chance(3)

                          var platformArmed: [UInt64] = []
                          var platformDisarmed: [UInt64] = []
                          var wakeSignaled = false
                          var dropped = false

                          let result = controller.suspend(
                            token,
                            arm: { _, armedToken in
                              registry.armForSleep(
                                token: armedToken, scratch: scratchIDs,
                                arm: { source, _ in
                                  if armRefusalTarget == source.id, !armRefusalConsumed {
                                    armRefusalConsumed = true
                                    return false
                                  }
                                  platformArmed.append(source.id)
                                  return true
                                },
                                disarm: { source, _ in platformDisarmed.append(source.id) })
                            },
                            sleep: { _ in true },
                            park: { _, parkedToken, _ in
                              if dropOwner != 0 {
                                registry.dropProcess(dropOwner)
                                dropped = true
                              }
                              if injectWake {
                                // The machine may only resume through a still
                                // validatable source; a dropped but armed
                                // registration must still validate here.
                                var event: WakeEvent?
                                registry.forEachSource { source in
                                  if event == nil, registry.activate(id: source.id) != nil {
                                    event = WakeEvent(
                                      source: source.id, owner: source.owner,
                                      device: source.device, cause: .interrupt)
                                  }
                                }
                                if event != nil,
                                  p.gate.pointee.signal(parkedToken, cause: .interrupt, kick: {})
                                {
                                  wakeSignaled = true
                                }
                              }
                            },
                            resume: { _ in true },
                            disarmAndDrain: { drainedToken in
                              registry.disarmForSleep(token: drainedToken) { source, _ in
                                if disarmRefusalsLeft > 0 {
                                  disarmRefusalsLeft -= 1
                                  return false
                                }
                                platformDisarmed.append(source.id)
                                return true
                              }
                            })

                          var final = result
                          var rounds = 0
                          while case .recovering = final {
                            rounds += 1
                            XCTAssertLessThan(rounds, 32, "recovery must converge")
                            final = controller.recover(
                              resume: { _ in true },
                              disarmAndDrain: { drainedToken in
                                registry.disarmForSleep(token: drainedToken) { source, _ in
                                  if disarmRefusalsLeft > 0 {
                                    disarmRefusalsLeft -= 1
                                    return false
                                  }
                                  platformDisarmed.append(source.id)
                                  return true
                                }
                              })
                          }
                          guard case .finished(let exit) = final else {
                            XCTFail("cycle must finish")
                            return
                          }

                          // Invariant: nothing remains armed once the cycle has
                          // finished — every successful platform arm is matched
                          // by exactly one platform disarm, whether through
                          // rollback or resume drain.
                          let armedCounts = Dictionary(grouping: platformArmed, by: { $0 })
                            .mapValues { $0.count }
                          let disarmedCounts = Dictionary(grouping: platformDisarmed, by: { $0 })
                            .mapValues { $0.count }
                          for (id, count) in armedCounts {
                            XCTAssertEqual(
                              disarmedCounts[id] ?? 0, count,
                              "source \(id) must not remain armed after a finished cycle")
                          }
                          for id in platformDisarmed {
                            XCTAssertTrue(
                              armedCounts[id] != nil,
                              "platform disarm without a matching arm is a tracking failure")
                          }
                          XCTAssertTrue(
                            Set(platformArmed).isSubset(of: expectedArmed),
                            "only enabled live registrations may be armed")

                          if armRefusalConsumed {
                            armingRefusalCycles += 1
                            // Wake injection happens in park, which an arming
                            // refusal never reaches, so no wake can race here.
                            XCTAssertEqual(exit, .armingFailed)
                          } else if wakeSignaled {
                            wakeCycles += 1
                            XCTAssertEqual(exit, .wake(.interrupt))
                          }

                          // Invariant: process teardown completes by end of the
                          // cycle whether the victim's sources were armed or
                          // not, and retired registrations never validate again.
                          if dropped {
                            dropCycles += 1
                            registry.forEachSource { source in
                              XCTAssertNotEqual(
                                source.owner, dropOwner,
                                "dropped owner must have no live registration after disarm")
                            }
                            let droppedIDs = live.filter { $0.value == dropOwner }.map { $0.key }
                            for id in droppedIDs {
                              XCTAssertNil(registry.source(id: id))
                              XCTAssertNil(registry.activate(id: id))
                              live.removeValue(forKey: id)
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
    }

    // The stress mix must actually exercise every injected path.
    XCTAssertGreaterThan(cycles, 600)
    XCTAssertGreaterThan(wakeCycles, 50)
    XCTAssertGreaterThan(dropCycles, 100)
    XCTAssertGreaterThan(armingRefusalCycles, 20)
  }
}
