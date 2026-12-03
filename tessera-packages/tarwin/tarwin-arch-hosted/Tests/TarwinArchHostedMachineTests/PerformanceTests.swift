import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class PerformanceTests: XCTestCase {
  private let userWork = HostedExecution(instructions: 100, cycles: 250, branches: 20)

  func testACounterCountsItsEventInTheModesItWasProgrammedFor() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      let instructions = machine.programPerformanceCounter(.instructions)!
      let userCycles = machine.programPerformanceCounter(.cycles, kernel: false)!
      let kernelBranches = machine.programPerformanceCounter(.branches, user: false)!
      XCTAssertNil(machine.programPerformanceCounter(.cycles, user: false, kernel: false))
      XCTAssertEqual(machine.readPerformanceCounter(instructions), 0)
      machine.execute(userWork, origin: .user)
      machine.execute(HostedExecution(instructions: 7, cycles: 9, branches: 3), origin: .kernel)
      XCTAssertEqual(machine.readPerformanceCounter(instructions), 107)
      XCTAssertEqual(machine.readPerformanceCounter(userCycles), 250)
      XCTAssertEqual(machine.readPerformanceCounter(kernelBranches), 3)
      // Releasing reports the final count once.
      XCTAssertEqual(machine.releasePerformanceCounter(instructions), 107)
      XCTAssertNil(machine.releasePerformanceCounter(instructions))
      XCTAssertNil(machine.readPerformanceCounter(instructions))
    }
  }

  func testAStoppedCounterKeepsItsCountAndAStaleOneNamesNothing() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      let counter = machine.programPerformanceCounter(.instructions)!
      machine.execute(userWork, origin: .user)
      // Switched out: another thread's execution is not counted.
      XCTAssertTrue(machine.setPerformanceCounter(counter, enabled: false))
      machine.execute(userWork, origin: .user)
      XCTAssertEqual(machine.readPerformanceCounter(counter), 100)
      XCTAssertTrue(machine.setPerformanceCounter(counter, enabled: true))
      machine.execute(userWork, origin: .user)
      XCTAssertEqual(machine.releasePerformanceCounter(counter), 200)
      // The same place programmed again is another counter.
      let next = machine.programPerformanceCounter(.instructions)!
      XCTAssertNotEqual(next, counter)
      XCTAssertNil(machine.readPerformanceCounter(counter))
      XCTAssertFalse(machine.setPerformanceCounter(counter, enabled: false))
      machine.execute(userWork, origin: .user)
      XCTAssertEqual(machine.readPerformanceCounter(next), 100)
    }
  }

  func testEveryCounterCanBeInUseAndNoMore() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      var held: [HostedPerformanceCounter] = []
      while let counter = machine.programPerformanceCounter(.cycles) { held.append(counter) }
      XCTAssertFalse(held.isEmpty)
      XCTAssertEqual(Set(held).count, held.count)
      XCTAssertEqual(machine.performanceCountersInUse, held.count)
      XCTAssertNotNil(machine.releasePerformanceCounter(held.removeFirst()))
      XCTAssertNotNil(machine.programPerformanceCounter(.cycles))
      XCTAssertNil(machine.programPerformanceCounter(.cycles))
    }
  }

  func testCountersBelongToTheirCPUAndDoNotOutliveIt() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertNil(machine.programPerformanceCounter(.cycles), "no CPU, no counter")
    let first = try XCTUnwrap(machine.run(cpu: 0) { machine.programPerformanceCounter(.instructions) } ?? nil)
    machine.run(cpu: 1) {
      XCTAssertNil(machine.readPerformanceCounter(first))
      let own = machine.programPerformanceCounter(.instructions)!
      machine.execute(userWork, origin: .user)
      XCTAssertEqual(machine.readPerformanceCounter(own), 100)
    }
    // CPU 0 went offline in between: its counter state is gone.
    machine.run(cpu: 0) {
      XCTAssertNil(machine.readPerformanceCounter(first))
      XCTAssertEqual(machine.performanceCountersInUse, 0)
    }
    let raw = try XCTUnwrap(HostedPerformanceCounter(rawValue: first.rawValue))
    XCTAssertEqual(raw, first)
    XCTAssertNil(HostedPerformanceCounter(rawValue: 0))
  }

  func testASamplingCounterInterruptsEachPeriodEvenWhileInterruptsAreMasked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let samples = Recorder<HostedPerformanceOverflow>()
    let interrupts = Recorder<HostedInterrupt>()
    machine.setInterruptHandler { interrupt in
      interrupts.append(interrupt)
      while let overflow = machine.takePerformanceOverflow() { samples.append(overflow) }
    }
    machine.run(cpu: 0) {
      let token = machine.maskInterrupts()
      let counter = machine.programPerformanceCounter(.instructions, overflowEvery: 250)!
      machine.execute(userWork, origin: .user)
      machine.execute(userWork, origin: .user)
      XCTAssertEqual(samples.count, 0, "200 of 250")
      machine.execute(userWork, origin: .kernel)
      XCTAssertEqual(
        samples.values, [HostedPerformanceOverflow(counter: counter, periods: 1, origin: .kernel)])
      XCTAssertEqual(interrupts.values.map(\.source), [.performance])
      XCTAssertEqual(interrupts.values.first?.nonMaskable, true)
      // 50 into the next period; one stretch spanning three more.
      machine.execute(HostedExecution(instructions: 700), origin: .user)
      XCTAssertEqual(samples.values.last, HostedPerformanceOverflow(counter: counter, periods: 3, origin: .user))
      XCTAssertEqual(interrupts.count, 2)
      // The count itself is not reset by sampling.
      XCTAssertEqual(machine.readPerformanceCounter(counter), 1000)
      XCTAssertNil(machine.takePerformanceOverflow())
      machine.restoreInterrupts(token)
    }
  }

  func testAnOverflowInsideTheProfilingHandlerIsTakenAfterItReturns() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let inside = Flag()
    let entries = Recorder<Bool>()
    machine.setInterruptHandler { _ in
      entries.append(inside.isSet)
      while machine.takePerformanceOverflow() != nil {}
      // The handler's own execution is counted too, and overflows once.
      if entries.count == 1 {
        inside.set()
        machine.execute(HostedExecution(cycles: 10), origin: .kernel)
        XCTAssertEqual(entries.count, 1, "the profiling interrupt nested")
      }
    }
    machine.run(cpu: 0) {
      let counter = machine.programPerformanceCounter(.cycles, overflowEvery: 10)!
      machine.execute(HostedExecution(cycles: 10), origin: .user)
      XCTAssertEqual(entries.count, 2)
      XCTAssertEqual(machine.readPerformanceCounter(counter), 20)
    }
  }

  func testAReleasedCountersOverflowIsNeverDelivered() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let entries = Recorder<HostedPerformanceOverflow?>()
    machine.setInterruptHandler { _ in
      entries.append(machine.takePerformanceOverflow())
      guard entries.count == 1, let counter = entries.values[0]?.counter else { return }
      // Overflow again inside the handler, where it must wait, then
      // release the counter before the handler returns.
      machine.execute(HostedExecution(cycles: 10), origin: .kernel)
      XCTAssertEqual(machine.releasePerformanceCounter(counter), 20)
    }
    machine.run(cpu: 0) {
      _ = machine.programPerformanceCounter(.cycles, overflowEvery: 10)
      machine.execute(HostedExecution(cycles: 10), origin: .user)
      machine.execute(HostedExecution(cycles: 100), origin: .user)
      machine.pollInterrupts()
      XCTAssertEqual(entries.count, 1)
      XCTAssertNil(machine.takePerformanceOverflow())
    }
  }

  func testACounterSaturatesInsteadOfWrapping() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      let counter = machine.programPerformanceCounter(.cycles)!
      machine.execute(HostedExecution(cycles: .max - 1), origin: .user)
      machine.execute(HostedExecution(cycles: 5), origin: .user)
      XCTAssertEqual(machine.readPerformanceCounter(counter), .max)
    }
  }
}
