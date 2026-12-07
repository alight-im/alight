import Synchronization
import TarwinArchHostedMachine
import TarwinTime
import XCTest

@testable import TarwinArchHostedTime

#if os(macOS)
  import Darwin
#elseif os(Linux)
  import Glibc
#endif

/// Section 23.7 over the hosted guest platform: production detection,
/// fixed-point clock arithmetic, lane-bound steal evidence and directed
/// hints are exercised against the machine they are meant to consume.
final class ParavirtualGuestTests: XCTestCase {
  private func machine(
    cpus: Int = 2, features: HostedParavirtualFeatures = .all,
    signature: String = "TarwinTarwin", honoursDirectedYield: Bool = true
  ) throws -> HostedMachine {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, counter: .manual(start: 1_000)))
    XCTAssertTrue(
      machine.installHypervisor(
        HostedHypervisor(
          signature: signature, features: features,
          honoursDirectedYield: honoursDirectedYield)))
    return machine
  }

  private func waitUntil(_ condition: () -> Bool) -> Bool {
    for _ in 0..<10_000 where !condition() { usleep(50) }
    return condition()
  }

  func testBareMetalHasNoDetectionClockOrHintEvidence() throws {
    let bare = try XCTUnwrap(HostedMachine(cpuCount: 2, counter: .manual(start: 1_000)))
    XCTAssertNil(bare.detectHostedParavirtualHypervisorX64())
    XCTAssertNil(bare.detectHostedParavirtualHypervisorArm())
    XCTAssertNil(bare.detectHostedParavirtualHypervisorRv64())
    let outcome = bare.run(cpu: 0) {
      (
        bare.readHostedParavirtualClock() == nil,
        bare.invokeHostedParavirtualHintX64(.kick, cpu: 1, hypervisor: nil),
        bare.invokeHostedParavirtualHintArm(.kick, cpu: 1, hypervisor: nil),
        bare.invokeHostedParavirtualHintRv64(.kick, cpu: 1, hypervisor: nil)
      )
    }
    let (clockAbsent, x64, arm, rv64) = try XCTUnwrap(outcome)
    XCTAssertTrue(clockAbsent)
    XCTAssertEqual(x64, .unavailable)
    XCTAssertEqual(arm, .unavailable)
    XCTAssertEqual(rv64, .unavailable)
  }

  func testProductionDetectionReadsTheHostedHypervisorEvidence() throws {
    let tarwin = try machine()
    let x64 = try XCTUnwrap(tarwin.detectHostedParavirtualHypervisorX64())
    XCTAssertTrue(x64.tarwin)
    XCTAssertTrue(x64.clock)
    XCTAssertTrue(x64.stealTime)
    XCTAssertTrue(x64.kick)
    XCTAssertTrue(x64.yield)
    XCTAssertTrue(x64.stableClock)

    let arm = try XCTUnwrap(tarwin.detectHostedParavirtualHypervisorArm())
    XCTAssertTrue(arm.tarwin)
    XCTAssertTrue(arm.stealTime)
    XCTAssertTrue(arm.kick)
    XCTAssertTrue(arm.yield)

    let rv64 = try XCTUnwrap(tarwin.detectHostedParavirtualHypervisorRv64())
    XCTAssertTrue(rv64.tarwin)
    XCTAssertTrue(rv64.stealTime)
    XCTAssertTrue(rv64.kick)
    XCTAssertTrue(rv64.yield)

    let foreign = try machine(features: [.stealTime], signature: "KVMKVMKVM")
    let foreignX64 = try XCTUnwrap(foreign.detectHostedParavirtualHypervisorX64())
    XCTAssertFalse(foreignX64.tarwin)
    XCTAssertFalse(foreignX64.clock)
    XCTAssertTrue(foreignX64.stealTime)
    XCTAssertFalse(foreignX64.kick)
    XCTAssertFalse(foreignX64.yield)
  }

  func testTheProductionClockConversionFollowsGuestTimeAcrossAPause() throws {
    let machine = try machine(cpus: 1)
    let first = try XCTUnwrap(
      machine.run(cpu: 0) { machine.readHostedParavirtualClock() }.flatMap { $0 })
    XCTAssertEqual(first.nanoseconds, 1_000)
    XCTAssertTrue(first.sample.stable)
    XCTAssertFalse(first.guestWasPaused)
    machine.advanceCounter(by: 7)
    XCTAssertEqual(paravirtualClockNanoseconds(first.sample, counter: machine.counter()), 1_007)

    XCTAssertTrue(machine.pauseGuest())
    machine.advanceCounter(by: 500)
    XCTAssertTrue(machine.resumeGuest())
    let paused = try XCTUnwrap(
      machine.run(cpu: 0) { machine.readHostedParavirtualClock() }.flatMap { $0 })
    XCTAssertEqual(paused.nanoseconds, 1_007, "the pause is not guest time")
    XCTAssertTrue(paused.guestWasPaused)

    machine.advanceCounter(by: 20)
    let later = try XCTUnwrap(
      machine.run(cpu: 0) { machine.readHostedParavirtualClock() }.flatMap { $0 })
    XCTAssertEqual(later.nanoseconds, 1_027)
  }

  func testCrossCpuStealEvidenceIsLaneBoundAndPublishedOnlyWhenTheCpuRuns() throws {
    let machine = try machine()
    let done = Atomic<UInt64>(0)
    let enabled = Atomic<UInt64>(0)
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.enableStealTime()
        machine.restoreInterrupts(0)
        enabled.store(1, ordering: .releasing)
        while done.load(ordering: .acquiring) == 0 {
          machine.pollInterrupts()
          usleep(50)
        }
      })
    XCTAssertTrue(waitUntil { enabled.load(ordering: .acquiring) != 0 })

    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 5_000_000_000))
    machine.advanceCounter(by: 500)
    let inProgress = try XCTUnwrap(machine.hostedParavirtualStealEvidence(cpu: 1))
    XCTAssertEqual(inProgress.cpu, 1)
    XCTAssertEqual(inProgress.sample.stolen, 0, "the running preemption is not yet published")
    XCTAssertEqual(inProgress.preemption, .preempted)

    let scheduled = machine.hypervisorSchedule(cpu: 1)
    XCTAssertTrue(scheduled)
    if !scheduled {
      _ = machine.reset(.warm)
      _ = machine.powerOff()
    }
    let published = try XCTUnwrap(machine.hostedParavirtualStealEvidence(cpu: 1))
    done.store(1, ordering: .releasing)
    thread.join()
    XCTAssertEqual(published.sample.stolen, 500)
    XCTAssertEqual(published.preemption, .running)
  }

  func testDirectedYieldHypercallsReachThePreemptedHostedCpuOnEveryArchitecture() throws {
    let machine = try machine()
    let done = Atomic<UInt64>(0)
    let running = Atomic<UInt64>(0)
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.restoreInterrupts(0)
        running.store(1, ordering: .releasing)
        while done.load(ordering: .acquiring) == 0 {
          machine.pollInterrupts()
          usleep(50)
        }
      })
    XCTAssertTrue(waitUntil { running.load(ordering: .acquiring) != 0 })

    let x64Presence = try XCTUnwrap(machine.detectHostedParavirtualHypervisorX64())
    let armPresence = try XCTUnwrap(machine.detectHostedParavirtualHypervisorArm())
    let rv64Presence = try XCTUnwrap(machine.detectHostedParavirtualHypervisorRv64())
    for architecture in [ParavirtualHintArchitecture.x64, .arm, .rv64] {
      XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
      XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 5_000_000_000))
      let outcome = try XCTUnwrap(
        machine.run(cpu: 0) {
          switch architecture {
          case .x64:
            return machine.invokeHostedParavirtualHintX64(.yield, cpu: 1, hypervisor: x64Presence)
          case .arm:
            return machine.invokeHostedParavirtualHintArm(.yield, cpu: 1, hypervisor: armPresence)
          case .rv64:
            return machine.invokeHostedParavirtualHintRv64(.yield, cpu: 1, hypervisor: rv64Presence)
          }
        })
      XCTAssertEqual(outcome, .completed)
      XCTAssertEqual(machine.isPreempted(cpu: 1), false)
      if machine.isPreempted(cpu: 1) == true { _ = machine.hypervisorSchedule(cpu: 1) }
    }
    done.store(1, ordering: .releasing)
    thread.join()
  }

  func testAKickHypercallWakesTheHostedWaiterAndIsRememberedBeforeItWaits() throws {
    let machine = try machine()
    let presence = try XCTUnwrap(machine.detectHostedParavirtualHypervisorX64())
    let woke = Atomic<UInt64>(0)
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.waitForKick()
        woke.store(1, ordering: .releasing)
      })

    // Even when this wins the race with the target's first wait, the
    // architecture contract remembers the kick and the wait must complete.
    let outcome = try XCTUnwrap(
      machine.run(cpu: 0) {
        machine.invokeHostedParavirtualHintX64(.kick, cpu: 1, hypervisor: presence)
      })
    XCTAssertEqual(outcome, .completed)
    let completed = waitUntil { woke.load(ordering: .acquiring) != 0 }
    XCTAssertTrue(completed)
    if !completed {
      _ = machine.reset(.warm)
      _ = machine.powerOff()
    }
    thread.join()
    XCTAssertEqual(machine.kickCount, 1)
  }

  func testTheProductionSpinPolicyConsumesHostedLaneEvidence() throws {
    let machine = try machine()
    let presence = try XCTUnwrap(machine.detectHostedParavirtualHypervisorX64())
    let done = Atomic<UInt64>(0)
    let enabled = Atomic<UInt64>(0)
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.enableStealTime()
        machine.restoreInterrupts(0)
        enabled.store(1, ordering: .releasing)
        while done.load(ordering: .acquiring) == 0 {
          machine.pollInterrupts()
          usleep(50)
        }
      })
    XCTAssertTrue(waitUntil { enabled.load(ordering: .acquiring) != 0 })
    XCTAssertTrue(machine.hypervisorPreempt(cpu: 1))
    XCTAssertTrue(machine.awaitHypervisorHold(cpu: 1, withinHostNanos: 5_000_000_000))
    XCTAssertEqual(
      machine.hostedParavirtualSpinStep(
        spins: 0, budget: 10, holderCPU: 1, hypervisor: presence),
      .yield(cpu: 1))

    XCTAssertTrue(machine.hypervisorSchedule(cpu: 1))
    done.store(1, ordering: .releasing)
    thread.join()
    XCTAssertEqual(
      machine.hostedParavirtualSpinStep(
        spins: 0, budget: 10, holderCPU: 1, hypervisor: presence),
      .spin)
    XCTAssertEqual(
      machine.hostedParavirtualSpinStep(
        spins: 10, budget: 10, holderCPU: nil, hypervisor: presence),
      .halt)
    XCTAssertEqual(
      machine.hostedParavirtualSpinStep(
        spins: 0, budget: 10, holderCPU: 2, hypervisor: presence),
      .invalidCPU)
  }
}
