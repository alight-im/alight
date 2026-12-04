import KCore
import TarwinArchHostedMachine
import TarwinSched
import XCTest

@testable import TarwinArchHostedSched

/// The accounting side a kernel composition supplies (a monitor and a
/// window ledger); the clock is the machine's own counter.
private final class AccountingState {
  var monitor = PreemptionBudgetMonitor()
  var windows: [PreemptionWindow] = []
}

private struct MachineAccounting: PreemptionAccounting {
  let machine: HostedMachine
  let state: AccountingState

  func now() -> UInt64 { machine.counter() }
  func withMonitor<Result>(_ body: (inout PreemptionBudgetMonitor) -> Result) -> Result {
    XCTAssertTrue(machine.interruptsMasked, "the monitor is touched with interrupts masked")
    return body(&state.monitor)
  }
  func closed(_ window: PreemptionWindow) { state.windows.append(window) }
}

// The composition's one line, as in a kernel: the accounted mask is the
// mask kcore's interrupt-masking locks are built with.
extension PreemptionAccountedMask: KernelInterruptMask {}

/// Section 12.9 on the hosted machine: the accounted mask is the machine's
//  real interrupt mask, so a lock hold is a measured window in which the
//  CPU genuinely cannot take an ordinary interrupt, on the machine counter.
final class PreemptionPortTests: XCTestCase {
  func testALockHoldIsAMeasuredWindowWithInterruptsReallyMasked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 10_000)))
    let state = AccountingState()
    let accounted = PreemptionAccountedMask(
      base: HostedInterruptMask(machine: machine),
      accounting: MachineAccounting(machine: machine, state: state))
    let lock = InterruptMaskingSpinLock(mask: accounted)
    machine.run(cpu: 0) {
      // A CPU comes online with ordinary interrupts masked, as the kernel
      // entry state requires; enabling them is the kernel's first act.
      machine.restoreInterrupts(0)
      XCTAssertFalse(machine.interruptsMasked)
      machine.advanceCounter(by: 100)
      let token = lock.lock(pause: {})
      XCTAssertTrue(machine.interruptsMasked, "the lock holds the machine's own mask")
      machine.advanceCounter(by: 400)
      lock.unlock(token)
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertEqual(state.windows.count, 1)
      XCTAssertEqual(state.windows[0].enteredAt, 10_100)
      XCTAssertEqual(state.windows[0].exitedAt, 10_500)
      XCTAssertEqual(state.windows[0].status, .withinBudget)
    }
  }

  func testNestedHoldsAreOneWindowAndTheMaskFollowsTheMachine() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 10_000)))
    let state = AccountingState()
    let accounted = PreemptionAccountedMask(
      base: HostedInterruptMask(machine: machine),
      accounting: MachineAccounting(machine: machine, state: state))
    let outer = InterruptMaskingSpinLock(mask: accounted)
    let inner = InterruptMaskingSpinLock(mask: accounted)
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      let outerToken = outer.lock(pause: {})
      machine.advanceCounter(by: 100)
      inner.withCritical(pause: {}) {
        XCTAssertTrue(machine.interruptsMasked)
        machine.advanceCounter(by: 50)
      }
      XCTAssertTrue(machine.interruptsMasked, "the outer hold still masks")
      XCTAssertTrue(state.windows.isEmpty, "nested holds close no window of their own")
      machine.advanceCounter(by: 50)
      outer.unlock(outerToken)
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertEqual(state.windows.map(\.length), [200])
    }
  }
}
