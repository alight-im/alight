import TarwinBootOpts
import Testing

@Suite struct KernelOptionBitsTests {
  @Test func encodingAndDecodingRoundTripOnDebugAndReleaseImages() throws {
    let all = KernelBootOptions(
      suppressBootSplash: true, suppressEarlyConsole: true, keepEarlyConsole: true,
      verboseBootstrapLog: true, extendedStartupChecks: true)
    let word = encodeKernelBootOptions(all)
    #expect(word & ~kernelCommandOptionAssignmentMask == 0)
    switch decodeKernelBootOptions(word, debugImage: true) {
    case .success(let decoded): #expect(decoded == all)
    case .failure: Issue.record("a word the encoder produced is refused on a debug image")
    }

    let releaseSafe = KernelBootOptions(
      suppressBootSplash: true, suppressEarlyConsole: true, keepEarlyConsole: false,
      verboseBootstrapLog: false, extendedStartupChecks: true)
    switch decodeKernelBootOptions(encodeKernelBootOptions(releaseSafe), debugImage: false) {
    case .success(let decoded): #expect(decoded == releaseSafe)
    case .failure: Issue.record("release-safe options are refused on a release image")
    }
  }

  @Test func theEmptyWordMeansTheProductionDefault() {
    #expect(encodeKernelBootOptions(.none) == 0)
    switch decodeKernelBootOptions(0, debugImage: false) {
    case .success(let decoded): #expect(decoded == .none)
    case .failure: Issue.record("the empty option word is refused")
    }
  }

  @Test func wordsOutsideTheTrainAssignmentAreRefusedNotMasked() {
    let unassigned = UInt64(1) << kernelCommandOptionAssignedCount
    #expect(decodeKernelBootOptions(unassigned, debugImage: true) == .failure(.unassignedBit))
    #expect(!kernelCommandOptionsAdmissible(requested: unassigned, allowance: unassigned))
    #expect(!kernelCommandOptionsAdmissible(requested: 0, allowance: unassigned))
  }

  @Test func debugOnlyEffectsNeedTheDebugSecurityState() {
    let word = encodeKernelBootOptions(
      KernelBootOptions(
        suppressBootSplash: false, suppressEarlyConsole: false, keepEarlyConsole: true,
        verboseBootstrapLog: false, extendedStartupChecks: false))
    #expect(decodeKernelBootOptions(word, debugImage: false) == .failure(.debugBitOnNonDebugImage))
    #expect(decodeKernelBootOptions(word, debugImage: true) != .failure(.debugBitOnNonDebugImage))
  }

  @Test func allowanceAdmitsOnlyTheRequestedSubsetOfAssignedBits() {
    let splash = UInt64(1) << KernelCommandOptionBit.suppressBootSplash.rawValue
    let console = UInt64(1) << KernelCommandOptionBit.suppressEarlyConsole.rawValue
    #expect(kernelCommandOptionsAdmissible(requested: splash, allowance: splash | console))
    #expect(!kernelCommandOptionsAdmissible(requested: splash | console, allowance: splash))
    #expect(kernelCommandOptionsAdmissible(requested: 0, allowance: 0))
  }
}
