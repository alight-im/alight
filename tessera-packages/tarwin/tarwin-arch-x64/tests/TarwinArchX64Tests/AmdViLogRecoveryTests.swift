import Foundation
import Testing

@testable import TarwinArchX64

private func recoveryControl(pageRequests: Bool) -> X64AmdViControl? {
  X64AmdViControl.supportedRunningImage(
    preserving: 0,
    invalidationTimeout: .oneSecond,
    eventInterrupt: true,
    completionWaitInterrupt: false,
    pageRequestService: pageRequests,
    guestTranslation: false,
    x2APICInterruptRemapping: false,
    enhancedPageRequests: pageRequests)?.withUnitEnabled()
}

@Test func amdViEventOverflowRecoveryOrdersStopAcknowledgeInterruptAndRestart() {
  guard let control = recoveryControl(pageRequests: false),
    let plan = X64AmdViLogRecoveryPlan(
      log: .event,
      control: control,
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.eventLogOverflow))
  else {
    Issue.record("valid event-overflow evidence did not admit recovery")
    return
  }

  #expect(plan.operation(at: -1) == nil)
  #expect(plan.operation(at: X64AmdViLogRecoveryPlan.operationCount) == nil)
  #expect(
    plan.operation(at: 0)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status,
        kind: .pollStatusClear(X64AmdViStatus.eventLogRunning)))

  let stopped = control.withEventInterruptEnabled(false).withEventLogEnabled(false)
  #expect(!stopped.eventLogEnabled && !stopped.eventInterruptEnabled)
  #expect(
    plan.operation(at: 1)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .writeControl(stopped.rawValue)))
  #expect(
    plan.operation(at: 2)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .verifyControl(stopped.rawValue)))
  #expect(
    plan.operation(at: 3)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status,
        kind: .acknowledgeStatus(X64AmdViStatus.eventLogOverflow)))
  #expect(
    plan.operation(at: 4)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status,
        kind: .requireStatusClear(X64AmdViStatus.eventLogOverflow)))

  let interruptOnly = stopped.withEventInterruptEnabled(true)
  #expect(!interruptOnly.eventLogEnabled && interruptOnly.eventInterruptEnabled)
  #expect(
    plan.operation(at: 5)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .writeControl(interruptOnly.rawValue)))
  #expect(
    plan.operation(at: 6)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .verifyControl(interruptOnly.rawValue)))
  #expect(
    plan.operation(at: 7)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .writeControl(control.rawValue)))
  #expect(
    plan.operation(at: 8)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.control, kind: .verifyControl(control.rawValue)))
  #expect(
    plan.operation(at: 9)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status,
        kind: .pollStatusSet(X64AmdViStatus.eventLogRunning)))
}

@Test func amdViPageRequestOverflowRecoveryUsesIndependentStatusAndControlBits() {
  guard let control = recoveryControl(pageRequests: true),
    let plan = X64AmdViLogRecoveryPlan(
      log: .pageRequest,
      control: control,
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.pageRequestOverflow))
  else {
    Issue.record("valid enhanced-PPR overflow evidence did not admit recovery")
    return
  }
  #expect(plan.overflowStatusBit == X64AmdViStatus.pageRequestOverflow)
  #expect(plan.runningStatusBit == X64AmdViStatus.pageRequestsRunning)
  #expect(plan.stoppedControl.pageRequestsEnabled)
  #expect(!plan.stoppedControl.pageRequestLogEnabled)
  #expect(!plan.stoppedControl.pageRequestInterruptEnabled)
  #expect(plan.interruptOnlyControl.pageRequestInterruptEnabled)
  #expect(!plan.interruptOnlyControl.pageRequestLogEnabled)
  #expect(plan.control == control)
  #expect(
    plan.operation(at: 9)
      == X64AmdViLogRecoveryOperation(
        register: X64AmdViRegister.status,
        kind: .pollStatusSet(X64AmdViStatus.pageRequestsRunning)))
}

@Test func amdViLogRecoveryRefusesAbsentOverflowRunningLogOrIncoherentControl() {
  guard let control = recoveryControl(pageRequests: false) else { return }
  #expect(
    X64AmdViLogRecoveryPlan(log: .event, control: control, initialStatus: X64AmdViStatus(rawValue: 0))
      == nil)
  #expect(
    X64AmdViLogRecoveryPlan(
      log: .event,
      control: control,
      initialStatus: X64AmdViStatus(
        rawValue: X64AmdViStatus.eventLogOverflow | X64AmdViStatus.eventLogRunning)) == nil)

  let withoutInterrupt = control.withEventInterruptEnabled(false)
  #expect(
    X64AmdViLogRecoveryPlan(
      log: .event,
      control: withoutInterrupt,
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.eventLogOverflow)) == nil)
  let withoutUnit = X64AmdViControl(rawValue: control.rawValue & ~X64AmdViControl.unitEnable)
  #expect(
    X64AmdViLogRecoveryPlan(
      log: .event,
      control: withoutUnit,
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.eventLogOverflow)) == nil)

  guard let pageControl = recoveryControl(pageRequests: true) else { return }
  #expect(
    X64AmdViLogRecoveryPlan(
      log: .pageRequest,
      control: pageControl.withPageRequestInterruptEnabled(false),
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.pageRequestOverflow)) == nil)
}

@Test func amdViLogRecoveryOperationLookupCostDoesNotGrowWithHistory() {
  guard let control = recoveryControl(pageRequests: false),
    let plan = X64AmdViLogRecoveryPlan(
      log: .event,
      control: control,
      initialStatus: X64AmdViStatus(rawValue: X64AmdViStatus.eventLogOverflow))
  else { return }
  func lookups(_ count: Int) {
    var checksum = UInt64(0)
    for index in 0..<count {
      if let operation = plan.operation(at: index % X64AmdViLogRecoveryPlan.operationCount) {
        checksum &+= UInt64(operation.register)
      }
    }
    #expect(checksum != 0)
  }

  lookups(4096)
  let early = ContinuousClock().measure { lookups(2048) }
  lookups(131072)
  let late = ContinuousClock().measure { lookups(2048) }
  #expect(late < early * 8 + .milliseconds(5))
}
