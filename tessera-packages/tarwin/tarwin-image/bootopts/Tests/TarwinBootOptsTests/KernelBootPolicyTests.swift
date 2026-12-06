import TarwinBootOpts
import TarwinSecurity
import Testing

@Suite struct KernelBootPolicyTests {
  @Test func slotDecodingIsTheClosedAppendixAInventory() {
    #expect(KernelBootedSlot(wireValue: 0) == .a)
    #expect(KernelBootedSlot(wireValue: 1) == .b)
    #expect(KernelBootedSlot(wireValue: 2) == .recovery)
    for value in UInt8(3)...UInt8(255) {
      #expect(KernelBootedSlot(wireValue: value) == nil)
    }
  }

  @Test func policySeparatesBootChainFactsFromKernelBehavior() throws {
    let security = BootSecurityState(
      secureBoot: true, debugImage: true, developerMode: false,
      installationKind: .certified, softReboot: false)
    let options = KernelBootOptions(
      suppressBootSplash: true, suppressEarlyConsole: false, keepEarlyConsole: true,
      verboseBootstrapLog: true, extendedStartupChecks: true)
    let policy = try #require(
      KernelBootPolicy(slot: .recovery, security: security, options: options))

    #expect(policy.recoveryBoot)
    #expect(policy.security == security)
    #expect(policy.options == options)
    #expect(policy.bootSplashSuppressed)
    #expect(policy.earlyConsoleInitiallyPresent)
    #expect(policy.earlyConsoleRetainedAfterDisplayHandoff)
    #expect(policy.verboseBootstrapLog)
    #expect(policy.extendedStartupChecks)
  }

  @Test func suppressionWinsBecauseNoConsoleExistsToKeep() throws {
    let security = BootSecurityState(
      secureBoot: true, debugImage: true, developerMode: false,
      installationKind: .certified, softReboot: false)
    let options = KernelBootOptions(
      suppressBootSplash: false, suppressEarlyConsole: true, keepEarlyConsole: true,
      verboseBootstrapLog: false, extendedStartupChecks: false)
    let policy = try #require(KernelBootPolicy(slot: .a, security: security, options: options))

    #expect(!policy.earlyConsoleInitiallyPresent)
    #expect(!policy.earlyConsoleRetainedAfterDisplayHandoff)
  }

  @Test func nonDebugSecurityNeverCreatesTheDebugEarlyConsole() throws {
    let security = BootSecurityState(
      secureBoot: true, debugImage: false, developerMode: false,
      installationKind: .certified, softReboot: true)
    let policy = try #require(KernelBootPolicy(slot: .b, security: security, options: .none))

    #expect(!policy.earlyConsoleInitiallyPresent)
    #expect(!policy.earlyConsoleRetainedAfterDisplayHandoff)
    #expect(policy.security.softReboot)
  }

  @Test func disclosureOptionsCannotBeComposedOntoANonDebugState() {
    let security = BootSecurityState(
      secureBoot: true, debugImage: false, developerMode: false,
      installationKind: .certified, softReboot: false)
    for keep in [false, true] {
      for verbose in [false, true] {
        let options = KernelBootOptions(
          suppressBootSplash: false, suppressEarlyConsole: false, keepEarlyConsole: keep,
          verboseBootstrapLog: verbose, extendedStartupChecks: false)
        #expect(
          (KernelBootPolicy(slot: .a, security: security, options: options) == nil)
            == (keep || verbose))
      }
    }
  }
}
