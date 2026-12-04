import KCore
import XCTest

@testable import TarwinArchHostedMachine

private func registers(_ seed: UInt64) -> HostedFloatingPointState {
  var state = HostedFloatingPointState()
  for register in 0..<HostedFloatingPointState.registerCount {
    state[register] = (seed &* 31 &+ UInt64(register), seed ^ UInt64(register) << 8)
  }
  state.control = seed
  return state
}

/// A user frame with every general register distinct.
private func userFrame(at programCounter: UInt64) -> HostedTrapFrame {
  var frame = HostedTrapFrame(origin: .user)
  for register in 0..<HostedTrapFrame.registerCount { frame[register] = 0x1000 + UInt64(register) }
  frame.programCounter = programCounter
  frame.stackPointer = 0x7FFF_0000
  frame.flags = 0x6
  return frame
}

final class SystemCallEntryTests: XCTestCase {
  // MARK: The thread pointer (section 11.3 rule 4)

  func testTheThreadPointerStartsAtTheControlBlockAndStaysWithItsThread() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertTrue(machine.createThreadFrame(1, threadPointer: 0xA000))
    XCTAssertTrue(machine.createThreadFrame(2, threadPointer: 0xB000))
    XCTAssertEqual(machine.savedThreadPointer(ofThread: 1), 0xA000)
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      XCTAssertEqual(machine.userThreadPointer, 0, "no thread is loaded")
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.userThreadPointer, 0xA000, "the control block address at first run")
      XCTAssertNil(machine.savedThreadPointer(ofThread: 1), "the register is live")
      XCTAssertFalse(machine.setSavedThreadPointer(1, ofThread: 1))
      machine.userThreadPointer = 0xA008
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.userThreadPointer, 0xB000, "thread 1's value did not follow the CPU")
      scheduler.save(thread: 2)
      scheduler.enterIdle()
      XCTAssertEqual(machine.userThreadPointer, 0, "idle holds no thread's register")
    }
    XCTAssertEqual(machine.savedThreadPointer(ofThread: 1), 0xA008)
    XCTAssertTrue(machine.setSavedThreadPointer(0xB010, ofThread: 2))
    XCTAssertNil(machine.savedThreadPointer(ofThread: 3))
    XCTAssertFalse(machine.setSavedThreadPointer(1, ofThread: 3))
    machine.run(cpu: 1) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.restore(thread: 1)
      XCTAssertEqual(machine.userThreadPointer, 0xA008, "what the thread wrote, on another CPU")
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      XCTAssertEqual(machine.userThreadPointer, 0xB010)
      scheduler.save(thread: 2)
      scheduler.restore(thread: 9)
      XCTAssertEqual(machine.userThreadPointer, 0, "a frame made by its first restore has none")
      scheduler.save(thread: 9)
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
  }

  func testAnExceptionSavesTheThreadPointerAndResumesWithTheHandlersValue() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let seen = Recorder<UInt64>()
    let replace = KernelAtomicUInt64(0)
    machine.setExceptionHandler { frame, _, _ in
      seen.append(frame.threadPointer)
      if replace.loadAcquire() != 0 { frame.threadPointer = replace.loadAcquire() }
    }
    XCTAssertTrue(machine.createThreadFrame(1, threadPointer: 0xC000))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.restore(thread: 1)
      var frame = userFrame(at: 0x4000)
      XCTAssertEqual(machine.takeException(&frame, cause: .breakpoint), .userFault(.debug))
      XCTAssertEqual(machine.userThreadPointer, 0xC000, "an untouched frame changes nothing")
      replace.storeRelease(0xC100)
      machine.takeException(&frame, cause: .breakpoint)
      XCTAssertEqual(machine.userThreadPointer, 0xC100)
      XCTAssertEqual(seen.values, [0xC000, 0xC000])
    }
  }

  func testAValueStoredForAThreadThatWasSwitchedAwayStaysWithThatThread() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertTrue(machine.createThreadFrame(1, threadPointer: 0xD000))
    XCTAssertTrue(machine.createThreadFrame(2, threadPointer: 0xE000))
    // The handler ends the faulting thread's run and puts another on the
    // CPU, as a kernel does for a thread it stops at an exception.
    machine.setExceptionHandler { frame, _, _ in
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.save(thread: 1)
      scheduler.restore(thread: 2)
      frame.threadPointer = 0xD0D0
    }
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.restore(thread: 1)
      var frame = userFrame(at: 0x4000)
      machine.takeException(&frame, cause: .undefinedInstruction)
      XCTAssertEqual(machine.loadedThread, 2)
      XCTAssertEqual(machine.userThreadPointer, 0xE000, "thread 2 keeps its own register")
      XCTAssertEqual(machine.savedThreadPointer(ofThread: 1), 0xD0D0)
    }
  }

  // MARK: The system-call instruction (sections 10.1 and 10.2)

  func testACallCarriesItsNumberAndArgumentsAndBringsBackTheResults() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let numbers = Recorder<UInt64>()
    let callers = Recorder<UInt64>()
    let arguments = Recorder<HostedSystemCallArguments>()
    let masked = Recorder<Bool>()
    machine.setExceptionHandler { frame, cause, disposition in
      XCTAssertEqual(cause, .systemCall)
      XCTAssertEqual(disposition, .systemCall)
      numbers.append(frame[HostedSystemCallConvention.numberRegister])
      callers.append(HostedSystemCallConvention.instructionAddress(of: frame))
      arguments.append(HostedSystemCallArguments(frame: frame))
      masked.append(machine.interruptsMasked)
      frame[HostedSystemCallConvention.statusRegister] = 7 | 3 << 32
      frame[HostedSystemCallConvention.detailRegister] = 0xDE7A
      frame[HostedSystemCallConvention.valueRegisters.lowerBound] = 100
      frame[HostedSystemCallConvention.valueRegisters.lowerBound + 1] = 200
    }
    XCTAssertTrue(machine.createThreadFrame(1, threadPointer: 0xA000))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.restore(thread: 1)
      machine.restoreInterrupts(0)
      machine.liveFloatingPoint = registers(3)
      _ = machine.useExtendedUnit(.allCases[0]) { $0[0] = 77 }
      var frame = userFrame(at: 0x4_0000)
      let sent = HostedSystemCallArguments(11, 12, 13, 14, 15, 16, 17, 18)
      let result = machine.executeSystemCall(&frame, number: 42, arguments: sent)
      XCTAssertEqual(result?.status, 7 | 3 << 32)
      XCTAssertEqual(result?.detail, 0xDE7A)
      XCTAssertEqual(result?.value0, 100)
      XCTAssertEqual(result?.value1, 200)
      XCTAssertEqual(result?.preservedState, true)
      XCTAssertEqual(result?.changedRegisters, 0)
      XCTAssertEqual(numbers.values, [42])
      XCTAssertEqual(arguments.values, [sent])
      XCTAssertEqual(callers.values, [0x4_0000], "the kernel can name the instruction")
      XCTAssertEqual(masked.values, [true], "entered with interrupts masked")
      XCTAssertFalse(machine.interruptsMasked, "and returned as user code ran")
      XCTAssertEqual(frame.programCounter, 0x4_0000 + HostedSystemCallConvention.instructionLength)
      XCTAssertEqual(frame[9], 0x1009, "registers outside the call are the thread's own")
      XCTAssertEqual(machine.exceptionCount, 1)
    }
  }

  func testEveryPieceOfStateTheKernelFailsToPreserveIsReported() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let damage = KernelAtomicUInt64(0)
    machine.setExceptionHandler { frame, _, _ in
      switch damage.loadAcquire() {
      case 1: frame[9] = 1; frame[30] = 2; frame[HostedSystemCallConvention.numberRegister] = 0
      case 2: frame.stackPointer &-= 16
      case 3: frame.flags ^= 1
      case 4: frame.threadPointer = 0x1234
      case 5: machine.liveFloatingPoint = registers(99)
      case 6: _ = machine.useExtendedUnit(.allCases[0]) { $0[1] &+= 1 }
      case 7: frame.programCounter = 0x9_0000
      case 8: machine.userThreadPointer = 0x4321
      default: frame[0] = 1; frame[1] = 2; frame[2] = 3; frame[3] = 4
      }
    }
    XCTAssertTrue(machine.createThreadFrame(1))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      scheduler.restore(thread: 1)
      func call() -> HostedSystemCallReturn {
        var frame = userFrame(at: 0x4_0000)
        return machine.executeSystemCall(&frame, number: 1)!
      }
      XCTAssertTrue(call().preservedState, "results alone are not damage")
      var expected = HostedSystemCallReturn()

      damage.storeRelease(1)
      expected.changedRegisters = 1 << 9 | 1 << 30 | 1 << UInt32(HostedSystemCallConvention.numberRegister)
      XCTAssertEqual(call(), expected)
      XCTAssertFalse(expected.preservedState)

      damage.storeRelease(2)
      expected = HostedSystemCallReturn()
      expected.stackPointerChanged = true
      XCTAssertEqual(call(), expected)

      damage.storeRelease(3)
      expected = HostedSystemCallReturn()
      expected.flagsChanged = true
      XCTAssertEqual(call(), expected)

      for way: UInt64 in [4, 8] {
        damage.storeRelease(way)
        expected = HostedSystemCallReturn()
        expected.threadPointerChanged = true
        XCTAssertEqual(call(), expected)
      }

      damage.storeRelease(5)
      expected = HostedSystemCallReturn()
      expected.floatingPointChanged = true
      XCTAssertEqual(call(), expected)

      damage.storeRelease(6)
      expected = HostedSystemCallReturn()
      expected.extendedStateChanged = true
      XCTAssertEqual(call(), expected, "a unit the thread had not used came back enabled")
      XCTAssertEqual(call(), expected, "and its contents changed under the thread")

      damage.storeRelease(7)
      expected = HostedSystemCallReturn()
      expected.resumedAfterInstruction = false
      XCTAssertEqual(call(), expected)
      XCTAssertFalse(expected.preservedState)
    }
  }

  func testOnlyUserCodeOnACPUExecutesTheInstruction() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let taken = KernelAtomicUInt64(0)
    machine.setExceptionHandler { _, _, _ in _ = taken.wrappingAddRelease(1) }
    var frame = userFrame(at: 0x4000)
    XCTAssertNil(machine.executeSystemCall(&frame, number: 1), "the caller executes for no CPU")
    machine.run(cpu: 0) {
      var kernel = HostedTrapFrame(origin: .kernel)
      kernel.programCounter = 0x8000
      XCTAssertNil(machine.executeSystemCall(&kernel, number: 1))
      XCTAssertEqual(kernel.programCounter, 0x8000, "nothing was executed")
      XCTAssertEqual(kernel[HostedSystemCallConvention.numberRegister], 0)
    }
    XCTAssertEqual(taken.loadAcquire(), 0)
    XCTAssertEqual(frame.programCounter, 0x4000)
  }

  /// Rule 3 across a call that sleeps: another thread runs on the CPU and
  /// leaves its own registers there before the caller is resumed.
  func testACallThatSleepsFindsItsRegistersWhenItResumes() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let results = Recorder<HostedSystemCallReturn>()
    machine.setExceptionHandler { frame, _, _ in
      var scheduler = HostedSchedulerMachine(machine: machine)
      switchThreads(&scheduler, from: 1, to: 2)
      XCTAssertTrue(machine.completeSwitch())
      // Thread 2 has put the caller back.
      frame[HostedSystemCallConvention.statusRegister] = 0
      frame[HostedSystemCallConvention.valueRegisters.lowerBound] = machine.loadedThread
    }
    let caller = try XCTUnwrap(
      HostedMachineContext(stack: try XCTUnwrap(HostedKernelStack())) {
        machine.liveFloatingPoint = registers(1)
        _ = machine.useExtendedUnit(.allCases[0]) { $0[0] = 0x51 }
        var frame = userFrame(at: 0x4_0000)
        if let result = machine.executeSystemCall(&frame, number: 5) { results.append(result) }
        return machine.retireLoadedThread()!
      })
    let other = try XCTUnwrap(
      HostedMachineContext(stack: try XCTUnwrap(HostedKernelStack())) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        XCTAssertEqual(machine.userThreadPointer, 0x2000)
        machine.liveFloatingPoint = registers(2)
        machine.userThreadPointer = 0x2222
        _ = machine.useExtendedUnit(.allCases[0]) { $0[0] = 0x52 }
        switchThreads(&scheduler, from: 2, to: 1)
        XCTAssertTrue(machine.completeSwitch())
        return machine.retireLoadedThread()!
      })
    XCTAssertTrue(machine.createThreadFrame(1, context: caller, threadPointer: 0x1000))
    XCTAssertTrue(machine.createThreadFrame(2, context: other, threadPointer: 0x2000))
    machine.run(cpu: 0) {
      var scheduler = HostedSchedulerMachine(machine: machine)
      XCTAssertTrue(machine.bindIdleContext())
      switchThreads(&scheduler, from: 0, to: 1)
      XCTAssertTrue(machine.completeSwitch())
      XCTAssertEqual(machine.savedThreadPointer(ofThread: 2), 0x2222)
      scheduler.restore(thread: 2)
      XCTAssertTrue(machine.completeSwitch())
      XCTAssertEqual(machine.frameFaultCount, 0)
    }
    caller.join()
    other.join()
    XCTAssertEqual(results.count, 1)
    XCTAssertEqual(results.values.first?.preservedState, true)
    XCTAssertEqual(results.values.first?.value0, 1)
  }

  // MARK: Cost

  func testCallAndSwitchCostDoNotGrowWithThreadsOrCPUs() throws {
    func best(_ iterations: Int, _ body: () -> Void) -> Double {
      var best = Double.infinity
      for _ in 0..<5 {
        let start = hostMonotonicNanos()
        for _ in 0..<iterations { body() }
        best = min(best, Double(hostMonotonicNanos() - start) / Double(iterations))
      }
      return best
    }
    func measure(cpus: Int, threads: UInt64) throws -> (call: Double, switching: Double) {
      let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus))
      for thread in 1...threads {
        XCTAssertTrue(machine.createThreadFrame(thread, threadPointer: thread << 12))
      }
      machine.setExceptionHandler { frame, _, _ in
        frame[HostedSystemCallConvention.statusRegister] = 0
      }
      return machine.run(cpu: cpus - 1) {
        var scheduler = HostedSchedulerMachine(machine: machine)
        scheduler.restore(thread: threads)
        machine.liveFloatingPoint = registers(1)
        var frame = userFrame(at: 0x4_0000)
        var preserved = true
        let call = best(50_000) {
          preserved = machine.executeSystemCall(&frame, number: 3)?.preservedState == true && preserved
        }
        XCTAssertTrue(preserved)
        scheduler.save(thread: threads)
        var pointers: UInt64 = 0
        let switching = best(20_000) {
          scheduler.restore(thread: 1)
          pointers &+= machine.userThreadPointer
          scheduler.save(thread: 1)
          scheduler.restore(thread: threads)
          pointers &+= machine.userThreadPointer
          scheduler.save(thread: threads)
        }
        XCTAssertEqual(pointers % ((1 << 12) + threads << 12), 0)
        return (call, switching)
      }!
    }
    let small = try measure(cpus: 1, threads: 2)
    let large = try measure(cpus: HostedMachine.maximumCPUCount, threads: 200_000)
    print("benchmark system call: small \(Int(small.call)) ns/op, large \(Int(large.call)) ns/op")
    print(
      "benchmark switch pair with thread pointer: small \(Int(small.switching)) ns/op, large \(Int(large.switching)) ns/op"
    )
    XCTAssertLessThan(large.call, small.call * 8 + 2_000, "a system call grows with size")
    XCTAssertLessThan(large.switching, small.switching * 8 + 2_000, "a switch grows with size")
  }
}
