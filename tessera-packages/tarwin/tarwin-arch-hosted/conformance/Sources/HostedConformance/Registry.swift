// The registry: every case the hosted execution implements, keyed by its
// acceptance-catalog key and grouped by the section 34.1 suite it belongs
// to. `--list` emits this wiring machine-readably; the runner executes it.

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
      name: "time",
      cases: timeCases()),
  ]
}

/// All cases in execution order, each with its suite.
public func allHostedCases() -> [HostedCase] {
  hostedSuites().flatMap(\.cases)
}
