import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// The members the scheduler's machine boundary requires, restated here
/// because this package may not import the scheduler. The conformance
/// below is the empty extension the scheduler's package writes.
protocol SchedulerMachineShape {
  mutating func save(thread: UInt64)
  mutating func restore(thread: UInt64)
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int)
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int)
  mutating func enterIdle()
  mutating func enterIdle(state: Int?)
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64)
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64)
  mutating func releaseExtendedVectors(thread: UInt64)
}
extension HostedSchedulerMachine: SchedulerMachineShape {}

/// What a scheduler does for one switch, through the boundary only.
func switchThreads<M: SchedulerMachineShape>(_ machine: inout M, from: UInt64, to: UInt64) {
  if from != 0 {
    machine.endCPUAccounting(executing: from, charging: from)
    machine.save(thread: from)
  }
  if to != 0 {
    machine.restore(thread: to)
    machine.beginCPUAccounting(executing: to, charging: to)
  } else {
    machine.enterIdle(state: nil)
  }
}

private func pattern(_ seed: UInt64) -> HostedFloatingPointState {
  var state = HostedFloatingPointState()
  for register in 0..<HostedFloatingPointState.registerCount {
    state[register] = (seed &+ UInt64(register), ~seed &- UInt64(register))
  }
  state.control = seed ^ 0x55
  state.status = seed ^ 0xAA
  return state
}

final class ThreadFrameTests: XCTestCase {
  func testEachThreadKeepsItsOwnFloatingPointStateAcrossSwitches() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.loadedThread, 1)
      XCTAssertEqual(machine.liveFloatingPoint, HostedFloatingPointState(), "a new thread starts zeroed")
      XCTAssertNil(machine.savedFloatingPoint(ofThread: 1), "live registers are not in the frame")
      machine.liveFloatingPoint = pattern(11)
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.loadedThread, 0)
      XCTAssertEqual(machine.savedFloatingPoint(ofThread: 1), pattern(11))

      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.liveFloatingPoint, HostedFloatingPointState(), "thread 1 does not leak into thread 2")
      machine.liveFloatingPoint = pattern(22)
      scheduler.save(thread: 2)

      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(11))
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(22))
      scheduler.save(thread: 2)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testIdleLoadsNoUserStateAndRecordsTheSelectedState() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      XCTAssertFalse(machine.isIdle)
      scheduler.restore(thread: 1)
      machine.liveFloatingPoint = pattern(5)
      scheduler.save(thread: 1)
      scheduler.enterIdle(state: 3)
      XCTAssertTrue(machine.isIdle)
      XCTAssertEqual(machine.selectedIdleState, 3)
      XCTAssertEqual(machine.liveFloatingPoint, HostedFloatingPointState(), "idle sees no user registers")
      scheduler.enterIdle()
      XCTAssertNil(machine.selectedIdleState)
      XCTAssertEqual(machine.idleEntryCount, 2)
      scheduler.restore(thread: 1)
      XCTAssertFalse(machine.isIdle)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(5))
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testTheThreadThatBroughtTheCPUUpIsSavedByItsFirstSwitch() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      machine.liveFloatingPoint = pattern(9)
      scheduler.save(thread: 40)
      XCTAssertEqual(machine.frameFaultCount, 0)
      XCTAssertEqual(machine.savedFloatingPoint(ofThread: 40), pattern(9))
      // Only the first save may name a thread that was never restored.
      scheduler.save(thread: 41)
      XCTAssertEqual(machine.lastFrameFault, .notLoaded)
      XCTAssertNil(machine.savedFloatingPoint(ofThread: 41))
    }
  }

  func testMisuseIsRefusedAndLeavesFramesIntact() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var scheduler = HostedSchedulerMachine(machine: machine)
    scheduler.restore(thread: 1)
    XCTAssertEqual(machine.lastFrameFault, .noCPU, "off the machine")
    var faults = machine.frameFaultCount
    func expect(_ fault: HostedFrameFault, _ message: String, line: UInt = #line) {
      XCTAssertEqual(machine.frameFaultCount, faults + 1, message, line: line)
      XCTAssertEqual(machine.lastFrameFault, fault, message, line: line)
      faults = machine.frameFaultCount
    }
    XCTAssertFalse(machine.createThreadFrame(0))
    XCTAssertTrue(machine.createThreadFrame(1))
    XCTAssertFalse(machine.createThreadFrame(1), "a thread has one frame")
    XCTAssertTrue(machine.setSavedFloatingPoint(pattern(1), ofThread: 1))

    let loaded = Flag()
    let done = Flag()
    let other = try XCTUnwrap(
      machine.start(cpu: 1) {
        var remote = HostedSchedulerMachine(machine: machine)
        remote.restore(thread: 1)
        loaded.set()
        while !done.isSet { usleep(100) }
        remote.save(thread: 1)
      })
    while !loaded.isSet { usleep(100) }
    XCTAssertEqual(machine.cpuLoaded(withThread: 1), 1)
    XCTAssertFalse(machine.destroyThreadFrame(1), "a loaded frame cannot be destroyed")
    XCTAssertFalse(machine.setSavedFloatingPoint(pattern(2), ofThread: 1))

    machine.run(cpu: 0) {
      scheduler.restore(thread: 0)
      expect(.idleThread, "thread zero has no frame")
      scheduler.restore(thread: 1)
      expect(.loadedElsewhere, "a thread runs on one CPU")
      XCTAssertEqual(machine.loadedThread, 0)
      scheduler.restore(thread: 2)
      machine.liveFloatingPoint = pattern(2)
      scheduler.restore(thread: 3)
      expect(.stillLoaded, "the outgoing thread was not saved")
      scheduler.enterIdle()
      expect(.stillLoaded, "idle entered over a loaded thread")
      scheduler.save(thread: 3)
      expect(.notLoaded, "save names the loaded thread")
      XCTAssertEqual(machine.loadedThread, 2)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(2))
      scheduler.save(thread: 2)
    }
    done.set()
    other.join()
    XCTAssertNil(machine.cpuLoaded(withThread: 1))
    XCTAssertEqual(machine.savedFloatingPoint(ofThread: 1), pattern(1))
    XCTAssertEqual(machine.savedFloatingPoint(ofThread: 2), pattern(2))
    XCTAssertTrue(machine.destroyThreadFrame(1))
    XCTAssertFalse(machine.destroyThreadFrame(1))
    XCTAssertEqual(machine.frameFaultCount, faults)
  }

  func testGoingOfflineSavesTheLoadedThread() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 7)
      machine.liveFloatingPoint = pattern(7)
    }
    XCTAssertEqual(machine.savedFloatingPoint(ofThread: 7), pattern(7))
    machine.run(cpu: 1) {
      scheduler.restore(thread: 7)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(7))
    }
    XCTAssertEqual(machine.frameFaultCount, 0)
  }

  // MARK: Lazy units (section 12.10 item 3)

  func testALazyUnitTrapsOncePerThreadAndStaysInItsSwitchMask() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      XCTAssertNil(machine.useExtendedUnit(.sve) { _ in 0 }, "no thread loaded")
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), 0)
      var trapped: [(HostedExtendedUnit, UInt64)] = []
      for round in 0..<3 {
        machine.useExtendedUnit(.sve, firstUse: { trapped.append(($0, $1)) }) { words in
          XCTAssertEqual(words.count, HostedExtendedUnit.sve.wordCount)
          if round == 0 { XCTAssertTrue(words.allSatisfy { $0 == 0 }, "enabled with zeroed state") }
          words[3] = 0xABCD
        }
      }
      XCTAssertEqual(trapped.count, 1)
      XCTAssertEqual(trapped.first?.0, .sve)
      XCTAssertEqual(trapped.first?.1, 1)
      XCTAssertEqual(machine.extendedUnitTrapCount, 1)
      XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), HostedExtendedUnit.sve.bit)
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.savedExtendedState(.sve, ofThread: 1)?[3], 0xABCD)
      XCTAssertNil(machine.savedExtendedState(.amx, ofThread: 1), "an unused unit is not saved")

      // A thread that never used the unit finds it disabled and, on its
      // own first use, empty.
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.enabledExtendedUnits, 0)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[3] }, 0)
      XCTAssertEqual(machine.extendedUnitTrapCount, 2)
      scheduler.save(thread: 2)

      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.enabledExtendedUnits, HostedExtendedUnit.sve.bit)
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[3] }, 0xABCD)
      XCTAssertEqual(machine.extendedUnitTrapCount, 2, "no second trap for thread 1")
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testMigrationKeepsTheSwitchMaskAndTheUnitState() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.useExtendedUnit(.sme) { $0[0] = 77 }
      machine.useExtendedUnit(.amx) { $0[1] = 88 }
      scheduler.save(thread: 1)
    }
    let mask = HostedExtendedUnit.sme.bit | HostedExtendedUnit.amx.bit
    XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), mask)
    machine.run(cpu: 1) {
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.enabledExtendedUnits, mask)
      XCTAssertEqual(machine.useExtendedUnit(.sme) { $0[0] }, 77)
      XCTAssertEqual(machine.useExtendedUnit(.amx) { $0[1] }, 88)
      XCTAssertEqual(machine.extendedUnitTrapCount, 0, "the mask moved with the thread")
      scheduler.save(thread: 1)
    }
    XCTAssertEqual(machine.frameFaultCount, 0)
  }

  func testRemovalReleasesTheThreadsLazyUnitStateExactlyOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.useExtendedUnit(.sve) { $0[3] = 0xABCD }
      machine.useExtendedUnit(.amx) { $0[1] = 88 }
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), HostedExtendedUnit.sve.bit | HostedExtendedUnit.amx.bit)
      XCTAssertEqual(machine.extendedUnitReleaseCount, 0, "switches are not removal")

      scheduler.releaseExtendedVectors(thread: 1)
      XCTAssertEqual(machine.extendedUnitReleaseCount, 1)
      XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), 0, "the mask is released with the state")
      XCTAssertNil(machine.savedExtendedState(.sve, ofThread: 1), "the saved state is recycled")
      XCTAssertNil(machine.savedExtendedState(.amx, ofThread: 1))
      XCTAssertEqual(machine.frameFaultCount, 0, "release must not refuse")
    }
  }

  func testMigrationNeverReleasesAndRemovalOfAnUnusedThreadIsCounted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.useExtendedUnit(.sme) { $0[0] = 77 }
      scheduler.save(thread: 1)
    }
    machine.run(cpu: 1) {
      scheduler.restore(thread: 1)
      scheduler.save(thread: 1)
    }
    XCTAssertEqual(machine.extendedUnitReleaseCount, 0, "migration carries the resources with the thread")
    XCTAssertEqual(machine.extendedUnitMask(ofThread: 1), HostedExtendedUnit.sme.bit)

    machine.run(cpu: 0) {
      // A thread that never used a unit still releases exactly once: the
      // count, not the mask, is the evidence the hook ran.
      scheduler.restore(thread: 2)
      scheduler.save(thread: 2)
      scheduler.releaseExtendedVectors(thread: 2)
      XCTAssertEqual(machine.extendedUnitReleaseCount, 1)
      // A thread with no frame holds nothing; the call is still the
      // scheduler's one release and is counted.
      scheduler.releaseExtendedVectors(thread: 99)
      XCTAssertEqual(machine.extendedUnitReleaseCount, 2)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testReleasingALoadedThreadIsAContractViolation() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.useExtendedUnit(.sve) { $0[3] = 0xABCD }
      scheduler.releaseExtendedVectors(thread: 1)
      XCTAssertEqual(machine.lastFrameFault, .loadedElsewhere)
      XCTAssertEqual(machine.extendedUnitReleaseCount, 0, "a violated release recycles nothing")
      XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[3] }, 0xABCD, "the live state is untouched")
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.savedExtendedState(.sve, ofThread: 1)?[3], 0xABCD)
    }
  }

  // MARK: Kernel floating point (section 12.10 item 2)

  func testKernelFloatingPointBracketsNestAndNeverReachTheUserFrame() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      machine.liveFloatingPoint = pattern(100)
      let depth = HostedMachine.kernelFloatingPointFrameCount
      for level in 0..<depth {
        scheduler.saveUserFPForKernel(thread: 1, depth: level)
        // Kernel code inside the bracket overwrites the registers.
        machine.liveFloatingPoint = pattern(UInt64(1000 + level))
      }
      XCTAssertEqual(machine.kernelFloatingPointDepth, depth)
      for level in stride(from: depth - 1, through: 0, by: -1) {
        scheduler.restoreUserFPForKernel(thread: 1, depth: level)
        let expected = level == 0 ? pattern(100) : pattern(UInt64(1000 + level - 1))
        XCTAssertEqual(machine.liveFloatingPoint, expected, "level \(level) resumes what it interrupted")
      }
      XCTAssertEqual(machine.kernelFloatingPointDepth, 0)
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.savedFloatingPoint(ofThread: 1), pattern(100))
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testKernelFloatingPointFrameMisuseIsRefused() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      // Thread zero is the idle context.
      scheduler.enterIdle()
      scheduler.saveUserFPForKernel(thread: 0, depth: 0)
      scheduler.restoreUserFPForKernel(thread: 0, depth: 0)
      XCTAssertEqual(machine.frameFaultCount, 0)

      scheduler.restore(thread: 1)
      machine.liveFloatingPoint = pattern(1)
      var faults: UInt64 = 0
      func refused(_ body: () -> Void, line: UInt = #line) {
        body()
        faults += 1
        XCTAssertEqual(machine.frameFaultCount, faults, line: line)
        XCTAssertEqual(machine.lastFrameFault, .kernelFrame, line: line)
        XCTAssertEqual(machine.liveFloatingPoint, pattern(1), line: line)
      }
      refused { scheduler.restoreUserFPForKernel(thread: 1, depth: 0) }
      refused { scheduler.saveUserFPForKernel(thread: 1, depth: -1) }
      refused { scheduler.saveUserFPForKernel(thread: 1, depth: HostedMachine.kernelFloatingPointFrameCount) }
      refused { scheduler.saveUserFPForKernel(thread: 2, depth: 0) }
      scheduler.saveUserFPForKernel(thread: 1, depth: 0)
      refused { scheduler.saveUserFPForKernel(thread: 1, depth: 0) }
      scheduler.restoreUserFPForKernel(thread: 1, depth: 0)
      scheduler.save(thread: 1)
    }
  }

  // MARK: Accounting

  func testAccountingChargesTheChargingThreadForExactlyItsRuns() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 1_000)))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      switchThreads(&scheduler, from: 0, to: 1)
      XCTAssertTrue(machine.advanceCounter(by: 300))
      switchThreads(&scheduler, from: 1, to: 2)
      XCTAssertTrue(machine.advanceCounter(by: 50))
      switchThreads(&scheduler, from: 2, to: 0)
      XCTAssertTrue(machine.advanceCounter(by: 10_000))
      // A donated run: thread 2 executes, thread 1 is charged.
      scheduler.restore(thread: 2)
      scheduler.beginCPUAccounting(executing: 2, charging: 1)
      XCTAssertTrue(machine.advanceCounter(by: 7))
      scheduler.endCPUAccounting(executing: 2, charging: 1)
      scheduler.save(thread: 2)
      XCTAssertEqual(machine.cpuTicks(ofThread: 1), 307)
      XCTAssertEqual(machine.cpuTicks(ofThread: 2), 50)
      XCTAssertEqual(machine.frameFaultCount, 0)

      scheduler.endCPUAccounting(executing: 2, charging: 2)
      XCTAssertEqual(machine.lastFrameFault, .accounting, "no run is open")
      scheduler.beginCPUAccounting(executing: 1, charging: 1)
      scheduler.beginCPUAccounting(executing: 2, charging: 2)
      XCTAssertEqual(machine.frameFaultCount, 2, "a run is already open")
      XCTAssertTrue(machine.advanceCounter(by: 5))
      scheduler.endCPUAccounting(executing: 1, charging: 2)
      XCTAssertEqual(machine.frameFaultCount, 3, "the end names the open run")
      scheduler.endCPUAccounting(executing: 1, charging: 1)
      XCTAssertEqual(machine.cpuTicks(ofThread: 1), 312)
      XCTAssertEqual(machine.cpuTicks(ofThread: 2), 50)
    }
  }

  // MARK: Threads with their own contexts

  func testThreadsWithContextsResumeWhereTheyWereSaved() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let log = Recorder<String>()
    let stackA = try XCTUnwrap(HostedKernelStack())
    let stackB = try XCTUnwrap(HostedKernelStack())
    let contextA = try XCTUnwrap(
      HostedMachineContext(stack: stackA) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        XCTAssertEqual(machine.loadedThread, 1)
        machine.liveFloatingPoint = pattern(1)
        log.append("a1")
        switchThreads(&scheduler, from: 1, to: 2)
        // The scheduler's switch is over before the stack changes.
        XCTAssertEqual(machine.loadedThread, 2)
        log.append("a1 switched")
        XCTAssertTrue(machine.completeSwitch())
        XCTAssertEqual(machine.loadedThread, 1)
        XCTAssertEqual(machine.liveFloatingPoint, pattern(1))
        log.append("a2")
        return machine.retireLoadedThread()!
      })
    let contextB = try XCTUnwrap(
      HostedMachineContext(stack: stackB) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        XCTAssertEqual(machine.liveFloatingPoint, HostedFloatingPointState())
        machine.liveFloatingPoint = pattern(2)
        log.append("b1")
        switchThreads(&scheduler, from: 2, to: 1)
        XCTAssertTrue(machine.completeSwitch())
        XCTAssertEqual(machine.loadedThread, 2)
        XCTAssertEqual(machine.liveFloatingPoint, pattern(2))
        log.append("b2")
        return machine.retireLoadedThread()!
      })
    XCTAssertTrue(machine.createThreadFrame(1, context: contextA))
    XCTAssertTrue(machine.createThreadFrame(2, context: contextB))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      XCTAssertNil(machine.retireLoadedThread(), "nothing loaded")
      XCTAssertTrue(machine.bindIdleContext())
      switchThreads(&scheduler, from: 0, to: 1)
      XCTAssertEqual(log.count, 0, "nothing runs before the switch completes")
      XCTAssertTrue(machine.completeSwitch())
      // Thread 1 ended and handed the CPU to the idle context.
      XCTAssertEqual(log.values, ["a1", "a1 switched", "b1", "a2"])
      XCTAssertNil(machine.cpuTicks(ofThread: 1), "its frame went with it")
      XCTAssertTrue(machine.isIdle)
      XCTAssertEqual(machine.loadedThread, 0)
      XCTAssertEqual(machine.liveFloatingPoint, HostedFloatingPointState())
      XCTAssertEqual(machine.cpuLoaded(withThread: 1), nil)
      XCTAssertTrue(machine.completeSwitch(), "nothing selected: stays here")
      scheduler.restore(thread: 2)
      XCTAssertTrue(machine.completeSwitch())
      XCTAssertEqual(log.values, ["a1", "a1 switched", "b1", "a2", "b2"])
      XCTAssertEqual(machine.threadFrameCount, 0, "ended threads leave no frame")
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
    contextA.join()
    contextB.join()
    XCTAssertTrue(contextA.isFinished)
    XCTAssertTrue(contextB.isFinished)
    let finished = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertTrue(finished.createThreadFrame(1, context: contextA))
    finished.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: finished)
      XCTAssertTrue(finished.completeSwitch())
      scheduler.restore(thread: 1)
      XCTAssertEqual(finished.lastFrameFault, .contextUnavailable)
      XCTAssertEqual(finished.loadedThread, 0)
    }
  }

  func testAnAdoptedBootContextIsAThreadLikeAnyOther() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let log = Recorder<String>()
    let stack = try XCTUnwrap(HostedKernelStack())
    let worker = try XCTUnwrap(
      HostedMachineContext(stack: stack) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        log.append("worker")
        // Back to the boot thread, then never resumed: ends parked.
        switchThreads(&scheduler, from: 2, to: 1)
        machine.completeSwitch()
        fatalError("thread 2 is never restored again")
      })
    XCTAssertTrue(machine.createThreadFrame(2, context: worker))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      XCTAssertTrue(machine.adoptCurrentContext(forThread: 1))
      machine.liveFloatingPoint = pattern(1)
      scheduler.beginCPUAccounting(executing: 1, charging: 1)
      switchThreads(&scheduler, from: 1, to: 2)
      XCTAssertTrue(machine.completeSwitch())
      log.append("boot")
      XCTAssertEqual(machine.loadedThread, 1)
      XCTAssertEqual(machine.liveFloatingPoint, pattern(1))
      scheduler.endCPUAccounting(executing: 1, charging: 1)
      scheduler.save(thread: 1)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
    XCTAssertEqual(log.values, ["worker", "boot"])
  }

  func testAThreadSavedOnOneCPUResumesOnAnother() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    for round in 0..<20 {
      let thread = UInt64(100 + round)
      let saved = Flag()
      let resumedOn = Recorder<Int>()
      let stack = try XCTUnwrap(HostedKernelStack())
      let context = try XCTUnwrap(
        HostedMachineContext(stack: stack) {
          var scheduler = HostedSchedulerMachine(machine: machine)
          resumedOn.append(machine.currentCPU ?? -1)
          machine.liveFloatingPoint = pattern(thread)
          machine.useExtendedUnit(.sve) { $0[0] = thread }
          scheduler.save(thread: thread)
          // From here another CPU may restore the thread, before this CPU
          // has left its context.
          saved.set()
          scheduler.enterIdle(state: 1)
          machine.completeSwitch()
          resumedOn.append(machine.currentCPU ?? -1)
          XCTAssertEqual(machine.liveFloatingPoint, pattern(thread))
          XCTAssertEqual(machine.useExtendedUnit(.sve) { $0[0] }, thread)
          return machine.retireLoadedThread()!
        })
      XCTAssertTrue(machine.createThreadFrame(thread, context: context))
      let second = try XCTUnwrap(
        machine.start(cpu: 1) {
          var scheduler = HostedSchedulerMachine(machine: machine)
          XCTAssertTrue(machine.bindIdleContext())
          while !saved.isSet { hostedSpinPause() }
          scheduler.restore(thread: thread)
          XCTAssertTrue(machine.completeSwitch())
          XCTAssertTrue(machine.isIdle)
        })
      machine.run(cpu: 0) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        XCTAssertTrue(machine.bindIdleContext())
        scheduler.restore(thread: thread)
        XCTAssertTrue(machine.completeSwitch())
        XCTAssertTrue(machine.isIdle)
        XCTAssertEqual(machine.selectedIdleState, 1)
      }
      second.join()
      context.join()
      XCTAssertEqual(resumedOn.values, [0, 1])
    }
    XCTAssertEqual(machine.frameFaultCount, 0)
    XCTAssertEqual(machine.threadFrameCount, 0)
  }
}

final class ThreadFrameBenchmarks: XCTestCase {
  /// A switch costs the same whatever the number of threads on the machine.
  func testSwitchCostDoesNotGrowWithThreadCount() throws {
    func measure(threads: Int) throws -> Double {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      for thread in 1...threads { XCTAssertTrue(machine.createThreadFrame(UInt64(thread))) }
      var scheduler = HostedSchedulerMachine(machine: machine)
      return machine.run(cpu: 0) {
        var next: UInt64 = 1
        var best = Double.infinity
        for _ in 0..<5 {
          let start = hostMonotonicNanos()
          for _ in 0..<50_000 {
            scheduler.restore(thread: next)
            scheduler.beginCPUAccounting(executing: next, charging: next)
            scheduler.endCPUAccounting(executing: next, charging: next)
            scheduler.save(thread: next)
            next = next % UInt64(threads) + 1
          }
          best = min(best, Double(hostMonotonicNanos() - start) / 50_000)
        }
        return best
      }!
    }
    let small = try measure(threads: 8)
    let large = try measure(threads: 200_000)
    print("benchmark thread switch with accounting: small \(Int(small)) ns/op, large \(Int(large)) ns/op")
    XCTAssertLessThan(large, small * 8 + 2_000, "a switch grows with the number of threads")
  }

  func testKernelFloatingPointBracketAndLazyUnitUseAreConstant() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var scheduler = HostedSchedulerMachine(machine: machine)
    machine.run(cpu: 0) {
      scheduler.restore(thread: 1)
      var best = (Double.infinity, Double.infinity)
      for _ in 0..<5 {
        var start = hostMonotonicNanos()
        for _ in 0..<200_000 {
          scheduler.saveUserFPForKernel(thread: 1, depth: 0)
          scheduler.restoreUserFPForKernel(thread: 1, depth: 0)
        }
        best.0 = min(best.0, Double(hostMonotonicNanos() - start) / 200_000)
        start = hostMonotonicNanos()
        for _ in 0..<200_000 { machine.useExtendedUnit(.amx) { $0[0] &+= 1 } }
        best.1 = min(best.1, Double(hostMonotonicNanos() - start) / 200_000)
      }
      print("benchmark kernel FP bracket: \(Int(best.0)) ns/op; lazy unit use: \(Int(best.1)) ns/op")
      XCTAssertEqual(machine.useExtendedUnit(.amx) { $0[0] }, 1_000_000)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }
}
