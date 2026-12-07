// The registry: every case the hosted execution implements. Acceptance cases
// use their exact catalog keys; supplemental hosted development evidence uses
// a `hosted.` key so it can never be mistaken for one. `--list` emits this
// wiring machine-readably; the runner executes it.

/// One suite's wiring row: the suite name, its cases in execution order.
public struct HostedSuite: Sendable {
  public let name: String
  public let cases: [HostedCase]

  public init(name: String, cases: [HostedCase]) {
    self.name = name
    self.cases = cases
  }
}

/// Every implemented suite, in catalog order. A case appears exactly once;
/// the registry is the wiring truth `--list` reports and the runner runs.
public func hostedSuites() -> [HostedSuite] {
  [
    HostedSuite(
      name: HostedSuiteName.objectsIPC,
      cases: [
        makeObjectPopulationCase(),
        makeHandleLifetimeCase(),
        makeChannelMessageCase(),
        makePortCompletionCase(),
        makeRingSemanticsCase(),
        makeSynchronousCallCase(),
        makeChannelCompletionCase(),
        makeChannelPeerDeathCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.systemCalls,
      cases: [
        makeSystemCallDispatchCase(),
        makeUserCopyCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.scheduling,
      cases: schedulingCases()),
    HostedSuite(
      name: HostedSuiteName.memory,
      cases: memoryCases()),
    HostedSuite(
      name: "time",
      cases: timeCases()),
    HostedSuite(
      name: HostedSuiteName.allocator,
      cases: allocatorCases()),
    HostedSuite(
      name: HostedSuiteName.loader,
      cases: [
        makeLoaderRelocationsCase(), makeLoaderImageIntegrityCase(),
        makeLoaderPageIntegrityCase(), makeLoaderExpiryRevocationCase(),
        makeLoaderTrainTargetCase(), makeLoaderTrustStateCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.synchronization,
      cases: synchronizationCases()),
    HostedSuite(
      name: HostedSuiteName.security,
      cases: securityCases()),
    HostedSuite(
      name: HostedSuiteName.power,
      cases: powerCases()),
    HostedSuite(
      name: HostedSuiteName.bootUpdate,
      cases: bootUpdateCases() + [
        makeBootRecoveryCase(), makeBootSoftRebootCase(), makeBootLiveUpdateCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.devices,
      cases: deviceCases()),
    HostedSuite(
      name: HostedSuiteName.gpu,
      cases: [makeGpuMemoryChargingCase()]),
    HostedSuite(
      name: HostedSuiteName.hypervisor,
      cases: [
        makeHypervisorAccessCase(), makeHypervisorCreatorThreadCase(),
        makeHypervisorMapProtectUnmapCase(), makeHypervisorDirtyLogCase(),
        makeHypervisorCancelRunningCase(), makeHypervisorIdleInterruptCase(),
        makeHypervisorInterruptInjectionCase(),
        makeHypervisorExitMMIOCase(), makeHypervisorExitHypercallCase(),
        makeHypervisorExitSystemRegisterCase(), makeHypervisorExitWaitCase(),
        makeHypervisorExitExceptionCase(), makeHypervisorExitDebugCase(),
        makeHypervisorExitShutdownResetCase(), makeHypervisorExitPortIOCase(),
        makeHypervisorTimerOffsetCase(), makeHypervisorTscOffsetScaleCase(),
        makeHypervisorRemoteShootdownCase(), makeHypervisorInterruptRoutingCase(),
        makeHypervisorGuestPvClockCase(), makeHypervisorGuestStealTimeCase(),
        makeHypervisorGuestSpinYieldCase(), makeHypervisorGuestDetectCase(),
        makeHypervisorNestedVirtualizationCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.probes,
      cases: probeConformanceCases()),
    HostedSuite(
      name: HostedSuiteName.limits,
      cases: [
        makeCPULimitCase(), makePhysicalMemoryLimitCase(), makeNumaNodeLimitCase(),
        makeProcessLimitCase(), makeThreadDefaultLimitCase(), makeThreadPolicyLimitCase(),
        makeHandleDefaultLimitCase(), makeHandlePolicyLimitCase(),
        makeChannelByteLimitCase(), makeChannelHandleLimitCase(),
        makeChannelQueueDefaultLimitCase(), makeChannelQueueOptionLimitCase(),
        makePortPacketLimitCase(), makeRingEntryLimitCase(), makeMappingsLimitCase(),
        makeMemoryObjectBytesLimitCase(), makeTimerLimitCase(),
        makeVirtualMachineLimitCase(), makeVirtualCPULimitCase(),
        makeProbeInstructionsLimitCase(), makeProbeMapEntriesLimitCase(),
      ]),
    HostedSuite(
      name: HostedSuiteName.trace,
      cases: [
        makeLogFilterRingCase(), makePerCPUEventsCase(), makeUserRingCase(),
        makeTraceMonotonicCase(), makeTraceCountersOwnershipCase(),
        makeTraceCounterCallchainsCase(),
        makeDebugDumpCase(),
        makePanicWarmResetCase(), makeHostedPanicPlatformCase(),
        makeHostedDebugImageCase(),
      ]),
  ]
}

/// All cases in execution order, each with its suite.
public func allHostedCases() -> [HostedCase] {
  hostedSuites().flatMap(\.cases)
}
