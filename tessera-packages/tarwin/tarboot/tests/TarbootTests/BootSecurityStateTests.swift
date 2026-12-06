import Tarboot
import Testing

private func policyConfig(
  _ text: String, signer: BootSignerClass?
) -> BootConfiguration? {
  Array(text.utf8).withUnsafeBytes {
    parseBootConfiguration(
      $0, allowedKernelOptions: allowedBootKernelOptions(signer: signer),
      flagBit: { bootFlagBit($0, signer: signer) })
  }
}

@Suite struct BootSecurityStateTests {
  @Test func train26111AssignsCommandOptionBitsZeroThroughFour() {
    // The mirror of tarwin-image/bootopts (decision BO-095): exact bit
    // numbers and the assignment mask a signature can never exceed.
    #expect(BootCommandOptionBit.suppressBootSplash.rawValue == 0)
    #expect(BootCommandOptionBit.suppressEarlyConsole.rawValue == 1)
    #expect(BootCommandOptionBit.keepEarlyConsole.rawValue == 2)
    #expect(BootCommandOptionBit.verboseBootstrapLog.rawValue == 3)
    #expect(BootCommandOptionBit.extendedStartupChecks.rawValue == 4)
    #expect(bootCommandOptionAssignmentMask == 0x1f)
    #expect(bootCommandOptionDebugOnlyMask == 0x0c)
  }

  @Test func debugOnlyOptionsRequireTheDebugImageFlag() {
    let keep = UInt64(1) << BootCommandOptionBit.keepEarlyConsole.rawValue
    let verbose = UInt64(1) << BootCommandOptionBit.verboseBootstrapLog.rawValue
    let ordinary = (UInt64(1) << BootCommandOptionBit.suppressBootSplash.rawValue)
      | (UInt64(1) << BootCommandOptionBit.suppressEarlyConsole.rawValue)
      | (UInt64(1) << BootCommandOptionBit.extendedStartupChecks.rawValue)

    #expect(!validBootCommandOptionSecurityRelation(flags: 0, kernelOptions: keep))
    #expect(!validBootCommandOptionSecurityRelation(flags: 0, kernelOptions: verbose))
    #expect(!validBootCommandOptionSecurityRelation(flags: 0, kernelOptions: keep | verbose))
    #expect(validBootCommandOptionSecurityRelation(flags: 0, kernelOptions: ordinary))
    #expect(
      validBootCommandOptionSecurityRelation(
        flags: debugImageBootFlag, kernelOptions: bootCommandOptionAssignmentMask))
  }

  @Test func bootSetSigningClassesAllowEveryAssignedOption() {
    #expect(allowedBootKernelOptions(signer: .tesseraRelease) == bootCommandOptionAssignmentMask)
    #expect(allowedBootKernelOptions(signer: .userPlatform) == bootCommandOptionAssignmentMask)
    #expect(allowedBootKernelOptions(signer: .device) == 0)
    #expect(allowedBootKernelOptions(signer: .developer) == 0)
    #expect(allowedBootKernelOptions(signer: nil) == 0)
  }

  @Test func releaseSignerAdmitsAConfigurationNamingAssignedOptions() {
    let parsed = policyConfig(
      "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,2,3,4],\"securityVersion\":1,\"slot\":\"A\"}",
      signer: .tesseraRelease)
    #expect(parsed?.kernelOptions == bootCommandOptionAssignmentMask)
    #expect(parsed?.flags == debugImageBootFlag)
  }

  @Test func noSignatureAdmitsAnUnassignedOptionBit() {
    let text = "{\"flags\":[],\"kernelOptions\":[5],\"securityVersion\":1,\"slot\":\"A\"}"
    #expect(policyConfig(text, signer: .tesseraRelease) == nil)
    #expect(policyConfig(text, signer: .userPlatform) == nil)
    let high = "{\"flags\":[],\"kernelOptions\":[63],\"securityVersion\":1,\"slot\":\"A\"}"
    #expect(policyConfig(high, signer: .tesseraRelease) == nil)
  }

  @Test func otherClassesAndTheUnverifiedAllowNoOption() {
    let text = "{\"flags\":[],\"kernelOptions\":[0],\"securityVersion\":1,\"slot\":\"A\"}"
    #expect(policyConfig(text, signer: .device) == nil)
    #expect(policyConfig(text, signer: .developer) == nil)
    #expect(policyConfig(text, signer: nil) == nil)
    let empty = "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}"
    #expect(policyConfig(empty, signer: .device) != nil)
  }
}
