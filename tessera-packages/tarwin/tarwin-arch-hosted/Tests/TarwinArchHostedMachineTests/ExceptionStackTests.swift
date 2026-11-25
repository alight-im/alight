import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Section 8.3: interrupts and exceptions run on per-CPU stacks, and the
/// work that sleeps or switches threads leaves them.
final class ExceptionStackTests: XCTestCase {
  /// Where the caller's frame is.
  @inline(never)
  private static func stackAddress() -> UInt {
    var local = 0
    return withUnsafePointer(to: &local) { UInt(bitPattern: $0) }
  }

  /// Calls itself `frames` deep with half a kibibyte of frame each time;
  /// the address of the deepest frame.
  @inline(never)
  private static func deepest(frames: Int) -> UInt {
    withUnsafeTemporaryAllocation(byteCount: 512, alignment: 16) { buffer in
      buffer.initializeMemory(as: UInt8.self, repeating: UInt8(truncatingIfNeeded: frames))
      guard frames > 1 else { return UInt(bitPattern: buffer.baseAddress!) }
      return deepest(frames: frames - 1) | UInt(buffer[0] & 0)
    }
  }

  private func machineWithStacks(
    cpuCount: Int = 1, lineCount: Int = 0, shadowStacks: Bool = true
  ) throws -> HostedMachine {
    try XCTSkipUnless(HostedMachine.exceptionStacksSupported)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpuCount, lineCount: lineCount))
    XCTAssertTrue(machine.installExceptionStacks(shadowStacks: shadowStacks))
    return machine
  }

  func testAnInterruptRunsOnTheStackOfTheCPUThatTakesIt() throws {
    let machine = try machineWithStacks(cpuCount: 2)
    let addresses = Recorder<(Int, UInt, Bool)>()
    machine.setInterruptHandler { interrupt in
      addresses.append((interrupt.cpu, Self.stackAddress(), machine.isOnExceptionStack))
    }
    for cpu in 0..<2 {
      machine.run(cpu: cpu) {
        XCTAssertFalse(machine.isOnExceptionStack)
        machine.sendReschedule(to: cpu)
        machine.restoreInterrupts(0)
        XCTAssertFalse(machine.isOnExceptionStack)
        XCTAssertEqual(machine.exceptionStackEntryCount, 1)
        XCTAssertFalse(
          machine.exceptionStack(ofCPU: cpu)!.contains(Self.stackAddress()),
          "the interrupted code is back on its own stack")
      }
    }
    XCTAssertEqual(addresses.count, 2)
    let first = try XCTUnwrap(machine.exceptionStack(ofCPU: 0))
    let second = try XCTUnwrap(machine.exceptionStack(ofCPU: 1))
    XCTAssertFalse(first === second)
    for (cpu, address, onStack) in addresses.values {
      XCTAssertTrue(onStack)
      XCTAssertEqual(first.contains(address), cpu == 0)
      XCTAssertEqual(second.contains(address), cpu == 1)
    }
    XCTAssertGreaterThan(first.highWaterBytes(), 0)
    XCTAssertNil(machine.exceptionStack(ofCPU: 2))
  }

  func testAMachineWithoutExceptionStacksHandlesWhereItWasInterrupted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let ran = Flag()
    machine.setInterruptHandler { _ in
      XCTAssertFalse(machine.isOnExceptionStack)
      XCTAssertFalse(machine.requestThreadWork(), "there is no stack to leave")
      ran.set()
    }
    machine.setThreadWorkHandler { _ in XCTFail("nothing was requested") }
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      XCTAssertEqual(machine.exceptionStackEntryCount, 0)
    }
    XCTAssertTrue(ran.isSet)
    XCTAssertNil(machine.exceptionStack(ofCPU: 0))
  }

  func testStacksAreInstalledOnceAndOnlyWhileEveryCPUIsOffline() throws {
    try XCTSkipUnless(HostedMachine.exceptionStacksSupported)
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    machine.run(cpu: 1) {
      XCTAssertFalse(machine.installExceptionStacks(), "a CPU is running on some stack")
    }
    XCTAssertNil(machine.exceptionStack(ofCPU: 0))
    XCTAssertFalse(machine.installExceptionStacks(bytes: HostedKernelStack.kernelStackBytes - 1))
    XCTAssertNil(machine.exceptionStack(ofCPU: 0))
    XCTAssertTrue(machine.installExceptionStacks(shadowStacks: false))
    XCTAssertNil(machine.exceptionShadowStack(ofCPU: 0))
    let stack = try XCTUnwrap(machine.exceptionStack(ofCPU: 0))
    XCTAssertFalse(machine.installExceptionStacks())
    XCTAssertTrue(machine.exceptionStack(ofCPU: 0) === stack)
    XCTAssertTrue(stack.isGuard(UInt(bitPattern: stack.base) - 1), "a guard page below")
  }

  func testAnExceptionAndWhatNestsInItShareTheStack() throws {
    let machine = try machineWithStacks()
    let stack = try XCTUnwrap(machine.exceptionStack(ofCPU: 0))
    let order = Recorder<String>()
    let addresses = Recorder<UInt>()
    machine.setInterruptHandler { _ in
      order.append("interrupt")
      addresses.append(Self.stackAddress())
    }
    machine.setExceptionHandler { frame, cause, _ in
      addresses.append(Self.stackAddress())
      if cause == .breakpoint {
        order.append("nested")
        return
      }
      order.append("outer")
      XCTAssertTrue(machine.isOnExceptionStack)
      // An interrupt and an exception taken by the handler itself.
      machine.sendReschedule(to: 0)
      let mask = machine.maskInterrupts()
      machine.restoreInterrupts(0)
      _ = machine.maskInterrupts()
      machine.restoreInterrupts(mask)
      var nested = HostedTrapFrame(origin: .kernel)
      machine.takeException(&nested, cause: .breakpoint)
      XCTAssertTrue(machine.isOnExceptionStack, "still on it after what nested returned")
      frame[0] = 7
    }
    machine.run(cpu: 0) {
      var frame = HostedTrapFrame(origin: .user)
      XCTAssertEqual(machine.takeException(&frame, cause: .undefinedInstruction), .userFault(.undefinedInstruction))
      XCTAssertEqual(frame[0], 7, "the frame the handler edited is the caller's")
      XCTAssertFalse(machine.isOnExceptionStack)
      XCTAssertEqual(machine.exceptionStackEntryCount, 1, "one first-level entry")
    }
    XCTAssertEqual(order.values, ["outer", "interrupt", "nested"])
    XCTAssertEqual(addresses.count, 3)
    for address in addresses.values { XCTAssertTrue(stack.contains(address)) }
  }

  func testHandlersUseTheCPUsStackAndNotTheThreads() throws {
    let machine = try machineWithStacks()
    let exceptionStack = try XCTUnwrap(machine.exceptionStack(ofCPU: 0))
    let threadStack = try XCTUnwrap(HostedKernelStack())
    machine.setInterruptHandler { _ in
      // A handler 64 KiB deep.
      XCTAssertTrue(exceptionStack.contains(Self.deepest(frames: 128)))
    }
    machine.run(cpu: 0) {
      let boot = machine.currentContext!
      let worker = HostedMachineContext(stack: threadStack) {
        machine.sendReschedule(to: 0)
        machine.restoreInterrupts(0)
        _ = machine.maskInterrupts()
        return boot
      }!
      XCTAssertTrue(machine.switchContext(to: worker))
      worker.join()
    }
    XCTAssertGreaterThanOrEqual(exceptionStack.highWaterBytes(), 64 * 1024)
    XCTAssertLessThan(
      threadStack.highWaterBytes(), 64 * 1024, "the handler's frame is not on the thread's stack")
    XCTAssertTrue(exceptionStack.withinDepthRule())
    XCTAssertFalse(
      exceptionStack.withinDepthRule(of: HostedKernelStack.kernelStackBytes),
      "64 KiB of handler is over the kernel's budget")
  }

  func testTheShadowStackBesideItIsSelectedForTheHandler() throws {
    let machine = try machineWithStacks()
    let exceptionShadow = try XCTUnwrap(machine.exceptionShadowStack(ofCPU: 0))
    XCTAssertTrue(exceptionShadow.isBusy, "it is the CPU's for good")
    let threadShadow = try XCTUnwrap(HostedShadowStack())
    let seen = Recorder<Bool>()
    machine.setInterruptHandler { _ in
      seen.append(machine.activeShadowStack === exceptionShadow)
      XCTAssertNil(machine.shadowCall(0x1000))
      XCTAssertNil(machine.shadowReturn(to: 0x1000))
    }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.selectShadowStack(threadShadow))
      XCTAssertNil(machine.shadowCall(0x2000))
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      XCTAssertTrue(machine.activeShadowStack === threadShadow)
      XCTAssertEqual(threadShadow.depth, 1, "the handler's calls were recorded elsewhere")
      XCTAssertNil(machine.shadowReturn(to: 0x2000))
      XCTAssertTrue(machine.selectShadowStack(nil))
    }
    XCTAssertEqual(seen.values, [true])
    XCTAssertEqual(exceptionShadow.depth, 0)
  }

  func testThreadWorkRunsOffTheExceptionStackWithInterruptsMasked() throws {
    let machine = try machineWithStacks()
    let stack = try XCTUnwrap(machine.exceptionStack(ofCPU: 0))
    let order = Recorder<String>()
    machine.setInterruptHandler { _ in
      order.append("interrupt")
      XCTAssertTrue(machine.requestThreadWork())
      XCTAssertTrue(machine.requestThreadWork(), "one request, however often it is made")
    }
    machine.setThreadWorkHandler { frame in
      order.append("work")
      XCTAssertNil(frame, "an interrupt left no frame")
      XCTAssertFalse(machine.isOnExceptionStack)
      XCTAssertFalse(stack.contains(Self.stackAddress()))
      XCTAssertTrue(machine.interruptsMasked)
      XCTAssertTrue(machine.takeThreadWork())
      XCTAssertFalse(machine.takeThreadWork())
    }
    machine.run(cpu: 0) {
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      order.append("resumed")
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertFalse(machine.threadWorkPending)
      XCTAssertEqual(machine.threadWorkRunCount, 1)
      // Nothing requested, nothing run.
      machine.setInterruptHandler { _ in order.append("quiet interrupt") }
      machine.sendReschedule(to: 0)
      machine.pollInterrupts()
      XCTAssertEqual(machine.threadWorkRunCount, 1)
    }
    XCTAssertEqual(order.values, ["interrupt", "work", "resumed", "quiet interrupt"])
  }

  func testThreadWorkWaitsForCodeThatCanBePreempted() throws {
    let machine = try machineWithStacks(lineCount: 1)
    let order = Recorder<String>()
    machine.setInterruptHandler { interrupt in
      order.append(interrupt.nonMaskable ? "non-maskable" : "ordinary")
      if case .line(let line) = interrupt.source {
        _ = machine.completeLine(line, sequence: interrupt.sequence)
      }
      machine.requestThreadWork()
    }
    machine.setExceptionHandler { _, _, _ in
      order.append("exception")
      machine.requestThreadWork()
    }
    machine.setThreadWorkHandler { frame in
      order.append(frame == nil ? "work" : "work with frame")
      frame?.pointee[1] = 9
      _ = machine.takeThreadWork()
    }
    machine.enableLine(0, target: 0, lineClass: .nonMaskable)
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.interruptsMasked)
      // Kernel code with interrupts masked takes a non-maskable interrupt
      // and an exception: neither exit may run thread work.
      machine.raiseLine(0)
      machine.pollInterrupts()
      XCTAssertTrue(machine.threadWorkPending, "the request stays set")
      var kernel = HostedTrapFrame(origin: .kernel)
      machine.takeException(&kernel, cause: .breakpoint)
      XCTAssertTrue(machine.threadWorkPending)
      XCTAssertEqual(machine.threadWorkRunCount, 0)
      XCTAssertEqual(kernel[1], 0)
      // User code is always preemptible, whatever the frame says of the mask.
      var user = HostedTrapFrame(origin: .user)
      machine.takeException(&user, cause: .systemCall)
      XCTAssertFalse(machine.threadWorkPending)
      XCTAssertEqual(user[1], 9, "thread work has the interrupted frame")
      XCTAssertTrue(machine.interruptsMasked, "the mask of the interrupted code is back")
      // Kernel code with interrupts unmasked is preemptible too.
      machine.restoreInterrupts(0)
      var preemptible = HostedTrapFrame(origin: .kernel)
      machine.takeException(&preemptible, cause: .breakpoint)
      XCTAssertEqual(preemptible[1], 9)
      machine.raiseLine(0)
      machine.pollInterrupts()
      XCTAssertEqual(machine.threadWorkRunCount, 3)
    }
    XCTAssertEqual(
      order.values,
      [
        "non-maskable", "exception", "exception", "work with frame", "exception",
        "work with frame", "non-maskable", "work",
      ])
  }

  func testARequestMadeByANestedHandlerIsServedWhenTheOutermostReturns() throws {
    let machine = try machineWithStacks()
    let order = Recorder<String>()
    machine.setInterruptHandler { _ in
      order.append("nested interrupt")
      machine.requestThreadWork()
    }
    machine.setExceptionHandler { _, _, _ in
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      _ = machine.maskInterrupts()
      XCTAssertTrue(machine.threadWorkPending, "not served on the exception stack")
      order.append("outer returns")
    }
    machine.setThreadWorkHandler { _ in
      order.append("work")
      _ = machine.takeThreadWork()
    }
    machine.run(cpu: 0) {
      var frame = HostedTrapFrame(origin: .user)
      machine.takeException(&frame, cause: .systemCall)
    }
    XCTAssertEqual(order.values, ["nested interrupt", "outer returns", "work"])
  }

  func testNothingSwitchesThreadsOnTheExceptionStack() throws {
    let machine = try machineWithStacks()
    let order = Recorder<String>()
    let holder = Recorder<HostedMachineContext>()
    machine.setInterruptHandler { _ in
      XCTAssertFalse(machine.switchContext(to: holder.values[0]), "the stack is the CPU's")
      XCTAssertEqual(machine.refusedExceptionStackSwitchCount, 1)
      machine.requestThreadWork()
    }
    machine.setThreadWorkHandler { _ in
      guard machine.takeThreadWork() else { return }
      order.append("work switches")
      XCTAssertTrue(machine.switchContext(to: holder.values[0]))
      order.append("work resumed")
    }
    machine.run(cpu: 0) {
      let boot = machine.currentContext!
      let worker = HostedMachineContext(stack: HostedKernelStack()!) {
        order.append("worker")
        XCTAssertFalse(machine.isOnExceptionStack)
        XCTAssertTrue(machine.switchContext(to: boot))
        return boot
      }!
      holder.append(worker)
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      order.append("interrupted code")
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertTrue(machine.switchContext(to: worker))
      worker.join()
    }
    XCTAssertEqual(order.values, ["work switches", "worker", "work resumed", "interrupted code"])
  }

  func testAThreadPreemptedOnOneCPUResumesOnAnother() throws {
    let machine = try machineWithStacks(cpuCount: 2)
    let holder = Recorder<HostedMachineContext>()
    let trace = Recorder<String>()
    machine.setInterruptHandler { interrupt in
      trace.append("interrupt on \(interrupt.cpu)")
      machine.requestThreadWork()
    }
    machine.setThreadWorkHandler { _ in
      guard machine.takeThreadWork() else { return }
      // Preempted: the CPU goes to the context that was waiting for it.
      XCTAssertTrue(machine.switchContext(to: holder.values[0]))
      trace.append("work resumed on \(machine.currentCPU!)")
    }
    let worker = HostedMachineContext(stack: HostedKernelStack()!) {
      machine.sendReschedule(to: 0)
      machine.restoreInterrupts(0)
      trace.append("thread resumed on \(machine.currentCPU!)")
      XCTAssertFalse(machine.interruptsMasked, "it was interrupted with interrupts unmasked")
      XCTAssertFalse(machine.isOnExceptionStack)
      XCTAssertEqual(machine.exceptionStackEntryCount, 0, "the second CPU took nothing")
      return holder.values[1]
    }!
    machine.run(cpu: 0) {
      holder.append(machine.currentContext!)
      XCTAssertTrue(machine.switchContext(to: worker))
      XCTAssertEqual(machine.exceptionStackEntryCount, 1)
      XCTAssertFalse(machine.isOnExceptionStack, "the stack was free when the thread left")
    }
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      holder.append(machine.currentContext!)
      XCTAssertTrue(machine.switchContext(to: worker))
    })
    other.join()
    worker.join()
    XCTAssertEqual(
      trace.values, ["interrupt on 0", "work resumed on 1", "thread resumed on 1"])
  }

  func testEveryCPUHandlesOnItsOwnStackAtOnce() throws {
    let cpuCount = 4
    let machine = try machineWithStacks(cpuCount: cpuCount)
    let wrong = Flag()
    let handled = Flag()
    machine.setInterruptHandler { interrupt in
      let stack = machine.exceptionStack(ofCPU: interrupt.cpu)!
      if !stack.contains(Self.stackAddress()) { wrong.add() }
      handled.add()
    }
    let threads = (0..<cpuCount).compactMap { cpu in
      machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        for _ in 0..<2_000 {
          machine.sendReschedule(to: cpu)
          machine.pollInterrupts()
        }
      }
    }
    XCTAssertEqual(threads.count, cpuCount)
    for thread in threads { thread.join() }
    XCTAssertEqual(wrong.total, 0)
    XCTAssertEqual(handled.total, UInt64(cpuCount * 2_000))
  }
}
