import Testing

@testable import TarwinArchX64

@Test func amdViSupportedControlImageRewritesOnlyManagedArchitecturalBits() {
  let firmwareLeftovers = UInt64(1) | (UInt64(1) << 2) | (UInt64(1) << 13)
    | (UInt64(1) << 45) | (UInt64(1) << 50)
  let preserved = firmwareLeftovers | (UInt64(1) << 8)
  guard let control = X64AmdViControl.supportedRunningImage(
    preserving: preserved,
    invalidationTimeout: .oneSecond,
    eventInterrupt: true,
    completionWaitInterrupt: true,
    pageRequestService: true,
    guestTranslation: true,
    x2APICInterruptRemapping: true,
    enhancedPageRequests: true)
  else {
    Issue.record("a coherent supported control profile was rejected")
    return
  }

  #expect(control.rawValue == 0x0004_2000_0003_f19c)
  #expect(!control.unitEnabled)
  #expect(control.eventLogEnabled)
  #expect(control.commandBufferEnabled)
  #expect(control.pageRequestLogEnabled)
  #expect(control.pageRequestInterruptEnabled)
  #expect(control.pageRequestsEnabled)
  #expect(control.guestTranslationEnabled)
  #expect(control.guestAPICFormatEnabled)
  #expect(control.x2APICInterruptsEnabled)
  #expect(control.eventInterruptEnabled)
  #expect(control.completionWaitInterruptEnabled)
  #expect(control.enhancedPageRequestHandlingEnabled)
  #expect(control.invalidationTimeout == .oneSecond)
  #expect(control.rawValue & (UInt64(1) << 8) != 0)

  let enabled = control.withUnitEnabled()
  #expect(enabled.unitEnabled)
  #expect(enabled.rawValue == control.rawValue | 1)
  #expect(enabled.eventLogEnabled)
  #expect(!control.interruptTables2KModeEnabled)
}

@Test func amdViControlSelects2KInterruptTablesOnlyAsExactArchitecturalMode() {
  guard let control = X64AmdViControl.supportedRunningImage(
    preserving: 0,
    invalidationTimeout: .oneSecond,
    eventInterrupt: false,
    completionWaitInterrupt: false,
    pageRequestService: false,
    guestTranslation: false,
    x2APICInterruptRemapping: true,
    enhancedPageRequests: false,
    interruptTables2K: true)
  else {
    Issue.record("supported 2K interrupt-table control image was rejected")
    return
  }
  #expect(control.interruptTables2KModeEnabled)
  #expect(control.rawValue & X64AmdViControl.interruptTableModeMask
    == X64AmdViControl.interruptTables2KMode)
  #expect(
    !X64AmdViControl(
      rawValue: control.rawValue & ~X64AmdViControl.interruptTableModeMask
        | (UInt64(2) << 43)).interruptTables2KModeEnabled)
  #expect(
    !X64AmdViControl(
      rawValue: control.rawValue & ~X64AmdViControl.interruptTableModeMask
        | (UInt64(3) << 43)).interruptTables2KModeEnabled)
}

@Test func amdViControlLogTransitionsAreExactAndReversible() {
  guard let control = X64AmdViControl.supportedRunningImage(
    preserving: (UInt64(1) << 10),
    invalidationTimeout: .tenSeconds,
    eventInterrupt: false,
    completionWaitInterrupt: false,
    pageRequestService: true,
    guestTranslation: false,
    x2APICInterruptRemapping: false,
    enhancedPageRequests: true)
  else { return }

  let stoppedCommands = control.withCommandBufferEnabled(false)
  #expect(!stoppedCommands.commandBufferEnabled)
  #expect(stoppedCommands.rawValue == control.rawValue & ~(UInt64(1) << 12))
  #expect(stoppedCommands.withCommandBufferEnabled(true) == control)

  let stoppedEvents = control.withEventLogEnabled(false)
  #expect(!stoppedEvents.eventLogEnabled)
  #expect(stoppedEvents.rawValue == control.rawValue & ~(UInt64(1) << 2))
  #expect(stoppedEvents.withEventLogEnabled(true) == control)

  let eventInterruptOnly = control.withEventLogEnabled(false).withEventInterruptEnabled(true)
  #expect(!eventInterruptOnly.eventLogEnabled)
  #expect(eventInterruptOnly.eventInterruptEnabled)
  #expect(control.withEventInterruptEnabled(false).rawValue == control.rawValue & ~(UInt64(1) << 3))

  let stoppedRequests = control.withPageRequestLogEnabled(false)
  #expect(!stoppedRequests.pageRequestLogEnabled)
  #expect(stoppedRequests.rawValue == control.rawValue & ~(UInt64(1) << 13))
  #expect(stoppedRequests.withPageRequestLogEnabled(true) == control)

  let pageInterruptOnly = control.withPageRequestLogEnabled(false)
    .withPageRequestInterruptEnabled(true)
  #expect(!pageInterruptOnly.pageRequestLogEnabled)
  #expect(pageInterruptOnly.pageRequestInterruptEnabled)
  #expect(
    control.withPageRequestInterruptEnabled(false).rawValue
      == control.rawValue & ~(UInt64(1) << 14))

  #expect(
    X64AmdViControl.supportedRunningImage(
      preserving: 0,
      invalidationTimeout: .oneSecond,
      eventInterrupt: false,
      completionWaitInterrupt: false,
      pageRequestService: false,
      guestTranslation: false,
      x2APICInterruptRemapping: false,
      enhancedPageRequests: true) == nil)
  #expect(
    X64AmdViControl.supportedRunningImage(
      preserving: UInt64(1) << 63,
      invalidationTimeout: .oneSecond,
      eventInterrupt: false,
      completionWaitInterrupt: false,
      pageRequestService: false,
      guestTranslation: false,
      x2APICInterruptRemapping: false,
      enhancedPageRequests: false) == nil)
}

@Test func amdViInvalidationTimeoutRoundTripsEveryArchitecturalValue() {
  let values: [X64AmdViInvalidationTimeout] = [
    .none, .oneMillisecond, .tenMilliseconds, .oneHundredMilliseconds,
    .oneSecond, .tenSeconds, .oneHundredSeconds,
  ]
  for value in values {
    let control = X64AmdViControl(rawValue: UInt64(value.rawValue) << 5)
    #expect(control.invalidationTimeout == value)
  }
  #expect(X64AmdViControl(rawValue: UInt64(7) << 5).invalidationTimeout == nil)
}

@Test func amdViStatusDecodesMachineEvidenceAndClearValuesAreSelective() {
  let status = X64AmdViStatus(rawValue: 0x7ff)
  #expect(status.eventOverflow)
  #expect(status.eventInterrupt)
  #expect(status.completionWaitInterrupt)
  #expect(status.eventLogIsRunning)
  #expect(status.commandBufferIsRunning)
  #expect(status.pageRequestOverflowed)
  #expect(status.pageRequestInterrupt)
  #expect(status.pageRequestLogRunning)
  #expect(status.guestAPICLogIsRunning)
  #expect(status.guestAPICLogOverflowed)
  #expect(status.guestAPICLogInterrupt)
  #expect(status.running(pageRequestService: true))

  #expect(!X64AmdViStatus(rawValue: 0x8f).running(pageRequestService: true))
  #expect(X64AmdViStatus(rawValue: 0x1f).running(pageRequestService: false))
  #expect(X64AmdViStatus.clearEventOverflow.rawValue & ~UInt64(1) == 0)
  #expect(X64AmdViStatus.clearEventInterrupt.rawValue & ~(UInt64(1) << 1) == 0)
  #expect(
    X64AmdViStatus.clearCompletionWaitInterrupt.rawValue & ~(UInt64(1) << 2) == 0)
  #expect(X64AmdViStatus.clearPageRequestOverflow.rawValue & ~(UInt64(1) << 5) == 0)
  #expect(X64AmdViStatus.clearPageRequestInterrupt.rawValue & ~(UInt64(1) << 6) == 0)
}
